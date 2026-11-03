import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
import FabricNet
import FabricNotify
import FabricRichText
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization
import Testing

/// tuwunel behind the fault proxy, the real coordinator, and one app process's runtime environment over a scratch
/// data root (backbone 3.3, 6.4; PN 1.3.2, 1.10.2): the starting point of the runtime's integration tests. Accounts
/// are signed in as login leaves them (EI 1.9), and the runtime under test is the production `ProcessRuntime`.
///
/// The server is a tenant of the test process's shared server (`ScenarioServer`) behind the scenario's own proxy
/// listener. Everything the scenario composes (the coordinator, the custodian, the runtime environment and so every
/// engine the runtime starts) runs on one `TestTimeSource` the test advances (`clocks`), so no deadline, backoff or
/// watchdog rule of Fabric runs on real time: a timer the test does not move never fires.
final class RuntimeScenario: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy Fabric's requests go through.
    let proxy: FaultProxy
    /// The coordinator.
    let coordinator: RequestCoordinator
    /// The homeserver as Fabric knows it: the proxy.
    let homeserver: HomeserverURL
    /// The data root.
    let paths: FabricPaths
    /// The Keychain double.
    let keychain: MemoryKeychain
    /// The Keychain namespace of the run.
    let namespace: KeychainNamespace
    /// The custodian.
    let custodian: KeyCustodian
    /// The registry.
    let registry: AccountRegistry
    /// The pending server logouts.
    let logouts: PendingServerLogouts
    /// The clocks of everything the scenario composes, which only the test moves.
    let clocks: TestTimeSource
    /// The runtime's environment.
    let environment: RuntimeEnvironment
    /// The traces of the `/sync` requests the runtime's engines issued, as their byte subscriptions name them.
    let syncTraces: SyncTraceLog

    /// Runs `body` against a tenant of the shared server, a proxy listener and a fresh environment on test clocks, and
    /// tears everything down; the body is one scenario, so the store of every account it signs in is audited when it
    /// ends (BB-A9, `ScenarioAudit`). The proxy's delays and `/sync` long polls wait on `proxyClock`: a test that holds
    /// requests at the proxy until it lets them go uses the virtual clock.
    ///
    /// The runtime runs production sync engines, which fail at a crash point that a crash test armed for the whole
    /// process; so, like `EngineFixture.with`, the test must already hold the engine gate shared (its `engineGate`
    /// trait took it before the time limit started), or the scenario fails at once with `EngineGateFailure` before any
    /// server starts. A body that fails also records what its clocks held then (tracked tasks, external waits,
    /// sleepers), so a Fabric timer that the test never moved shows in the failure.
    static func with<Result: Sendable>(
        proxyClock: ProxyClock = .real, _ body: @Sendable (RuntimeScenario) async throws -> Result
    ) async throws -> Result {
        try EngineTestGate.require(.shared)
        return try await ScenarioAudit.scope {
            try await ScenarioServer.with(.standard, proxyClock: proxyClock) { server, proxy in
                let scenario = try await RuntimeScenario.make(server: server, proxy: proxy)
                do {
                    return try await body(scenario)
                } catch {
                    Issue.record("the scenario's clocks when it failed:\n\(scenario.clocks.report)")
                    throw error
                }
            }
        }
    }

    /// A new user signed in on a new Fabric device, as login leaves it: store, binding, Olm account, sealed token,
    /// `active` row.
    func signIn(_ prefix: String) async throws -> RuntimeDevice {
        try await enroll(try await server.registerUser(prefix: prefix))
    }

    /// `device`'s user signed in again on another new Fabric device, as login leaves it: a second account of the same
    /// user in the same data root, whose store learns the user's state only through its own sync.
    func signInAgain(_ device: RuntimeDevice) async throws -> RuntimeDevice {
        let user = device.user
        let login = try await server.request(
            RawAdminRequest(
                method: .post, path: "/_matrix/client/v3/login",
                body: [
                    "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(user.userID.rawValue)],
                    "password": .string(user.password),
                ]),
            as: nil
        ).requiring(status: 200..<300, path: "login").document().root
        return try await enroll(
            TestAccount(
                userID: user.userID, deviceID: try login.decode(DeviceId.self, at: "device_id"),
                accessToken: try login.decode(String.self, at: "access_token"), password: user.password))
    }

    /// `user`'s device enrolled as a new Fabric device: store, binding, Olm account, sealed token, `active` row. The
    /// account shares with every device of a user who publishes no cross-signing identity (`crossSignedOrIdentityless`,
    /// owner decision 15: a test whose peers do not cross-sign chooses the policy), since the scenarios' nio peers never
    /// cross-sign.
    private func enroll(_ user: TestAccount) async throws -> RuntimeDevice {
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let store = StoreLocation(root: paths, account: account)
        let modules = try AccountComposition.accountModules()
        let storeID = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let key = (0..<32).map { _ in UInt8.random(in: 0...255) }
        keychain.place(namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + key + Array(repeating: 0, count: 8))
        let host = LogoutHost()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: custodian.sealingKey(for: account), feed: ChangeFeed())
        let check = Array(HMAC<SHA256>.authenticationCode(for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
        let binding = NewIdentityBinding(
            storeID: storeID, userId: user.userID, deviceId: user.deviceID, hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: check),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        guard case .usable = await custody.check(account, deadline: .launch) else {
            await writer.release()
            throw RuntimeScenarioError.custody
        }
        let own = OwnDevice(user: user.userID, device: user.deviceID, account: account)
        let keys = KeyMaintenance(creator: IntentCreator(kinds: try GateOwner.creationKinds(own: own, sender: coordinator)))
        let tokens = IssuedTokens(
            access: AccessToken(user.accessToken), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            _ = try keys.createAccount(for: own, in: &txn)
            try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens), in: &txn)
            try SharingPolicyStore.setAccount(.crossSignedOrIdentityless, in: &txn)
        }
        await writer.release()
        let row = try await registry.create(NewRegistration(key: account, userId: user.userID, deviceId: user.deviceID, homeserver: homeserver))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied(let active) = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw RuntimeScenarioError.registry
        }
        let context = AccountContext(account: active, role: environment.role, environment: environment)
        ScenarioAudit.register(store: context.store, sealing: context.sealing, projections: try AccountComposition(context: context).projections)
        return RuntimeDevice(user: user, account: active)
    }

    /// A process runtime over the environment.
    func processRuntime() throws -> ProcessRuntime {
        try ProcessRuntime(environment: environment, agentStatus: .none, logouts: logouts)
    }

    /// The runtime of `device` once `runtime` owns it: read at once, and again at each of the coordinator's ownership
    /// changes until one makes it the owner. The wait has no deadline; it is a pending wait of the test, so a runtime
    /// that never takes the account is reported by the runner's watchdog with what it waited for.
    func owner(of device: RuntimeDevice, in runtime: ProcessRuntime) async throws -> AccountRuntime {
        let key = device.account.key
        let changes = runtime.coordinator.stateChanges()
        let owner = await PendingWaits.shared.awaiting("the process runtime to own \(key.rawValue)") { () async -> AccountRuntime? in
            if let owner = await runtime.coordinator.runtime(of: key) {
                return owner
            }
            for await _ in changes {
                if let owner = await runtime.coordinator.runtime(of: key) {
                    return owner
                }
            }
            return nil
        }
        guard let owner else {
            throw RuntimeScenarioError.ownershipEnded
        }
        return owner
    }

    /// `account`'s delivery health.
    func health(of device: RuntimeDevice) async -> DeliveryHealth {
        await environment.board.health(of: device.account.key)
    }

    /// The path of `/sync`.
    static let syncPath = "/_matrix/client/v3/sync"

    /// The proxy match of a `/sync` continuation.
    static let continuation = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: syncPath) + "$", since: .present)

    /// The proxy match of a `/sync` long poll (the server asked to wait 30 s).
    static let longPoll = ProxyMatch(path: "^" + NSRegularExpression.escapedPattern(for: syncPath) + "$", since: .present, query: ["timeout": "30000"])

    /// The commit context of the scenario's writes, at the scenario clock's instant.
    var context: CommitContext {
        let now = clocks.timeSource.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// Builds the scenario's parts.
    private static func make(server: ScenarioServer, proxy: FaultProxy) async throws -> RuntimeScenario {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "runtime"))
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let keychain = MemoryKeychain()
        let namespace = KeychainNamespace.testRun("w91-\(UUID().uuidString.prefix(8))")
        let clocks = TestTimeSource()
        let time = clocks.timeSource
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: time)
        let signals = LoopbackSignals(platform: CountingSignals())
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let credentials = CredentialStore(registry: registry)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: AnyAccountAt(homeserver: homeserver), credentials: credentials, transport: URLSessionTransport(appVersion: "test"),
                time: time, spill: .memoryOnly))
        let presenter = RecordingPresenter(center: SharedNotificationCenter(), build: BuildStamp(bytes: [9, 1]), label: "app")
        let board = HealthBoard()
        let syncTraces = SyncTraceLog()
        let environment = RuntimeEnvironment(
            role: .app, paths: paths,
            network: RuntimeNetwork(
                sender: coordinator, transfers: coordinator, bytes: TracedSyncBytes(base: CoordinatorNetwork(coordinator: coordinator), log: syncTraces),
                control: CoordinatorNetwork(coordinator: coordinator)),
            registry: registry, credentials: credentials,
            custodian: custodian, host: LogoutHost(), bindings: StoreBindingReader(profile: .host), signals: signals, systemEvents: NoSystemEvents(),
            presenter: presenter,
            authorization: AuthorizationMonitor(presenter: presenter, role: .interface, presence: ScenarioInput(), time: time, sink: board),
            board: board, attention: AttentionSource(idle: ScenarioInput(), time: time), time: time, build: BuildStamp(bytes: [9, 1]),
            renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])),
            vocabulary: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item"),
            temporary: TemporaryPlaintextRoot(url: try TestScratch.newFolder(named: "plaintext")),
            deliveredList: .shared, probe: NoHolderProbe(), resources: ResourceCensus(activity: time.activity))
        return RuntimeScenario(
            server: server, proxy: proxy, coordinator: coordinator, homeserver: homeserver, paths: paths, keychain: keychain,
            namespace: namespace, custodian: custodian, registry: registry, logouts: try await PendingServerLogouts.open(paths, profile: .host),
            clocks: clocks, environment: environment, syncTraces: syncTraces)
    }

    /// A scenario of its parts.
    private init(
        server: ScenarioServer, proxy: FaultProxy, coordinator: RequestCoordinator, homeserver: HomeserverURL, paths: FabricPaths,
        keychain: MemoryKeychain, namespace: KeychainNamespace, custodian: KeyCustodian, registry: AccountRegistry, logouts: PendingServerLogouts,
        clocks: TestTimeSource, environment: RuntimeEnvironment, syncTraces: SyncTraceLog
    ) {
        self.syncTraces = syncTraces
        self.server = server
        self.proxy = proxy
        self.coordinator = coordinator
        self.homeserver = homeserver
        self.paths = paths
        self.keychain = keychain
        self.namespace = namespace
        self.custodian = custodian
        self.registry = registry
        self.logouts = logouts
        self.clocks = clocks
        self.environment = environment
    }
}

/// One signed-in device.
struct RuntimeDevice: Sendable {
    /// The user and its device on tuwunel.
    let user: TestAccount
    /// The registry row.
    let account: RegisteredAccount
}

/// The user typed a second ago, always.
struct ScenarioInput: InputIdleSource {
    /// One second.
    func idleNow() -> Duration {
        .seconds(1)
    }
}

/// Why a scenario could not be set up.
enum RuntimeScenarioError: Error {
    /// The new store's custody check did not find it usable.
    case custody
    /// A registry transition was refused.
    case registry
    /// The process runtime's ownership changes ended before it owned the account.
    case ownershipEnded
}

/// The traces of the `/sync` requests a scenario's engines issued, in order: the engine subscribes to a request's
/// byte counts with its trace before it sends it, so the newest trace is the request in flight.
final class SyncTraceLog: Sendable {
    /// The traces so far.
    private let traces = Mutex<[TraceID]>([])

    /// None yet.
    init() {}

    /// Records `trace`.
    func record(_ trace: TraceID) {
        traces.withLock { $0.append(trace) }
    }

    /// The newest trace, absent before the first request.
    var newest: TraceID? {
        traces.withLock { $0.last }
    }
}

/// The coordinator's byte source, recording the trace of every request the engines follow.
struct TracedSyncBytes: ResponseByteSource {
    /// The coordinator's source.
    let base: CoordinatorNetwork
    /// Where traces go.
    let log: SyncTraceLog

    /// Records `trace` and follows it on the coordinator.
    func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async {
        log.record(trace)
        await base.forwardReceivedBytes(of: trace, to: receive)
    }

    /// The coordinator's answer.
    func hasResponseBytes(of trace: TraceID) async -> Bool {
        await base.hasResponseBytes(of: trace)
    }
}
