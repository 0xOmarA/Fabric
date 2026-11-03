import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricNotify
import FabricRichText
import FabricRuntime
import FabricSQLite
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestScratch
import FabricTestServer
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization

/// One Mac of the account-lifecycle crash matrices (docs/TESTING.md "Crash injection", run-17 CR-LIFECYCLE): a data
/// root under a `CrashWorld`, and what outlives every process of the Mac, shared by all its incarnations: the Keychain
/// (`MemoryKeychain`), the homeserver (`MemoryHomeserver` with `ServerModel`'s accounts, rooms, keys and guest upgrade)
/// and the clock. Each incarnation builds the production `RuntimeEnvironment` and `ProcessRuntime` of its role over the
/// root, as a process launch does; a `halt` rule kills it in process, and the next incarnation opens what the kill
/// left. Every registry of every incarnation reports its commits to the Mac's `RegistryLedger`, which judges EI 1.8's
/// invariants at each commit.
final class LifecycleMac: Sendable {
    /// The password every scripted sign-in and upgrade uses.
    static let password = Passphrase("chosen-pw")
    /// `GET /login`, which the model does not serve: it offers the password flow.
    static let loginFlows = RequestPattern(.get, "/_matrix/client/v3/login")
    /// `GET /auth_metadata` (the OAuth discovery), which the model does not serve: answered as by a server without OAuth.
    static let authMetadata = RequestPattern(.get, "/_matrix/client/v1/auth_metadata")
    /// `POST /login`, which the model does not serve: a test scripts each answer.
    static let login = RequestPattern(.post, "/_matrix/client/v3/login")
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
    /// Woken by every registry commit and every ownership change of every process: what a settle waits for while a step
    /// runs outside the clock's tracked work.
    let progress: WakeSignal

    /// A Mac with an empty data root whose server answers a guest's upgrade as `upgrade` says.
    init(upgrade: FabricTestServer.GuestUpgrade, salvageChunk: SalvageChunkSize = .standard) throws {
        self.salvageChunk = salvageChunk
        let root = try TestScratch.newFolder(named: "mac")
        world = try CrashWorld(root: root)
        paths = FabricPaths(root: world.root)
        time = ManualTimeSource()
        server = MemoryHomeserver(time: time)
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
        progress = WakeSignal()
        ledger = RegistryLedger(paths: paths, progress: progress)
    }

    /// Runs one incarnation of the Mac arming `rules`: `body` gets a launcher of the incarnation's processes.
    func incarnation<Value: Sendable>(
        rules: [CrashScopeRule] = [], _ body: @escaping @Sendable (LifecycleIncarnation) async throws -> Value
    ) async throws -> FabricTestStore.CrashRun<Value, any Error> {
        let mac = self
        let run: FabricTestStore.CrashRun<Value, any Error> = try await world.run(rules: rules) { (process: CrashProcess) async throws(any Error) -> Value in
            try await body(LifecycleIncarnation(mac: mac, process: process))
        }
        return run
    }

    /// The environment of a process of `role` over the root, as its composition root builds it, reporting its
    /// registry's commits to the ledger and its launch's creation recovery to `recoveries`.
    func environment(role: RuntimeRole, signals: LoopbackSignals, recoveries: ResolutionLog) async throws -> LifecycleProcessParts {
        let source = time.timeSource
        let writer: RegistryWriter =
            switch role.behaviour {
            case .app: .app
            case .agent: .agent
            }
        let registry = try await AccountRegistry.open(paths, writer: writer, profile: .host, signals: signals)
        #if DEBUG
            let ledger = ledger
            await registry.observeCommits { commit in ledger.record(commit) }
        #endif
        let credentials = CredentialStore(registry: registry)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: AnyAccountAt(homeserver: try HomeserverURL(validating: Self.homeserver)), credentials: credentials,
                transport: MemoryTransport(servers: ["example.org": server]), time: source, spill: .memoryOnly))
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
        return LifecycleProcessParts(environment: environment, logouts: try await PendingServerLogouts.open(paths, profile: .host))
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
            tokens: IssuedTokens(access: account.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)))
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
}

/// One incarnation of a Mac as its body sees it: the launcher of its processes and the incarnation itself.
struct LifecycleIncarnation: Sendable {
    /// The Mac.
    let mac: LifecycleMac
    /// The incarnation.
    let process: CrashProcess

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

    /// Launches a process of `role`: its environment and its runtime, started after its ownership watch began; its quit is one of the incarnation's end actions, so a killed process's runtime ends with the
    /// incarnation.
    func launch(_ role: RuntimeRole) async throws -> LifecycleProcess {
        let recoveries = ResolutionLog()
        let parts = try await mac.environment(role: role, signals: LoopbackSignals(platform: CountingSignals()), recoveries: recoveries)
        let runtime = try ProcessRuntime(environment: parts.environment, agentStatus: .none, logouts: parts.logouts)
        let log = OwningWatch(runtime.coordinator, progress: mac.progress)
        let running = parts.environment.time.activity.root("test.process") { await runtime.run() }
        let launched = LifecycleProcess(
            environment: parts.environment, runtime: runtime, running: running, recoveries: recoveries, log: log, time: mac.time,
            progress: mac.progress)
        process.onEnd { await launched.quit() }
        return launched
    }

    /// The environment of an app process that is built but not run, as a held launch's: for creations and removals that
    /// run before any runtime.
    func heldApp() async throws -> LifecycleProcessParts {
        try await mac.environment(role: .app, signals: LoopbackSignals(platform: CountingSignals()), recoveries: ResolutionLog())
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
    /// What its launch's creation recovery resolved.
    let recoveries: ResolutionLog
    /// Every account's ownership states in this process.
    let log: OwningWatch
    /// The Mac's clock.
    let time: ManualTimeSource
    /// The Mac's registry commits and ownership changes.
    let progress: WakeSignal
    /// Whether it quit.
    private let ended = Mutex(false)

    /// A process of its parts.
    init(
        environment: RuntimeEnvironment, runtime: ProcessRuntime, running: Task<Void, Never>, recoveries: ResolutionLog, log: OwningWatch,
        time: ManualTimeSource, progress: WakeSignal
    ) {
        self.time = time
        self.progress = progress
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

    /// The guest upgrade of this process, answering the model's registration-token stage and opening no browser.
    var upgrade: FabricRuntime.GuestUpgrade {
        runtime.guestUpgrade(authenticator: NoBrowserSheet())
    }

    /// Returns once every ownable account of the registry is decided (owned or observing) and nothing more happens
    /// without a new stimulus. While a step of an acquisition waits outside (a Keychain answer, a lock taken on a thread
    /// of its own), which ends in an ownership change, it waits for that change; once the process waits only for the
    /// server (a parked request) or the clock with an account still undecided, only time can move it (a backoff, a
    /// restart delay, a long poll's end), so the clock advances to the next deadline, exactly, and the loop reads again.
    /// The clock never moves more than `LifecycleMac.timeBound` in one call: past it the process is stuck, which fails.
    func settle() async throws {
        try await settle { true }
    }

    /// `settle()`, and then until `condition` holds too (a journal that ends with a row's removal), read again after each
    /// wait.
    func settle(until condition: () async throws -> Bool) async throws {
        var advanced = Duration.zero
        while true {
            let generation = progress.generation
            await time.settle()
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
            advanced = try await step(since: generation, advanced: advanced, undecided: undecided.map(\.rawValue))
        }
    }

    /// One wait of `settle` or `quit` once the clock's tracked work was quiescent: none when a tracked task runs again
    /// already (an outside answer came meanwhile; the next settle waits for it), for the next registry commit or
    /// ownership change while a step runs outside (a Keychain call, a lock or a wipe on a thread of its own, each of which
    /// ends in one), otherwise an advance to the next deadline; returns how far the clock has moved in all.
    private func step(since generation: Int, advanced: Duration, undecided: [String]) async throws -> Duration {
        let report = time.report
        if !report.running.isEmpty {
            return advanced
        }
        if report.external.contains(where: { $0 != Self.serverExchange }) {
            await progress.wait(since: generation)
            return advanced
        }
        guard let next = time.nextDeadline, advanced + next.after <= LifecycleMac.timeBound else {
            throw LifecycleFailure.unexpected("stuck with \(undecided) after \(advanced): \(time.report)")
        }
        await time.advance(by: next.after)
        return advanced + next.after
    }

    /// The external wait of a request to the in-memory server: a parked request waits for the server clock or a stimulus.
    private static let serverExchange = "net.exchange"

    /// The account's runtime of the current lease.
    func owner(of account: AccountKey) async throws -> AccountRuntime {
        guard let owner = await runtime.coordinator.runtime(of: account) else {
            throw LifecycleFailure.notOwned(account)
        }
        return owner
    }

    /// Quits the runtime and waits for its run to end, once.
    func quit() async {
        let first = ended.withLock { ended in
            defer { ended = true }
            return !ended
        }
        guard first else {
            return
        }
        await runtime.quit(.terminating)
        let finished = RunFinished()
        let progress = progress
        let watcher = Task { [running] in
            await running.value
            finished.mark()
            progress.notify()
        }
        var advanced = Duration.zero
        while !finished.isMarked {
            let generation = progress.generation
            await time.settle()
            guard !finished.isMarked else {
                break
            }
            guard let moved = try? await step(since: generation, advanced: advanced, undecided: ["the quit"]) else {
                break
            }
            advanced = moved
        }
        await watcher.value
    }
}

/// What the launch's creation recovery of a process resolved (EI 1.9).
final class ResolutionLog: CreationRecoveryObserver {
    /// The resolutions, once heard.
    private let heard = Mutex<[CreationResolution]?>(nil)
    /// Woken when they are heard.
    private let signal = WakeSignal()

    /// An empty log.
    init() {}

    /// Records the launch's resolutions.
    func recovered(_ resolutions: [CreationResolution]) async {
        heard.withLock { $0 = resolutions }
        signal.notify()
    }

    /// The launch's resolutions, once its recovery ran.
    func resolutions() async -> [CreationResolution] {
        while true {
            let generation = signal.generation
            if let resolutions = heard.withLock({ $0 }) {
                return resolutions
            }
            await signal.wait(since: generation)
        }
    }
}

/// Every registry commit of a Mac's incarnations, judged at the commit against EI 1.8 and 1.36: no two ownable rows of
/// one user, and no ownable row whose registry access is `member` while its store's `credentials.access` is a guest's
/// (the token's access is committed with the token, before the registry's access follows it). The store is read with a
/// plain read-only connection inside the commit's report, so the check sees the store as it was when the registry
/// committed.
final class RegistryLedger: Sendable {
    /// The data root.
    private let paths: FabricPaths
    /// What the commits showed.
    private let state = Mutex(LedgerState())

    /// Woken after each commit.
    private let progress: WakeSignal

    /// A ledger of the Mac at `paths` that wakes `progress` after each commit.
    init(paths: FabricPaths, progress: WakeSignal) {
        self.paths = paths
        self.progress = progress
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
                let stored = Self.storedAccess(of: row.key, in: paths)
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
            progress.notify()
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

    /// `credentials.access` of `account`'s store (1 member, 2 guest), read with a plain read-only connection; `nil` when
    /// the store or its row cannot be read.
    static func storedAccess(of account: AccountKey, in paths: FabricPaths) -> Int64? {
        let file = StoreLocation(root: paths, account: account).paths.store
        guard let connection = try? SQLiteConnection(path: file.path(percentEncoded: false), mode: .readOnly) else {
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
}

/// Every ownership state of every account in one process, from a coordinator's change stream, from the moment the watch
/// was made: a scenario waits for an account to be owned, or for every ownable account to be decided, without polling.
final class OwningWatch: Sendable {
    /// The changes, in order.
    private let states = WatchedStates()
    /// Woken by each change.
    private let changed = WakeSignal()
    /// The task reading the stream.
    private let reading: Task<Void, Never>

    /// Starts recording the states of every account on `coordinator`, waking `progress` too at each change.
    init(_ coordinator: OwnershipCoordinator, progress: WakeSignal) {
        let changes = coordinator.stateChanges()
        let states = states
        let changed = changed
        reading = Task {
            for await change in changes {
                states.list.withLock { $0.append(change) }
                changed.notify()
                progress.notify()
            }
        }
    }

    /// Stops recording.
    deinit {
        reading.cancel()
    }

    /// `account`'s states so far.
    func history(of account: AccountKey) -> [OwnershipState] {
        states.list.withLock { $0.filter { $0.account == account }.map(\.state) }
    }

    /// Returns once `account` was owned `count` times since the watch began (each `owning` state counts once).
    func waitForOwning(_ account: AccountKey, times count: Int = 1) async {
        await waitUntil { history(of: account).filter(Self.isOwning).count >= count }
    }

    /// Returns once every account of `accounts` is decided: its latest state is `owning` or `observing`.
    func waitUntilDecided(_ accounts: [AccountKey]) async {
        await waitUntil {
            accounts.allSatisfy { account in
                switch history(of: account).last {
                case .owning, .observing: true
                case .acquiring, .yielding, .none: false
                }
            }
        }
    }

    /// Returns once `condition` holds, read again at each change.
    private func waitUntil(_ condition: () -> Bool) async {
        while true {
            let generation = changed.generation
            if condition() {
                return
            }
            await changed.wait(since: generation)
            if Task.isCancelled {
                return
            }
        }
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

/// Answers the model's registration-token stage.
struct ModelTokenAnswer: UIAResponder {
    /// The answer of `request`.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .registrationToken("model-registration-token")
    }
}

/// Whether a process's run ended, marked by the task that awaits it.
private final class RunFinished: Sendable {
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
