import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestHarness
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization

/// tuwunel with the fault proxy in front of it, the real coordinator, and signed-in Fabric accounts whose stores,
/// sealing keys, credentials and registry rows are what login leaves (EI 1.9): the starting point of the logout
/// journal's integration tests (EI 1.11, C66).
///
/// Each account is a device tuwunel registered with a password; its legacy access token is the store's sealed
/// credential. The wipe lease comes from `FileLeaseAcquirer` the way PN's `OwnershipCoordinator` takes it when
/// no owner exists in its process, and notification removal is recorded.
///
/// One test clock (`time`) drives the coordinator, the journal and the instants of the scenario's commits, so no
/// deadline, backoff or debounce passes unless the test moves it; the custodian runs on clocks of its own that nothing
/// moves, so a custody deadline never parks a sleeper on `time`. The coordinator follows the network as tracked work of
/// `time` over a `NetworkFeed`, so `observe(_:)` returns once the coordinator applied the observation.
final class LogoutScenario: Sendable {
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
    /// The keychain.
    let keychain: MemoryKeychain
    /// The keychain namespace of the run.
    let namespace: KeychainNamespace
    /// The custodian.
    let custodian: KeyCustodian
    /// The registry, opened as the app.
    let registry: AccountRegistry
    /// The registry's pending-logout rows.
    let logouts: PendingServerLogouts
    /// The signals posted.
    let signals: CountingSignals
    /// The accounts whose notifications were removed, in order.
    let removals: NotificationRemovals
    /// The clocks of the coordinator, the journal and the scenario's commits.
    let time: TestTimeSource
    /// Network observations for the coordinator.
    private let network: NetworkFeed

    /// The store modules of a signed-in account.
    static var modules: SchemaModuleSet {
        get throws { try SchemaModuleSet.accountStore([DataCoreModule.self, AccountModule.self]) }
    }

    /// Runs `body` against a fresh server (`homeserver` of `configuration`), proxy and coordinator, and tears everything
    /// down.
    static func with<Result: Sendable>(
        homeserver: HomeserverKind = .tuwunel, configuration: ServerConfiguration = .standard, _ body: @Sendable (LogoutScenario) async throws -> Result
    ) async throws -> Result {
        let server = try await ScenarioServer.open(configuration, homeserver: homeserver)
        let proxy: FaultProxy
        do {
            proxy = try await server.proxy(clock: .real)
        } catch {
            await server.close(retaining: .keep)
            throw error
        }
        let network = NetworkFeed()
        let scenario: LogoutScenario
        do {
            scenario = try await LogoutScenario.make(server: server, proxy: proxy, network: network)
        } catch {
            return try await server.close(proxy, after: Swift.Result<Result, any Error>.failure(error))
        }
        let follow = scenario.time.activity.root("net.follow") { await scenario.coordinator.follow(network.observations) }
        let result: Swift.Result<Result, any Error>
        do {
            result = .success(try await body(scenario))
        } catch {
            result = .failure(error)
        }
        network.finish()
        await follow.value
        return try await server.close(proxy, after: result)
    }

    /// A new user signed in on a new Fabric device: store, binding, sealing item, credentials, `active` row, and a
    /// file in the account's media cache.
    func signIn(_ prefix: String) async throws -> SignedInDevice {
        let user = try await server.registerUser(prefix: prefix)
        let tokens = IssuedTokens(
            access: AccessToken(user.accessToken), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        return try await install(user, tokens: tokens)
    }

    /// A new user signed in on a new Fabric device by a password sign-in that asked for a refresh token, as Fabric's own
    /// password and single sign-on sign-ins do (sent straight to the server, not through Fabric's code): the store holds
    /// the login's access and refresh tokens.
    func signInRefreshable(_ prefix: String) async throws -> SignedInDevice {
        let registered = try await server.registerUser(prefix: prefix)
        let login = RawAdminRequest(
            method: .post, path: "/_matrix/client/v3/login",
            body: [
                "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(registered.userID.rawValue)],
                "password": .string(registered.password), "refresh_token": true,
            ])
        let root = try await HarnessHTTP(baseURL: server.serverURL).send(login).requiring(status: 200..<300, path: login.path).document().root
        let access = try root.decode(String.self, at: "access_token")
        let refresh = try root.decode(String.self, at: "refresh_token")
        let user = TestAccount(
            userID: registered.userID, deviceID: try DeviceId(try root.decode(String.self, at: "device_id")), accessToken: access,
            password: registered.password)
        let tokens = IssuedTokens(
            access: AccessToken(access), refresh: .issued(RefreshToken(refresh)), lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        return try await install(user, tokens: tokens)
    }

    /// The device IDs the server lists for `device`'s user, read by another session of the user signed in with the
    /// password straight at the server (the oracle of whether a session was ended).
    func listedDevices(of device: SignedInDevice) async throws -> [String] {
        let http = HarnessHTTP(baseURL: server.serverURL)
        let login = RawAdminRequest(
            method: .post, path: "/_matrix/client/v3/login",
            body: [
                "type": "m.login.password", "identifier": ["type": "m.id.user", "user": .string(device.user.userID.rawValue)],
                "password": .string(device.user.password),
            ])
        let token = try await http.send(login).requiring(status: 200..<300, path: login.path).document().root.decode(String.self, at: "access_token")
        let devices = try await http.send(RawAdminRequest(method: .get, path: "/_matrix/client/v3/devices"), bearer: token)
            .requiring(status: 200..<300, path: "/_matrix/client/v3/devices").document().root
        return try (devices["devices"]?.elements() ?? []).map { try $0.decode(String.self, at: "device_id") }
    }

    /// Stores `user`'s device with `tokens` as login leaves it: store, binding, sealing item, credentials, `active` row,
    /// and a file in the account's media cache.
    private func install(_ user: TestAccount, tokens: IssuedTokens) async throws -> SignedInDevice {
        let account = try AccountKey(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())
        let store = StoreLocation(root: paths, account: account)
        let modules = try Self.modules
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
        guard case .usable = await custody.check(account, deadline: .launch) else {
            await writer.release()
            throw LogoutScenarioError.custody
        }
        _ = try await writer.write(.commandImport(TraceID.random()), context: context) { txn throws(StoreFailure) in
            try CredentialsRecord.create(NewCredentials(api: .legacy, tokens: tokens), in: &txn)
        }
        await writer.release()
        let row = try await registry.create(NewRegistration(key: account, userId: user.userID, deviceId: user.deviceID, homeserver: homeserver))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw LogoutScenarioError.registry
        }
        let cached = paths.account(account).mediaCache.appending(path: "thumbnail", directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: cached.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("cached".utf8).write(to: cached)
        return SignedInDevice(user: user, account: account, store: store)
    }

    /// The custody check of this process.
    var custody: StoreCustody {
        StoreCustody(custodian: custodian, host: LogoutHost(), bindings: StoreBindingReader(profile: .host), root: paths)
    }

    /// A journal as a freshly started process builds it.
    func journal() -> RegistryJournalRunner {
        RegistryJournalRunner(
            parts: JournalParts(
                registry: registry, logouts: logouts, custodian: custodian,
                planner: StoreServerLogoutPlanner(custody: custody, custodian: custodian, paths: paths, profile: .host),
                leases: FileWipeLeases(paths: paths), notifications: removals, sender: coordinator, signals: signals, paths: paths,
                time: time.timeSource, jitter: .none))
    }

    /// The confirmation dialog's consent for `device`.
    func consent(_ device: SignedInDevice) -> DestructiveConsent {
        DestructiveConsent(confirming: .account(device.account))
    }

    /// Whether tuwunel still accepts `device`'s token, asked directly (not through the proxy).
    func tokenAccepted(_ device: SignedInDevice) async throws -> Bool {
        let response = try await HarnessHTTP(baseURL: server.serverURL).send(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/account/whoami"), bearer: device.user.accessToken)
        return response.status == 200
    }

    /// What is left of `device` locally: its directory, its tombstone, its caches, its two Keychain items, its
    /// registry and pending rows.
    func remains(of device: SignedInDevice) async throws -> LocalRemains {
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) }
        let caches = paths.account(device.account).mediaCache.deletingLastPathComponent()
        return LocalRemains(
            directory: exists(device.store.paths.directory),
            tombstone: exists(LocalWipe(paths: paths).tombstone(of: device.account)),
            caches: exists(caches),
            sealingKey: keychain.value(of: namespace.sealingKeyItem(device.account)) != nil,
            pendingItem: keychain.value(of: namespace.pendingLogoutItem(device.account)) != nil,
            registryRow: try await registry.account(device.account) != .confirmedAbsent,
            pendingRow: try await logouts.lookup(device.account) != .noneOwed)
    }

    /// The `/logout` requests the proxy saw.
    func logoutRequests() async throws -> Int {
        try await proxy.log().filter { $0.method == "POST" && $0.path == "/_matrix/client/v3/logout" }.count
    }

    /// Sends `observation` to the coordinator and returns once it applied it (`NetworkFeed.apply(_:)`).
    func observe(_ observation: NetworkObservation) async {
        await network.apply(observation)
    }

    /// The commit context of the scenario's writes, stamped with the instant of the scenario's clocks.
    var context: CommitContext {
        let now = time.timeSource.continuousNow
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// Builds the scenario's parts.
    private static func make(server: ScenarioServer, proxy: FaultProxy, network: NetworkFeed) async throws -> LogoutScenario {
        let folder = try TestScratch.newFolder(named: "logout")
        let paths = FabricPaths(root: folder)
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let keychain = MemoryKeychain()
        let namespace = KeychainNamespace.testRun("w53-\(UUID().uuidString.prefix(8))")
        let signals = CountingSignals()
        let time = TestTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: AnyAccountAt(homeserver: homeserver), credentials: NoStoredCredentials(),
                transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
        return LogoutScenario(
            server: server, proxy: proxy, coordinator: coordinator, homeserver: homeserver, paths: paths, keychain: keychain,
            namespace: namespace, custodian: KeyCustodian(backend: keychain, namespace: namespace, time: TestTimeSource().timeSource),
            registry: try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals),
            logouts: try await PendingServerLogouts.open(paths, profile: .host), signals: signals, removals: NotificationRemovals(),
            time: time, network: network)
    }

    /// A scenario of its parts.
    private init(
        server: ScenarioServer, proxy: FaultProxy, coordinator: RequestCoordinator, homeserver: HomeserverURL, paths: FabricPaths,
        keychain: MemoryKeychain, namespace: KeychainNamespace, custodian: KeyCustodian, registry: AccountRegistry,
        logouts: PendingServerLogouts, signals: CountingSignals, removals: NotificationRemovals, time: TestTimeSource,
        network: NetworkFeed
    ) {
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
        self.signals = signals
        self.removals = removals
        self.time = time
        self.network = network
    }
}

/// One signed-in Fabric device.
struct SignedInDevice: Sendable {
    /// The user and its device on tuwunel.
    let user: TestAccount
    /// The Fabric account.
    let account: AccountKey
    /// Its store.
    let store: StoreLocation
}

/// What is left of an account locally.
struct LocalRemains: Sendable, Equatable {
    /// `accounts/<key>/`.
    let directory: Bool
    /// `accounts/.wipe-<key>`.
    let tombstone: Bool
    /// `<caches>/<key>/`.
    let caches: Bool
    /// The sealing-key item.
    let sealingKey: Bool
    /// The pending-logout item.
    let pendingItem: Bool
    /// The registry row.
    let registryRow: Bool
    /// The pending server logout row.
    let pendingRow: Bool

    /// Nothing at all.
    static let nothing = LocalRemains(
        directory: false, tombstone: false, caches: false, sealingKey: false, pendingItem: false, registryRow: false, pendingRow: false)
}

/// Wipe leases taken the way PN's `OwnershipCoordinator` takes them when its process does not own the account:
/// `owner.lock` through `FileLeaseAcquirer`, waiting for any holder, handed over as a writer whose release ends
/// the lease; a directory already retired is `alreadyWiped`.
struct FileWipeLeases: WipeLeaseProvider {
    /// The data root.
    let paths: FabricPaths

    /// Acquires the account's lease.
    func acquireForWipe(_ account: AccountKey) async throws(WipeLeaseFailure) -> any WipeLease {
        let store = StoreLocation(root: paths, account: account)
        let modules: SchemaModuleSet
        do {
            modules = try LogoutScenario.modules
        } catch {
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "modules")))
        }
        let lease: OwnershipLease
        do throws(OwnershipFailure) {
            lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .untilReleased)
        } catch {
            if error == .accountDirectoryMissing {
                throw .alreadyWiped
            }
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "lease: \(error)")))
        }
        do throws(StoreFailure) {
            return HeldWipeLease(
                account: account, writer: try FencedWriter(store: store, lease: lease, registry: .empty, sealing: NoSealing(), feed: ChangeFeed()))
        } catch {
            throw .store(error)
        }
    }
}

/// A lease held as a writer.
struct HeldWipeLease: WipeLease {
    /// The account.
    let account: AccountKey
    /// The writer holding the lock.
    let writer: FencedWriter

    /// Closes the writer, releasing the lock.
    func release() async {
        await writer.release()
    }
}

/// A sealing provider for a writer that never seals.
struct NoSealing: SealingKeyProvider {
    /// Never available.
    func currentSealingKey() -> SealingKeyRead {
        .unavailable(.interactionRequired)
    }
}

/// Records the accounts whose delivered notifications the wipe removed.
final class NotificationRemovals: NotificationWiping {
    /// The accounts, in order.
    private let removed = Mutex<[AccountKey]>([])

    /// Nothing removed yet.
    init() {}

    /// The removals so far.
    var accounts: [AccountKey] {
        removed.withLock { $0 }
    }

    /// Records `account`.
    func removeDelivered(account: AccountKey) async -> NotificationWipeEnd {
        removed.withLock { $0.append(account) }
        return .completed
    }
}

/// Counts the signals posted.
final class CountingSignals: ProcessSignals {
    /// The posted signals.
    private let posted = Mutex<[FabricStore.ProcessSignal]>([])

    /// None yet.
    init() {}

    /// The signals so far.
    var signals: [FabricStore.ProcessSignal] {
        posted.withLock { $0 }
    }

    /// Records `signal`.
    func post(_ signal: FabricStore.ProcessSignal) {
        posted.withLock { $0.append(signal) }
    }

    /// No other process.
    func incoming() -> TrackedStream<FabricStore.ProcessSignal> {
        .ended()
    }
}

/// Every account lives at the proxy.
struct AnyAccountAt: AccountEndpoints {
    /// The homeserver.
    let homeserver: HomeserverURL

    /// The homeserver of any account.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        .found(homeserver)
    }
}

/// A credential source with no stored credentials: the journal's requests carry their own token.
struct NoStoredCredentials: CredentialSource {
    /// Signed out.
    func current(for account: AccountKey) async -> CredentialRead {
        .notSignedIn(.loggingOut)
    }

    /// Nothing to refresh.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        .deviceRevoked
    }

    /// Never changes.
    func generationChanges(_ account: AccountKey) -> TrackedStream<CredentialGeneration> {
        let changes = TrackedStream<CredentialGeneration>.makeStream()
        changes.continuation.finish()
        return changes.stream
    }
}

/// This Mac, with fixed answers.
struct LogoutHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x35, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x53, count: 16))
    }
}

/// A scenario step that did not reach its starting state.
enum LogoutScenarioError: Error {
    /// The custody check did not find the new store usable.
    case custody
    /// The registry did not reach `active`.
    case registry
}
