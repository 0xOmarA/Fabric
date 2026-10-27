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
import FabricWork
import Foundation
import Synchronization

/// tuwunel of a guest variant behind the fault proxy with `guest_strict` on, nio peers talking to tuwunel directly, and
/// Macs: each one app process's runtime environment over its own scratch data root and its own request coordinator
/// (EI 1.36, ES 1.13.2). An account is signed in through EI's production sign-in (`SignInFlows`) and completed through
/// the production `GrantCompletion` over `AppStoreCreation`, the chain the window's sign-in sheet runs, and the runtime
/// under test is the production `ProcessRuntime`.
final class GuestPeerScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
    /// The proxy Fabric's requests go through.
    let proxy: FaultProxy
    /// The homeserver as Fabric knows it: the proxy.
    let homeserver: HomeserverURL

    /// Runs `body` against a fresh server of `variant` behind a `guest_strict` proxy and tears both down.
    static func with<Result: Sendable>(_ variant: InstanceVariant, _ body: @Sendable (GuestPeerScenario) async throws -> Result) async throws -> Result {
        let instance = try await TuwunelInstance.start(variant)
        let proxy: FaultProxy
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL)
            try await proxy.enableGuestStrict()
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let result: Swift.Result<Result, any Error>
        do {
            let scenario = GuestPeerScenario(instance: instance, proxy: proxy, homeserver: try HomeserverURL(validating: proxy.url.absoluteString))
            result = .success(try await body(scenario))
        } catch {
            result = .failure(error)
        }
        await proxy.stop()
        switch result {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try result.get()
    }

    /// A scenario of its parts.
    private init(instance: TuwunelInstance, proxy: FaultProxy, homeserver: HomeserverURL) {
        self.instance = instance
        self.proxy = proxy
        self.homeserver = homeserver
    }

    /// A new Mac whose requests go through the proxy.
    func mac(named name: String) async throws -> GuestMac {
        try await GuestMac.make(named: name, homeserver: homeserver)
    }

    /// Starts a nio peer as `account` with the EI verification and the key-delivery extensions.
    func peer(_ account: TestAccount) async throws -> NioPeer {
        let peers = HarnessEnvironment.current.peersDirectory
        return try await NioPeer.start(
            account: account, homeserver: instance.baseURL,
            extensions: [peers.appending(path: "EI", directoryHint: .isDirectory), peers.appending(path: "sync", directoryHint: .isDirectory)])
    }
}

/// One Mac: a data root, a Keychain double, a registry and one app process's runtime environment.
final class GuestMac: Sendable {
    /// The coordinator of the Mac's process.
    let coordinator: RequestCoordinator
    /// The data root.
    let paths: FabricPaths
    /// The custodian.
    let custodian: KeyCustodian
    /// The registry.
    let registry: AccountRegistry
    /// The pending server logouts.
    let logouts: PendingServerLogouts
    /// The runtime's environment.
    let environment: RuntimeEnvironment
    /// The homeserver.
    let homeserver: HomeserverURL

    /// Builds a Mac over a scratch folder named `name`.
    static func make(named name: String, homeserver: HomeserverURL) async throws -> GuestMac {
        let paths = FabricPaths(root: try TestScratch.newFolder(named: name))
        let namespace = KeychainNamespace.testRun("w124-\(UUID().uuidString.prefix(8))")
        let custodian = KeyCustodian(backend: PeerKeychain(), namespace: namespace, time: .system)
        let signals = LoopbackSignals(platform: SilentSignals())
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals)
        let credentials = CredentialStore(registry: registry)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: PeerAccounts(homeserver: homeserver), credentials: credentials, transport: URLSessionTransport(appVersion: "test"),
                time: .system, receipts: .system, spill: .memoryOnly))
        let presenter = RecordingPresenter(center: SharedNotificationCenter(), build: BuildStamp(bytes: [9, 1]), label: name)
        let board = HealthBoard()
        let environment = RuntimeEnvironment(
            role: .app, paths: paths,
            network: RuntimeNetwork(
                sender: coordinator, transfers: coordinator, bytes: CoordinatorNetwork(coordinator: coordinator),
                control: CoordinatorNetwork(coordinator: coordinator)),
            registry: registry, credentials: credentials, custodian: custodian, host: PeerHost(), bindings: StoreBindingReader(profile: .host),
            signals: signals, systemEvents: NoSystemEvents(), presenter: presenter,
            authorization: AuthorizationMonitor(presenter: presenter, role: .interface, presence: PeerInput(), time: .system, sink: board),
            board: board, attention: AttentionSource(idle: PeerInput(), time: .system), time: .system, build: BuildStamp(bytes: [9, 1]),
            renderer: NotificationTextRenderer(resolver: L10nResolver(translations: [:])),
            vocabulary: ProjectionVocabulary(spoiler: "spoiler", hiddenSpoiler: "hidden", quote: "quote", codeBlock: "code", listItem: "item"),
            temporary: TemporaryPlaintextRoot(url: try TestScratch.newFolder(named: "\(name)-plaintext")), uploadLimit: UnknownUploadLimit(),
            deliveredList: .shared, probe: NoHolderProbe())
        return GuestMac(
            coordinator: coordinator, paths: paths, custodian: custodian, registry: registry,
            logouts: try await PendingServerLogouts.open(paths, profile: .host), environment: environment, homeserver: homeserver)
    }

    /// A Mac of its parts.
    private init(
        coordinator: RequestCoordinator, paths: FabricPaths, custodian: KeyCustodian, registry: AccountRegistry, logouts: PendingServerLogouts,
        environment: RuntimeEnvironment, homeserver: HomeserverURL
    ) {
        self.coordinator = coordinator
        self.paths = paths
        self.custodian = custodian
        self.registry = registry
        self.logouts = logouts
        self.environment = environment
        self.homeserver = homeserver
    }

    /// The process runtime of the Mac's app.
    func processRuntime() throws -> ProcessRuntime {
        try ProcessRuntime(environment: environment, agentStatus: .none, logouts: logouts)
    }

    /// EI's production sign-in over the Mac's coordinator, with no browser.
    private var flows: SignInFlows {
        SignInFlows(
            sender: environment.network.sender, authenticator: NoPeerBrowser(), channel: BuildIdentity.channel,
            estimate: ServerClockEstimate(time: environment.time), time: environment.time)
    }

    /// The production completion of a grant (`GrantCompletion` over `AppStoreCreation`).
    private var completion: GrantCompletion {
        GrantCompletion(
            creation: FabricAccount.AccountCreation(stores: AppStoreCreation(environment: environment), recovery: environment.creationRecovery),
            registry: environment.registry, queue: environment.guestUpgrades)
    }

    /// Registers a guest (`kind=guest`) and creates its stored account.
    func signInAsGuest() async throws -> AccountKey {
        let session = try await flows.signInAsGuest(on: homeserver, deviceName: "Fabric on Mac")
        return try await completion.complete(.guest(session, .serverDefault))
    }

    /// Signs `user` in with `password` and creates its stored account.
    func signIn(_ user: UserId, password: String) async throws -> AccountKey {
        let session = try await flows.signIn(user: .user(user.rawValue), password: Passphrase(password), on: homeserver, deviceName: "Fabric on Mac")
        return try await completion.complete(.member(session))
    }

    /// The registry row of `account`.
    func row(of account: AccountKey) async throws -> RegisteredAccount {
        guard case .found(let row) = try await registry.account(account) else {
            throw GuestPeerError.noRow(account)
        }
        return row
    }

    /// Readers of `account`'s store under its sealing key.
    func readers(of account: AccountKey) throws -> ReaderPool {
        try ReaderPool(
            store: StoreLocation(root: paths, account: account), connections: .forRole(.host), profile: .host,
            sealing: custodian.sealingKey(for: account))
    }

    /// The access token of `account` as the proxy logs it.
    func token(of account: AccountKey) async throws -> String {
        guard case .token(let token, _, _) = await environment.credentials.current(for: account) else {
            throw GuestPeerError.noToken(account)
        }
        return token.revealForAuthorizationHeader()
    }
}

/// One account owned by a running `ProcessRuntime` of a Mac.
struct OwnedAccount: Sendable {
    /// The Mac.
    let mac: GuestMac
    /// The runtime.
    let runtime: ProcessRuntime
    /// The runtime's task.
    let running: Task<Void, Never>
    /// The account.
    let account: AccountKey
    /// Its registry row.
    let row: RegisteredAccount
    /// Its access token as the proxy logs it.
    let token: String

    /// Starts `mac`'s runtime, creates an account with `create` and waits until the runtime owns it and answered a sync.
    static func start(on mac: GuestMac, proxy: FaultProxy, _ create: (GuestMac) async throws -> AccountKey) async throws -> OwnedAccount {
        let runtime = try mac.processRuntime()
        let running = Task { await runtime.run() }
        let account: AccountKey
        do {
            account = try await create(mac)
        } catch {
            await runtime.quit(.terminating)
            await running.value
            throw error
        }
        _ = try await eventuallyFinds("the runtime owns the account", timeout: .seconds(30)) { await runtime.coordinator.runtime(of: account) }
        let owned = OwnedAccount(
            mac: mac, runtime: runtime, running: running, account: account, row: try await mac.row(of: account), token: try await mac.token(of: account))
        try await owned.waitForSync(after: 0, proxy: proxy)
        return owned
    }

    /// The same Mac's runtime started again, owning the account once more, as a relaunch of the app does.
    func relaunched(proxy: FaultProxy) async throws -> OwnedAccount {
        let runtime = try mac.processRuntime()
        let running = Task { await runtime.run() }
        let again = OwnedAccount(mac: mac, runtime: runtime, running: running, account: account, row: row, token: token)
        _ = try await again.owner()
        try await again.waitForSync(after: try await proxy.logMark(), proxy: proxy)
        return again
    }

    /// The account's runtime once the process owns it.
    func owner() async throws -> AccountRuntime {
        let runtime = runtime
        let account = account
        return try await eventuallyFinds("the runtime owns the account", timeout: .seconds(30)) { await runtime.coordinator.runtime(of: account) }
    }

    /// The server timeout of the sync engine's long poll, `RequestTiming.pollTimeout` (FabricSync keeps it internal).
    static let pollTimeout = Duration.seconds(30)

    /// How long `waitForSync(after:proxy:)` waits: two long polls, each given its whole first-byte deadline, since a mark
    /// taken just after a poll began is followed by the rest of that poll before the first request the wait counts.
    static let syncWait = TimeoutProfile.longPoll(serverTimeout: pollTimeout, attempt: 0).firstByteDeadline * 2

    /// Waits until a `/sync` of the account that reached the proxy at or after `mark` was answered 200. A poll already in
    /// flight at the mark never counts, so the wait (`syncWait`) covers the next poll wherever in its cycle the mark fell.
    func waitForSync(after mark: Int, proxy: FaultProxy) async throws {
        let token = token
        _ = try await eventuallyFinds("an answered /sync", timeout: Self.syncWait) {
            try await proxy.log(since: mark).first {
                $0.path == "/_matrix/client/v3/sync" && $0.accessToken == token && $0.status == 200 && $0.progress == .finished
            }
        }
    }

    /// Submits `payload` through the owner's production submitter on `lane`.
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane) async throws {
        _ = try await owner().submitter.submit(try Command(payload, lane: lane, origin: .ui))
    }

    /// Readers of the account's store.
    func readers() throws -> ReaderPool {
        try mac.readers(of: account)
    }

    /// Stops the runtime.
    func stop() async {
        await runtime.quit(.terminating)
        await running.value
    }
}

/// Why a scenario step failed.
enum GuestPeerError: Error {
    /// The registry has no row for the account.
    case noRow(AccountKey)
    /// The account has no readable token.
    case noToken(AccountKey)
}

/// No browser: every browser sheet is unavailable, as in the test host.
struct NoPeerBrowser: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}

/// Every account lives at the proxy.
struct PeerAccounts: AccountEndpoints {
    /// The homeserver.
    let homeserver: HomeserverURL

    /// The homeserver of any account.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        .found(homeserver)
    }
}

/// This Mac, with fixed answers.
struct PeerHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x36, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x54, count: 16))
    }
}

/// The user was idle one second ago.
struct PeerInput: InputIdleSource {
    /// One second.
    func idleNow() -> Duration {
        .seconds(1)
    }
}

/// No other process hears the signals.
final class SilentSignals: ProcessSignals {
    /// None.
    init() {}

    /// Dropped.
    func post(_ signal: FabricStore.ProcessSignal) {}

    /// No other process.
    func incoming() -> AsyncStream<FabricStore.ProcessSignal> {
        AsyncStream { $0.finish() }
    }
}

/// A login Keychain in memory, always unlocked.
final class PeerKeychain: KeychainBackend {
    /// The items.
    private let items = Mutex<[KeychainItemName: [UInt8]]>([:])

    /// An empty keychain.
    init() {}

    /// Reads.
    func read(_ item: KeychainItemName) -> KeychainRead {
        items.withLock { $0[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound) }
    }

    /// Adds without replacing.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        items.withLock { items in
            guard items[item] == nil else {
                return .duplicateItem
            }
            items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Replaces an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        items.withLock { items in
            guard items[item] != nil else {
                return .itemNotFound
            }
            items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        items.withLock { $0.removeValue(forKey: item) == nil ? .itemNotFound : .success }
    }
}
