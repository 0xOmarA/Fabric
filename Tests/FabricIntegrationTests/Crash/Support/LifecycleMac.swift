import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricNotify
import FabricPresentation
import FabricRichText
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestServer
import FabricTestStore
import FabricTestTime
import FabricUI
import Foundation
import Synchronization
import Testing

/// One Mac of the account-lifecycle crash matrices (docs/TESTING.md "Crash injection", run-17 CR-LIFECYCLE): a data
/// root under a `CrashWorld`, and what outlives every process of the Mac, shared by all its incarnations: the Keychain
/// (`MemoryKeychain`), the homeserver (`MemoryHomeserver` with `ServerModel`'s accounts, rooms, keys and guest upgrade)
/// and the clock, whose tracked activity counts every task of every process. Each incarnation builds the production `RuntimeEnvironment` and `ProcessRuntime` of its role over the
/// root, as a process launch does; a `halt` rule kills it in process, and the next incarnation opens what the kill
/// left. Every registry of every incarnation reports its commits to the Mac's `RegistryLedger`, which judges EI 1.8's
/// invariants at each commit. The end of an incarnation closes every `registry.sqlite` connection its processes opened,
/// killed or not, as the descriptors of a process that ends are given back; `incarnation(rules:_:)` checks that none
/// stays open (docs/TESTING.md rule 3, open files), since every simulated process lives in the test process.
final class LifecycleMac: Sendable {
    /// The password every scripted sign-in and upgrade uses.
    static let password = Passphrase("chosen-pw")
    /// `GET /login`, which the model does not serve: it offers the password flow.
    static let loginFlows = RequestPattern(.get, "/_matrix/client/v3/login")
    /// `GET /auth_metadata` (the OAuth discovery), which the model does not serve: answered as by a server without OAuth.
    static let authMetadata = RequestPattern(.get, "/_matrix/client/v1/auth_metadata")
    /// `POST /login`, which the model does not serve: a test scripts each answer.
    static let login = RequestPattern(.post, "/_matrix/client/v3/login")
    /// `GET /devices`, which the model does not serve: a test answers it from the model's device list.
    static let devices = RequestPattern(.get, "/_matrix/client/v3/devices")
    /// `POST /refresh`, which the model does not serve: a test scripts the rotated pair.
    static let refresh = RequestPattern(.post, "/_matrix/client/v3/refresh")
    /// Read receipts and read markers, which the model does not serve: accepted with an empty answer, as a server does.
    static let receipts = MemoryRoute("test.receipts", serving: RequestPattern(.post, pathPrefix: "/_matrix/client/v3/rooms/")) { request, _ in
        request.path.contains("/receipt/") || request.path.hasSuffix("/read_markers") ? .answer(.response(.ok([:]))) : .pass
    }
    /// The most a scenario's settle or quit moves the clock to get a process past its time-driven waits: past it the
    /// process is stuck.
    static let timeBound = Duration.seconds(120)
    /// The homeserver every account of the Mac names.
    static let homeserver = "https://example.org"

    /// The crash world over the data root.
    let world: CrashWorld
    /// The data root's layout.
    let paths: FabricPaths
    /// The Mac's clock, which also dates the server's answers; only a test's `advance` moves it.
    let time: ManualTimeSource
    /// The homeserver.
    let server: MemoryHomeserver
    /// Its accounts, rooms, keys and guest upgrade.
    let model: ServerModel
    /// The login keychain.
    let keychain: MemoryKeychain
    /// The Keychain namespace of the Mac's processes.
    let namespace: KeychainNamespace
    /// Every registry commit of every incarnation, judged as it happens.
    let ledger: RegistryLedger
    /// Sessions per salvage transaction in every process of the Mac.
    let salvageChunk: SalvageChunkSize
    /// Whether the server parks the next registration request for the test to answer.
    let registrationHold = RegistrationHold()
    /// Every connection the Mac's processes open on `registry.sqlite` (each process's registry and pending logouts, with
    /// their checkpointers), as `sqlite.connections` from its open to its close: none once an incarnation ended.
    let registryConnections = ResourceCensus(activity: .untracked)

    /// The external waits only something outside a process ends, as the test host's settle counts them (PN 4.4): a
    /// request on the wire (the server answers it when its clock or a stimulus says so), the app's standby behind the
    /// agent's `app.lock` and a lease acquisition waiting for another holder. Every other external wait (a Keychain
    /// lane, a lock or a wipe on a thread of its own) ends by itself, so a settle waits for it.
    static let outsideWaits: Set<String> = [RequestCoordinator.exchangeWaitSource, RoleLock.appStandbyWaitSource, FileLeaseAcquirer.holderWaitSource]

    /// A Mac with an empty data root whose server answers a guest's upgrade as `upgrade` says.
    init(upgrade: FabricTestServer.GuestUpgrade, salvageChunk: SalvageChunkSize = .standard) throws {
        self.salvageChunk = salvageChunk
        let root = try TestScratch.newFolder(named: "mac")
        world = try CrashWorld(root: root)
        paths = FabricPaths(root: world.root)
        time = ManualTimeSource()
        server = MemoryHomeserver(time: time)
        server.addRoute(registrationHold.route)
        model = ServerModel(server: server)
        model.setGuestUpgrade(upgrade)
        server.answerAlways(Self.loginFlows, with: .response(.ok(["flows": [["type": "m.login.password"]]])))
        server.answerAlways(Self.authMetadata, with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "no OAuth here")))
        server.answerAlways(
            RequestPattern(.get, "/_matrix/client/versions"),
            with: .response(.ok(["versions": ["v1.1", "v1.2", "v1.3", "v1.4", "v1.5", "v1.6", "v1.7", "v1.8", "v1.9", "v1.10", "v1.11"]])))
        server.answerAlways(
            RequestPattern(.get, "/.well-known/matrix/client"), with: .response(.matrixError(status: 404, errcode: "M_NOT_FOUND", message: "none")))
        keychain = MemoryKeychain()
        namespace = KeychainNamespace.testRun("cr-life-\(UUID().uuidString.prefix(8))")
        ledger = RegistryLedger(paths: paths, copies: try TestScratch.newFolder(named: "ledger"))
    }

    /// Another person's Mac on `other`'s homeserver and clock (a second user of the same server, `ServerModel`'s accounts
    /// and rooms shared): a data root, a Keychain, a namespace and a registry ledger of its own, its processes' sessions
    /// per salvage transaction `other`'s. Its processes are launched by an incarnation of `other`
    /// (`LifecycleIncarnation.launch(_:on:)`), so the Macs' processes run in one crash scope and one tracked activity.
    /// The server's routes are `other`'s: this Mac adds none, so its `holdNextRegistration()` parks nothing.
    init(sharingServerOf other: LifecycleMac) throws {
        salvageChunk = other.salvageChunk
        let root = try TestScratch.newFolder(named: "mac")
        world = try CrashWorld(root: root)
        paths = FabricPaths(root: world.root)
        time = other.time
        server = other.server
        model = other.model
        keychain = MemoryKeychain()
        namespace = KeychainNamespace.testRun("cr-life-\(UUID().uuidString.prefix(8))")
        ledger = RegistryLedger(paths: paths, copies: try TestScratch.newFolder(named: "ledger"))
    }

    /// Runs one incarnation of the Mac arming `rules`: `body` gets a launcher of the incarnation's processes. Throws
    /// when a registry connection of the incarnation is still open after its end, which closes them all. The count is
    /// read while every environment the incarnation built is still held, so it shows what the end closed, never what
    /// the release of those objects happened to close.
    func incarnation<Value: Sendable>(
        rules: [CrashScopeRule] = [], _ body: @escaping @Sendable (LifecycleIncarnation) async throws -> Value
    ) async throws -> FabricTestStore.CrashRun<Value, any Error> {
        let mac = self
        let built = BuiltParts()
        let run: FabricTestStore.CrashRun<Value, any Error> = try await world.run(rules: rules) { (process: CrashProcess) async throws(any Error) -> Value in
            try await body(LifecycleIncarnation(mac: mac, process: process, built: built))
        }
        let open = openRegistryConnections
        withExtendedLifetime(built) {}
        guard open == 0 else {
            throw LifecycleFailure.unexpected("\(open) registry.sqlite connections stayed open after the incarnation ended (\(run.end))")
        }
        return run
    }

    /// The `registry.sqlite` connections of the Mac's processes open now.
    var openRegistryConnections: Int {
        registryConnections.snapshot()[.live(CensusName("sqlite.connections"))]
    }

    /// The environment of a process of `role` over the root, as its composition root builds it, reporting its
    /// registry's commits to the ledger and its launch's creation recovery to `recoveries`. Its coordinator sends through
    /// what `handOff` makes of its wire to the server: the wire itself unless a test of the rest rule puts a gate
    /// between them (`HandOffGate`); the rest rule counts the wire's own held requests either way.
    func environment(
        role: RuntimeRole, signals: LoopbackSignals, recoveries: ResolutionLog,
        handOff: @Sendable (any HTTPTransport) -> any HTTPTransport = { $0 }
    ) async throws -> LifecycleProcessParts {
        let source = time.timeSource
        let writer: RegistryWriter =
            switch role.behaviour {
            case .app: .app
            case .agent: .agent
            }
        let registry = try await AccountRegistry.open(paths, writer: writer, profile: .host, signals: signals, census: registryConnections)
        #if DEBUG
            let ledger = ledger
            await registry.observeCommits { commit in ledger.record(commit) }
        #endif
        let credentials = CredentialStore(registry: registry)
        let transport = MemoryTransport(servers: ["example.org": server])
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: AnyAccountAt(homeserver: try HomeserverURL(validating: Self.homeserver)), credentials: credentials,
                transport: handOff(transport), time: source, spill: .memoryOnly))
        let presenter = RecordingPresenter(center: SharedNotificationCenter(), build: BuildStamp(bytes: [9, 1]), label: "app")
        let board = HealthBoard()
        let environment = RuntimeEnvironment(
            role: role, paths: paths, network: RuntimeNetwork(coordinator: coordinator), registry: registry, credentials: credentials,
            custodian: KeyCustodian(backend: keychain, namespace: namespace, time: source), host: LogoutHost(),
            bindings: StoreBindingReader(profile: .host), signals: signals, systemEvents: NoSystemEvents(), presenter: presenter,
            authorization: AuthorizationMonitor(presenter: presenter, role: .interface, presence: ScenarioInput(), time: source, sink: board),
            board: board, attention: AttentionSource(idle: ScenarioInput(), time: source), time: source, build: BuildStamp(bytes: [9, 1]),
            renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])),
            vocabulary: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item"),
            temporary: TemporaryPlaintextRoot(url: try TestScratch.newFolder(named: "plaintext")), deliveredList: .shared,
            probe: NoHolderProbe(), resources: ResourceCensus(activity: source.activity), creationRecoveries: recoveries, syncJitter: .none,
            salvageChunk: salvageChunk)
        return LifecycleProcessParts(
            environment: environment, logouts: try await PendingServerLogouts.open(paths, profile: .host, census: registryConnections),
            wire: LifecycleWire(coordinator: coordinator, transport: transport))
    }

    /// The guest `account` as the server registered it, with the session guest sign-in stores.
    static func guestSession(of account: ModelAccount) throws -> GuestSession {
        GuestSession(
            homeserver: try HomeserverURL(validating: homeserver), userId: account.userId, deviceId: account.deviceId,
            tokens: IssuedTokens(access: account.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)))
    }

    /// The member session `account` signed in with.
    static func memberSession(of account: ModelAccount) throws -> SignedInSession {
        SignedInSession(
            homeserver: try HomeserverURL(validating: homeserver), userId: account.userId, deviceId: account.deviceId, api: .legacy,
            tokens: IssuedTokens(access: account.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)), signIn: .password)
    }

    /// Makes `GET /versions` advertise `versions` from now on, on every Mac sharing this server.
    func advertise(_ versions: [String]) {
        let pattern = RequestPattern(.get, "/_matrix/client/versions")
        server.stopAnswering(pattern)
        server.answerAlways(pattern, with: .response(.ok(["versions": .array(versions.map { .string($0) })])))
    }

    /// Answers every later `GET /devices` with the devices the model lists for `user` now, as a server lists them.
    func answerDevices(of user: UserId) {
        let listed: [JSONValue] = model.devices(of: user).map { device in ["device_id": .string(device.id.rawValue)] }
        server.answerAlways(Self.devices, with: .response(.ok(["devices": .array(listed)])))
    }

    /// Parks the next `POST /register` before the model sees it, until `answerHeldRegistration(with:)`: an upgrade's
    /// first exchange (after its journal's `requested` row) held by the server.
    func holdNextRegistration() {
        registrationHold.arm()
    }

    /// Answers the parked registration with `outcome` and stops holding; `false` when none was parked.
    @discardableResult
    func answerHeldRegistration(with outcome: ServerOutcome) -> Bool {
        registrationHold.disarm()
        var answered = false
        server.update { context in
            for parked in context.parked where parked.request.method == .post && parked.request.path == "/_matrix/client/v3/register" {
                context.answer(parked.exchange, with: outcome)
                answered = true
            }
        }
        return answered
    }

    /// The requests parked at the server now that present `token`.
    func parkedRequests(presenting token: AccessToken) -> Int {
        var count = 0
        server.update { context in
            count = context.parked.filter { $0.request.caller == .bearer(token) }.count
        }
        return count
    }

    /// Scripts the next `POST /login` answer: `account`'s user, device and token, as a server answers a password login.
    func answerNextLogin(with account: ModelAccount) {
        server.enqueue(
            .response(
                .ok([
                    "user_id": .string(account.userId.rawValue), "device_id": .string(account.deviceId.rawValue),
                    "access_token": .string(account.accessToken.revealForAuthorizationHeader()),
                ])), for: Self.login)
    }
}

/// The environment and logout store one process of a Mac is built from.
struct LifecycleProcessParts: Sendable {
    /// The environment.
    let environment: RuntimeEnvironment
    /// The pending server logouts.
    let logouts: PendingServerLogouts
    /// The process's coordinator and its wire to the server, which the rest rule compares.
    let wire: LifecycleWire

    /// Closes the process's `registry.sqlite` connections, as its end does: its registry's and its pending logouts'.
    func close() async {
        await environment.registry.close()
        await logouts.close()
    }
}

/// One process's coordinator and the in-process wire it sends through (CR-W13-168): at a rest of the Mac every exchange
/// the coordinator has on the wire is a request the server holds of this wire, since the wire hands a request to the
/// server on the task that sends it and the server answers on the task that acts.
struct LifecycleWire: Sendable {
    /// The process's coordinator.
    let coordinator: RequestCoordinator
    /// Its wire to the Mac's server.
    let transport: MemoryTransport

    /// The exchanges of a process of `role` on the wire and the requests the server holds of the wire, read now.
    func exchanges(of role: RuntimeRole) -> LifecycleExchanges {
        LifecycleExchanges(role: role, onTheWire: coordinator.exchangesInFlight, heldByServer: transport.heldByServers)
    }
}

/// One process's exchanges on the wire and the requests the server holds of its wire, as the rest rule compares them
/// (CR-W13-168): at a rest of the Mac the two are equal.
struct LifecycleExchanges: Sendable, Equatable, CustomStringConvertible {
    /// The process's role.
    let role: RuntimeRole
    /// The exchanges its coordinator has on the wire.
    let onTheWire: Int
    /// Its wire's requests the server received and has not answered back.
    let heldByServer: Int

    /// Whether every exchange on the wire is a request the server holds, and the other way round.
    var isMatched: Bool {
        onTheWire == heldByServer
    }

    /// `app: 5 on the wire, 4 held by the server`, for a failure's message.
    var description: String {
        "\(role): \(onTheWire) on the wire, \(heldByServer) held by the server"
    }
}

/// Every process part an incarnation built, held until the Mac has checked that the incarnation's end closed their
/// registry connections.
final class BuiltParts: Sendable {
    /// The parts, in the order they were built.
    private let parts = Mutex<[LifecycleProcessParts]>([])

    /// Holds `built`.
    func hold(_ built: LifecycleProcessParts) {
        parts.withLock { $0.append(built) }
    }

    /// The exchanges on the wire and the requests the server holds of the wire of every process built so far, read now
    /// in the order they were built: its launched processes, on its Mac or on one sharing its clock, and its held apps.
    /// They all run on the one clock, so at a rest of it every reading must be matched, not only the settling process's.
    var exchanges: [LifecycleExchanges] {
        parts.withLock { $0 }.map { $0.wire.exchanges(of: $0.environment.role) }
    }
}

/// One incarnation of a Mac as its body sees it: the launcher of its processes and the incarnation itself.
struct LifecycleIncarnation: Sendable {
    /// The Mac.
    let mac: LifecycleMac
    /// The incarnation.
    let process: CrashProcess
    /// What the incarnation built, held for the Mac's check after its end.
    let built: BuiltParts

    /// Whether no `halt` killed the incarnation.
    var isAlive: Bool {
        process.incarnation.isAlive
    }

    /// How often the incarnation has reached points named `name` so far.
    func reaches(of name: String) -> Int {
        CrashPoints.scope?.occurrences(of: name) ?? 0
    }

    /// Kills the incarnation at its next reach of `name` (its `count`-th from now, counting from 1).
    func halt(atNext name: String, count: Int = 1) {
        process.arm(CrashScopeRule(name: name, match: .occurrence(reaches(of: name) + count), action: .halt))
    }

    /// Launches a process of `role`: its environment and its runtime, started after its ownership watch began. Its quit
    /// and then the close of its registry connections are the incarnation's end actions (the close is added first, so it
    /// runs after the quit), so a killed process's runtime ends with the incarnation and gives its descriptors back. Its
    /// coordinator sends through what `handOff` makes of its wire (`LifecycleMac.environment`).
    func launch(
        _ role: RuntimeRole, through handOff: @escaping @Sendable (any HTTPTransport) -> any HTTPTransport = { $0 }
    ) async throws -> LifecycleProcess {
        try await launch(role, on: mac, through: handOff)
    }

    /// `launch(_:)` of a process of `role` on `other`, a Mac sharing this Mac's server and clock
    /// (`LifecycleMac.init(sharingServerOf:)`): its environment is `other`'s, its quit and its connections' close are this
    /// incarnation's end actions, so another person's app runs beside this Mac's processes for the incarnation's life.
    /// Its coordinator sends through what `handOff` makes of its wire.
    func launch(
        _ role: RuntimeRole, on other: LifecycleMac, through handOff: @escaping @Sendable (any HTTPTransport) -> any HTTPTransport = { $0 }
    ) async throws -> LifecycleProcess {
        let recoveries = ResolutionLog()
        let parts = try await other.environment(
            role: role, signals: LoopbackSignals(platform: CountingSignals()), recoveries: recoveries, handOff: handOff)
        closeAtTheEnd(parts)
        let runtime = try ProcessRuntime(environment: parts.environment, agentStatus: .none, logouts: parts.logouts)
        let log = OwningWatch(runtime.coordinator, activity: mac.time.activity)
        let finished = RunFinished()
        let running = mac.time.activity.root("test.process") {
            await runtime.run()
            finished.mark()
        }
        let launched = LifecycleProcess(
            environment: parts.environment, runtime: runtime, running: running, finished: finished, recoveries: recoveries, log: log,
            time: mac.time, server: mac.server, wire: parts.wire, incarnation: built)
        process.onEnd { await launched.quitAtTheEnd() }
        return launched
    }

    /// The environment of an app process that is built but not run, as a held launch's: for creations and removals that
    /// run before any runtime. Its registry connections close at the incarnation's end, as a launched process's do.
    func heldApp() async throws -> LifecycleProcessParts {
        let parts = try await mac.environment(role: .app, signals: LoopbackSignals(platform: CountingSignals()), recoveries: ResolutionLog())
        closeAtTheEnd(parts)
        return parts
    }

    /// Makes the close of `parts`' registry connections one of the incarnation's end actions, and holds `parts` for the
    /// Mac's check that the end closed them.
    private func closeAtTheEnd(_ parts: LifecycleProcessParts) {
        built.hold(parts)
        process.onEnd { await parts.close() }
    }
}

/// One launched process of an incarnation.
final class LifecycleProcess: Sendable {
    /// Its environment.
    let environment: RuntimeEnvironment
    /// Its runtime.
    let runtime: ProcessRuntime
    /// The runtime's run.
    let running: Task<Void, Never>
    /// Marked by the run's own tracked task as its last step, so a quiescent activity tells whether it ended.
    private let finished: RunFinished
    /// What its launch's creation recovery resolved.
    let recoveries: ResolutionLog
    /// Every account's ownership states in this process.
    let log: OwningWatch
    /// The Mac's clock.
    let time: ManualTimeSource
    /// The Mac's homeserver, whose parked requests a stuck settle names.
    private let server: MemoryHomeserver
    /// Its coordinator and wire, read by `exchanges`.
    private let wire: LifecycleWire
    /// Every process its incarnation built, itself included, whose wires every settle's rest rule compares.
    private let incarnation: BuiltParts
    /// How far its quit got.
    private let quitting = Mutex(QuitStage.running)

    /// A process of its parts, sending through `wire`, one of the processes `incarnation` built.
    init(
        environment: RuntimeEnvironment, runtime: ProcessRuntime, running: Task<Void, Never>, finished: RunFinished, recoveries: ResolutionLog,
        log: OwningWatch, time: ManualTimeSource, server: MemoryHomeserver, wire: LifecycleWire, incarnation: BuiltParts
    ) {
        self.time = time
        self.server = server
        self.wire = wire
        self.incarnation = incarnation
        self.finished = finished
        self.environment = environment
        self.runtime = runtime
        self.running = running
        self.recoveries = recoveries
        self.log = log
    }

    /// The registry as this process reads it.
    var registry: AccountRegistry {
        environment.registry
    }

    /// Its exchanges on the wire and the requests the server holds of its wire now, as the rest rule compares them.
    var exchanges: LifecycleExchanges {
        wire.exchanges(of: environment.role)
    }

    /// The guest upgrade of this process, answering the model's registration-token stage and opening no browser.
    var upgrade: FabricRuntime.GuestUpgrade {
        runtime.guestUpgrade(authenticator: NoBrowserSheet())
    }

    /// Returns once every ownable account of the registry is decided (owned or observing) and nothing more happens
    /// without a new stimulus. Each round waits until the Mac's activity is quiescent with only outside waits left
    /// (`quiet()`): every local wait (a Keychain answer, a lock or a wipe on a thread of its own) has ended and the work
    /// it started has parked, whatever it led to. Ownership changes are recorded by a tracked task, so the state read
    /// then is the state the process reached. With an account still undecided, or `condition` false, only time can move
    /// the process (a backoff, a restart delay, a long poll's end), so the clock advances to the next deadline, exactly,
    /// and the round repeats. The clock never moves more than `LifecycleMac.timeBound` in one call: past it, or with no
    /// deadline left, the process is stuck, which throws with the clock's report. Each round's rest also needs the rest
    /// rule (`LifecycleWire`, CR-W13-168) for every process of the incarnation (`BuiltParts.exchanges`), since they all
    /// rest on the one clock: each one's exchanges on the wire are exactly the requests the server holds of its wire, else
    /// the settle throws `LifecycleFailure.exchangesUnmatched` with the first that differs and every reading in its
    /// report, rather than move the clock past a request still on its way.
    func settle() async throws {
        try await settle { true }
    }

    /// `settle()`, and then until `condition` holds too (a journal that ends with a row's removal), read again after each
    /// round.
    func settle(until condition: () async throws -> Bool) async throws {
        var advanced = Duration.zero
        while true {
            await quiet("the settle of \(environment.role)")
            let readings = incarnation.exchanges
            if let unmatched = readings.first(where: { !$0.isMatched }) {
                throw LifecycleFailure.exchangesUnmatched(unmatched, report: "every process: \(readings): \(time.report)")
            }
            let ownable = try await registry.accounts().filter(\.stage.isOwnable).map(\.key)
            let undecided = ownable.filter { account in
                switch log.history(of: account).last {
                case .owning, .observing: false
                case .acquiring, .yielding, .none: true
                }
            }
            if undecided.isEmpty, try await condition() {
                return
            }
            guard let moved = await advance(after: advanced) else {
                throw LifecycleFailure.unexpected(
                    "stuck with \(undecided.map(\.rawValue)) after \(advanced), requests parked at the server: \(parkedRequests()): \(time.report)")
            }
            advanced = moved
        }
    }

    /// `settle(until:)` until `account` was owned `count` times since the launch (each `owning` state counts once).
    func settle(owning account: AccountKey, times count: Int = 1) async throws {
        try await settle { log.history(of: account).filter(OwningWatch.isOwning).count >= count }
    }

    /// Waits until no tracked task of the Mac is busy and every external wait is one only something outside ends
    /// (`LifecycleMac.outsideWaits`), registered as a pending wait for `purpose` so a hang names it.
    private func quiet(_ purpose: String) async {
        let activity = time.activity
        _ = await PendingWaits.shared.awaiting(
            "\(purpose): every tracked task parked with only \(LifecycleMac.outsideWaits.sorted()) waits left (at the start: \(time.report))"
        ) {
            await activity.quiescent(waitingOnlyOn: LifecycleMac.outsideWaits)
        }
    }

    /// The requests parked at the server now, as `METHOD path`.
    private func parkedRequests() -> [String] {
        var parked: [String] = []
        server.update { context in
            parked = context.parked.map { "\($0.request.method.rawValue) \($0.request.path)" }
        }
        return parked
    }

    /// Advances the clock to its next deadline when that keeps the total within `LifecycleMac.timeBound`; returns the
    /// total moved, or `nil` when nothing sleeps or the bound would be passed.
    private func advance(after advanced: Duration) async -> Duration? {
        guard let next = time.nextDeadline, advanced + next.after <= LifecycleMac.timeBound else {
            return nil
        }
        await time.advance(by: next.after)
        return advanced + next.after
    }

    /// `account`'s sessions as Settings › Accounts lists them: `DeviceSessions` over the account's owner, built as the
    /// window and the test host build it (the server's `GET /devices` with this Mac's old sessions marked).
    func sessions(of account: AccountKey) async throws -> FabricPresentation.DeviceListing {
        let sessions = try await deviceSessions(of: account)
        return try await driven("test.listSessions") { await sessions.list() }
    }

    /// Runs `work`, a call the window makes, as a tracked task of the Mac's clock (as `AppScene.settled(_:)` runs one) and
    /// settles until it ended, so whatever it waits for that only time moves (the owner's server facts, a backoff) moves
    /// on the clock; a `work` that never ends throws as stuck instead of hanging the test. A task outside the tracked
    /// activity would let a settle read the Mac at rest while the call ran, even while it was handing its request to the
    /// server, which the rest rule then finds (CR-W13-168).
    func driven<Value: Sendable>(_ label: String, _ work: @escaping @Sendable () async -> Value) async throws -> Value {
        let ended = RunFinished()
        let task = time.activity.root(label) {
            let value = await work()
            ended.mark()
            return value
        }
        do {
            try await settle { ended.isMarked }
        } catch {
            throw LifecycleFailure.unexpected("\(label) did not end: \(error)")
        }
        return await PendingWaits.shared.awaiting("\(label) to return after it marked its end") {
            await task.value
        }
    }

    /// `account`'s sessions pane manager, built as the window and the test host build it.
    func deviceSessions(of account: AccountKey) async throws -> DeviceSessions {
        let owned = try await PendingWaits.shared.awaiting("\(account.rawValue)'s owner for its sessions") { try await owner(of: account) }
        guard case .found(let registered) = try await registry.account(account) else {
            throw LifecycleFailure.noRow(account)
        }
        let own = OwnDevice(user: registered.userId, device: registered.deviceId, account: account)
        let access = OwnerAccess(account: account, coordinator: runtime.coordinator, attention: environment.attention, time: environment.time, feed: owned.feed)
        let operations = OwnerOperations(
            owner: access, readers: owned.readers, feed: owned.feed,
            context: UIAContext(homeserver: registered.homeserver, user: .user(registered.userId.rawValue)), opener: NoBrowserPage())
        let offer = OldSessionsOffer(own: own, registry: registry, paths: environment.paths, homeserver: registered.homeserver, readers: owned.readers)
        let facts = StoredPolicyFacts(readers: owned.readers, access: registered.access)
        let sender = environment.network.sender
        let reads = AccountReads(
            context: OperationContext(sender: sender, account: account, user: registered.userId, homeserver: registered.homeserver, facts: facts))
        return DeviceSessions(
            device: own, sender: sender, operations: operations, offer: offer, commands: owned.submitter, restrictions: access,
            permissions: ServerAccountPermissions(stored: facts, sender: sender, scope: .account(account)), reads: reads,
            readers: owned.readers)
    }

    /// The old sessions of this Mac `sessions(of:)` lists, each with whether the server still lists it.
    func oldSessions(of account: AccountKey) async throws -> [String] {
        guard case .listed(let listed) = try await sessions(of: account) else {
            throw LifecycleFailure.unexpected("\(account.rawValue)'s sessions could not be listed")
        }
        return listed.compactMap { session in
            guard case .oldSessionOfThisMac(let listed) = session.origin else {
                return nil
            }
            return "\(session.id.rawValue) \(listed ? "listed" : "unlisted")"
        }
    }

    /// Answers the old-sessions offer of `account` as the pane does.
    func answerOldSessions(_ answer: OldSessionsAnswer, of account: AccountKey) async throws -> Bool {
        let sessions = try await deviceSessions(of: account)
        return try await driven("test.answerOldSessions") { await sessions.answerOldSessions(answer) } == .done
    }

    /// The state of `account`'s `retiredSessionsOffered` checklist item.
    func oldSessionsOffer(of account: AccountKey) async throws -> BootstrapState? {
        let readers = try await owner(of: account).readers
        return try await PendingWaits.shared.awaiting("a read of \(account.rawValue)'s old-sessions offer") {
            try await readers.read { snapshot throws(StoreFailure) in
                try DeviceBootstrap.rows(in: snapshot).first { $0.item == .retiredSessionsOffered }?.state
            }.value
        }
    }

    /// The sessions `sessions(of:)` lists other than this device, each offered for removal; throws when the list failed.
    func otherSessions(of account: AccountKey) async throws -> [DeviceId] {
        guard case .listed(let listed) = try await sessions(of: account) else {
            throw LifecycleFailure.unexpected("\(account.rawValue)'s sessions could not be listed")
        }
        return listed.filter { !$0.isCurrent }.map(\.id)
    }

    /// The account's runtime of the current lease.
    func owner(of account: AccountKey) async throws -> AccountRuntime {
        guard let owner = await runtime.coordinator.runtime(of: account) else {
            throw LifecycleFailure.notOwned(account)
        }
        return owner
    }

    /// Quits the runtime and drives the clock until its run ended: each round waits for quiescence with only outside
    /// waits left, holds the rest rule there, then reads the mark the run's own task sets as its last step, and otherwise
    /// advances to the next deadline (a refresh settled within its bound, a request's cancellation). A run that has not
    /// ended once nothing sleeps or the bound is reached is stuck: the test records an issue with the clock's report and
    /// the run is not awaited, so the test fails instead of hanging. Either way the ownership watch stops, so its reading
    /// task ends with the process instead of staying parked on a coordinator stream that is never finished.
    ///
    /// Each round is a rest of the Mac, so it needs the rest rule for every process of the incarnation, as `settle()`
    /// does (`BuiltParts.exchanges`, CR-W13-168): on a difference the quit throws `LifecycleFailure.exchangesUnmatched`
    /// before it moves the clock, the runtime's quit already asked. The runtime is asked to quit once; a later call (the
    /// incarnation's end, or the test once it let the request go) goes on with the rounds, and once the run ended a call
    /// returns at once.
    func quit() async throws {
        let stage = quitting.withLock { stage -> QuitStage in
            defer {
                if case .running = stage {
                    stage = .quitting
                }
            }
            return stage
        }
        switch stage {
        case .ended:
            return
        case .running:
            let runtime = runtime
            await PendingWaits.shared.awaiting("the \(environment.role) runtime to accept its quit") {
                await runtime.quit(.terminating)
            }
        case .quitting:
            break
        }
        defer { log.stop() }
        var advanced = Duration.zero
        while true {
            await quiet("the quit of \(environment.role)")
            let readings = incarnation.exchanges
            if let unmatched = readings.first(where: { !$0.isMatched }) {
                throw LifecycleFailure.exchangesUnmatched(unmatched, report: "every process: \(readings): \(time.report)")
            }
            if finished.isMarked {
                break
            }
            guard let moved = await advance(after: advanced) else {
                quitting.withLock { $0 = .ended }
                Issue.record("the \(environment.role) process did not end its run after its quit and \(advanced): \(time.report)")
                return
            }
            advanced = moved
        }
        quitting.withLock { $0 = .ended }
        let running = running
        await PendingWaits.shared.awaiting("the \(environment.role) run's task to return after it marked its end") {
            await running.value
        }
    }

    /// The quit an incarnation's end runs: `quit()`, its failure recorded as an issue, since an end action cannot throw.
    func quitAtTheEnd() async {
        do {
            try await quit()
        } catch {
            Issue.record("the \(environment.role) process's quit at the incarnation's end failed: \(error)")
        }
    }
}

/// How far a `LifecycleProcess`'s quit got.
private enum QuitStage: Sendable {
    /// Not asked.
    case running
    /// The runtime was asked to quit and its run has not been seen to end.
    case quitting
    /// Its run ended, or its quit was found stuck: nothing more to do.
    case ended
}

/// The server's hold of a registration: a route asked before the model's, parking the first `POST /register` while
/// armed.
final class RegistrationHold: Sendable {
    /// Whether the next registration is parked.
    private let armed = Mutex(false)

    /// Parks the next registration.
    func arm() {
        armed.withLock { $0 = true }
    }

    /// Lets every later one through.
    func disarm() {
        armed.withLock { $0 = false }
    }

    /// The route.
    var route: MemoryRoute {
        MemoryRoute("test.registrationHold", serving: RequestPattern(.post, "/_matrix/client/v3/register")) { [self] request, _ in
            self.armed.withLock { holding in
                guard holding else {
                    return .pass
                }
                holding = false
                return .park
            }
        }
    }
}

/// What the launch's creation recovery of a process resolved (EI 1.9).
final class ResolutionLog: CreationRecoveryObserver {
    /// The resolutions, once heard.
    private let heard = Mutex<[CreationResolution]?>(nil)

    /// An empty log.
    init() {}

    /// Records the launch's resolutions.
    func recovered(_ resolutions: [CreationResolution]) async {
        heard.withLock { $0 = resolutions }
    }

    /// The launch's resolutions; read once the process settled, when the launch's recovery has run (it runs before the
    /// runtime acquires anything). Throws when it has not.
    func resolutions() throws -> [CreationResolution] {
        guard let resolutions = heard.withLock({ $0 }) else {
            throw LifecycleFailure.unexpected("the launch's creation recovery reported nothing")
        }
        return resolutions
    }
}

/// Every registry commit of a Mac's incarnations, judged at the commit against EI 1.8 and 1.36: no two ownable rows of
/// one user, and no ownable row whose registry access is `member` while its store's `credentials.access` is a guest's
/// (the token's access is committed with the token, before the registry's access follows it). The store is read inside
/// the commit's report, so the check sees the store as it was when the registry committed, from a copy of its file and
/// write-ahead log: a connection to the store itself would meet the locks of whichever process opens or recovers it at
/// that moment, which no test orders.
final class RegistryLedger: Sendable {
    /// The data root.
    private let paths: FabricPaths
    /// What the commits showed.
    private let state = Mutex(LedgerState())
    /// The folder the store copies are read from, one read at a time.
    private let copies: Mutex<URL>

    /// A ledger of the Mac at `paths` that reads stores from copies in `copies`.
    init(paths: FabricPaths, copies: URL) {
        self.paths = paths
        self.copies = Mutex(copies)
    }

    #if DEBUG
        /// Judges one commit and records the stages it shows.
        func record(_ commit: RegistryCommit) {
            var found: [String] = []
            let ownable = commit.rows.filter(\.stage.isOwnable)
            for (user, rows) in Dictionary(grouping: ownable, by: \.userId) where rows.count > 1 {
                found.append("two ownable rows of \(user.rawValue): \(rows.map { "\($0.key.rawValue) \($0.stage)" })")
            }
            for row in ownable where row.access == .member {
                let stored = storedAccess(of: row.key)
                if stored != 1 {
                    found.append("\(row.key.rawValue) is a member in the registry while its store's access is \(stored.map(String.init) ?? "unreadable")")
                }
            }
            state.withLock { state in
                state.commits += 1
                state.violations += found
                for row in commit.rows where state.stages[row.key]?.last != row.stage {
                    if state.stages[row.key] == nil {
                        state.order.append(row.key)
                    }
                    state.stages[row.key, default: []].append(row.stage)
                }
            }
        }
    #endif

    /// The violations seen so far.
    var violations: [String] {
        state.withLock { $0.violations }
    }

    /// Every account a commit showed, in the order a row first appeared.
    var created: [AccountKey] {
        state.withLock { $0.order }
    }

    /// How many commits were judged.
    var commits: Int {
        state.withLock { $0.commits }
    }

    /// The stages `account`'s row went through, each change once, in commit order.
    func stages(of account: AccountKey) -> [AccountStage] {
        state.withLock { $0.stages[account] ?? [] }
    }

    /// `credentials.access` of `account`'s store (1 member, 2 guest), read from a copy of `store.sqlite` and its
    /// `-wal` (the file first, then the log, whose frames win at the copy's recovery); `nil` when the store or its row
    /// cannot be read. Another connection of the store may end while the copy is taken: its close checkpoints the log
    /// into the file and deletes it, so a log listed before the copy may be gone when it is copied, or a later write
    /// may restart it under the copied file. A copy is used only when neither file changed while it was taken (same
    /// file number, size and modification time before and after), and taken again otherwise: every committed
    /// transaction is then in the copied file or the copied log. The copy never waits; it repeats only after an actual
    /// change of the files, which a store has only while some process writes or closes it.
    func storedAccess(of account: AccountKey) -> Int64? {
        let store = StoreLocation(root: paths, account: account).paths.store
        let log = URL(filePath: store.path(percentEncoded: false) + "-wal")
        return copies.withLock { folder -> Int64? in
            for _ in 0..<Self.copyAttempts {
                let before = [FileStamp(store), FileStamp(log)]
                guard before[0] != .absent else {
                    return nil
                }
                let copy = folder.appending(path: "store.sqlite", directoryHint: .notDirectory)
                let copied = Self.copyFiles(store: store, log: log, logPresent: before[1] != .absent, into: copy)
                guard [FileStamp(store), FileStamp(log)] == before else {
                    continue
                }
                guard copied else {
                    return nil
                }
                return Self.access(in: copy)
            }
            return nil
        }
    }

    /// How often a copy is taken again after the files changed during it before the store counts as unreadable.
    private static let copyAttempts = 100

    /// Copies the store file and, when it was there, its log next to `copy`, replacing an earlier copy; whether both
    /// copies were made.
    private static func copyFiles(store: URL, log: URL, logPresent: Bool, into copy: URL) -> Bool {
        let manager = FileManager.default
        for suffix in ["", "-wal", "-shm"] {
            try? manager.removeItem(at: URL(filePath: copy.path(percentEncoded: false) + suffix))
        }
        guard (try? manager.copyItem(at: store, to: copy)) != nil else {
            return false
        }
        guard logPresent else {
            return true
        }
        return (try? manager.copyItem(at: log, to: URL(filePath: copy.path(percentEncoded: false) + "-wal"))) != nil
    }

    /// `credentials.access` in the copied store at `copy`, or `nil` when it cannot be read.
    private static func access(in copy: URL) -> Int64? {
        guard let connection = try? SQLiteConnection(path: copy.path(percentEncoded: false), mode: .existingOnly) else {
            return nil
        }
        defer { connection.close() }
        guard let statement = try? connection.prepareUncached("SELECT access FROM credentials WHERE id = 1"), (try? statement.step()) == .row,
            case .integer(let code) = statement.column(at: 0)
        else {
            return nil
        }
        return code
    }
}

/// What a file's attributes say about whether it changed: absent, or its file number, size and modification time.
private enum FileStamp: Equatable {
    /// No file at the path.
    case absent
    /// The file as its attributes describe it.
    case present(fileNumber: Int, size: Int64, modified: Date)

    /// The stamp of the file at `url` now.
    init(_ url: URL) {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false)),
            let fileNumber = (attributes[.systemFileNumber] as? NSNumber)?.intValue, let size = (attributes[.size] as? NSNumber)?.int64Value,
            let modified = attributes[.modificationDate] as? Date
        else {
            self = .absent
            return
        }
        self = .present(fileNumber: fileNumber, size: size, modified: modified)
    }
}

/// The mutable part of a `RegistryLedger`.
private struct LedgerState: Sendable {
    /// Commits judged.
    var commits = 0
    /// Violations seen.
    var violations: [String] = []
    /// Each row's stage changes.
    var stages: [AccountKey: [AccountStage]] = [:]
    /// Each account in the order its row first appeared.
    var order: [AccountKey] = []
}

extension AccountStage {
    /// Whether a process may own an account in this stage (EI 1.8): `active` or `softLoggedOut`.
    var isOwnable: Bool {
        switch self {
        case .active, .softLoggedOut: true
        case .creating, .retired, .loggingOut, .unknown: false
        }
    }
}

/// Why a lifecycle scenario could not go on.
enum LifecycleFailure: Error {
    /// The runtime holds no runtime of the account.
    case notOwned(AccountKey)
    /// The registry holds no row of the account.
    case noRow(AccountKey)
    /// A step the scenario needs did not happen.
    case unexpected(String)
    /// The Mac came to rest with these exchanges of a process on the wire and a different number of its requests held
    /// by the server (the rest rule, CR-W13-168): a request between FabricNet and the server, or an answer between the
    /// server and FabricNet, that no tracked task waits for. The process is the first of the incarnation whose counts
    /// differ, whichever process settled. The settle stops there instead of moving the clock past it; `report` holds
    /// every process's reading and the clock's report then.
    case exchangesUnmatched(LifecycleExchanges, report: String)
}

/// Every ownership state of every account in one process, from a coordinator's change stream, from the moment the watch
/// was made. The stream is read by a tracked task of the Mac's activity, so once the activity is quiescent every change
/// the coordinator emitted is recorded: a settle reads the states the process reached, never an older list.
final class OwningWatch: Sendable {
    /// The changes, in order.
    private let states = WatchedStates()
    /// The task reading the stream.
    private let reading: Task<Void, Never>

    /// Starts recording the states of every account on `coordinator` in a task tracked by `activity`.
    init(_ coordinator: OwnershipCoordinator, activity: Activity) {
        let changes = coordinator.stateChanges()
        let states = states
        reading = activity.root("test.ownershipWatch") {
            for await change in changes {
                states.list.withLock { $0.append(change) }
            }
        }
    }

    /// Stops recording.
    deinit {
        reading.cancel()
    }

    /// Stops recording once the process quit: its coordinator emits nothing more, and the stream is never finished, so
    /// the reading task would otherwise stay parked as long as the watch lives. The states recorded stay readable.
    func stop() {
        reading.cancel()
    }

    /// `account`'s states so far.
    func history(of account: AccountKey) -> [OwnershipState] {
        states.list.withLock { $0.filter { $0.account == account }.map(\.state) }
    }

    /// Whether `state` is `owning`.
    static func isOwning(_ state: OwnershipState) -> Bool {
        if case .owning = state {
            return true
        }
        return false
    }
}

/// The states an `OwningWatch` saw, shared with its reading task.
private final class WatchedStates: Sendable {
    /// The changes, in order.
    let list = Mutex<[OwnershipChange]>([])
}

/// No browser sheet can be shown; the model asks for none.
struct NoBrowserSheet: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}

/// A headless process opens no browser page.
struct NoBrowserPage: BrowserPageOpener {
    /// Opens nothing.
    func open(_ url: URL) async {}
}

/// Answers the model's registration-token stage.
struct ModelTokenAnswer: UIAResponder {
    /// The answer of `request`.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .registrationToken("model-registration-token")
    }
}

/// Whether a process's run ended, marked by the task that awaits it.
final class RunFinished: Sendable {
    /// The mark.
    private let marked = Mutex(false)

    /// Marks the run ended.
    func mark() {
        marked.withLock { $0 = true }
    }

    /// Whether the run ended.
    var isMarked: Bool {
        marked.withLock { $0 }
    }
}

extension RequestPattern {
    /// The exact path the pattern names, for comparing it with a logged request's path.
    var pathText: String {
        switch path {
        case .exact(let text), .prefix(let text): text
        }
    }
}
