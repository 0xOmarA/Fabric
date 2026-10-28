import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricNet
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestScratch
import Foundation
import Synchronization

/// tuwunel with the fault proxy in front of it, the real coordinator, and signed-in Fabric accounts whose stores,
/// sealing keys, credentials and registry rows are what login leaves (EI 1.9): the starting point of the logout
/// journal's integration tests (EI 1.11, C66).
///
/// Each account is a device tuwunel registered with a password; its legacy access token is the store's sealed
/// credential. The wipe lease comes from `FileLeaseAcquirer` the way PN's `OwnershipCoordinator` takes it when
/// no owner exists in its process, and notification removal is recorded.
final class LogoutScenario: Sendable {
    /// The server.
    let instance: TuwunelInstance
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
    /// Network observations for the coordinator.
    private let network: AsyncStream<NetworkObservation>.Continuation

    /// The store modules of a signed-in account.
    static var modules: SchemaModuleSet {
        get throws { try SchemaModuleSet.accountStore([DataCoreModule.self, AccountModule.self]) }
    }

    /// Runs `body` against a fresh server, proxy and coordinator, and tears everything down.
    static func with<Result: Sendable>(_ body: @Sendable (LogoutScenario) async throws -> Result) async throws -> Result {
        let instance = try await TuwunelInstance.start(InstanceVariant(suite: "logout"))
        let proxy: FaultProxy
        do {
            proxy = try await FaultProxy.start(upstream: instance.baseURL)
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        let (observations, network) = AsyncStream.makeStream(of: NetworkObservation.self)
        let result: Swift.Result<Result, any Error> = await withTaskGroup(of: Void.self) { group in
            let outcome: Swift.Result<Result, any Error>
            do {
                let scenario = try await LogoutScenario.make(instance: instance, proxy: proxy, network: network)
                group.addTask { await scenario.coordinator.follow(observations) }
                outcome = .success(try await body(scenario))
            } catch {
                outcome = .failure(error)
            }
            network.finish()
            await group.waitForAll()
            return outcome
        }
        await proxy.stop()
        switch result {
        case .success: await instance.stop()
        case .failure: await instance.stop(retaining: .keep)
        }
        return try result.get()
    }

    /// A new user signed in on a new Fabric device: store, binding, sealing item, credentials, `active` row, and a
    /// file in the account's media cache.
    func signIn(_ prefix: String) async throws -> SignedInDevice {
        let user = try await instance.registerUser(prefix: prefix)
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
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        guard case .usable = await custody.check(account, deadline: .launch) else {
            await writer.release()
            throw LogoutScenarioError.custody
        }
        let tokens = IssuedTokens(
            access: AccessToken(user.accessToken), refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer))
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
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
                time: .system, jitter: .none))
    }

    /// The confirmation dialog's consent for `device`.
    func consent(_ device: SignedInDevice) -> DestructiveConsent {
        DestructiveConsent(confirming: .account(device.account))
    }

    /// Whether tuwunel still accepts `device`'s token, asked directly (not through the proxy).
    func tokenAccepted(_ device: SignedInDevice) async throws -> Bool {
        let response = try await HarnessHTTP(baseURL: instance.baseURL).send(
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

    /// Sends `observation` to the coordinator and waits until it applied it.
    func observe(_ observation: NetworkObservation) async throws {
        let before = await coordinator.networkFollowProgress.observationsApplied
        network.yield(observation)
        try await eventually("the coordinator applies \(observation)") {
            await coordinator.networkFollowProgress.observationsApplied > before
        }
    }

    /// The commit context of the scenario's writes.
    static var context: CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// Builds the scenario's parts.
    private static func make(
        instance: TuwunelInstance, proxy: FaultProxy, network: AsyncStream<NetworkObservation>.Continuation
    ) async throws -> LogoutScenario {
        let folder = try TestScratch.newFolder(named: "logout")
        let paths = FabricPaths(root: folder)
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let keychain = MemoryKeychain()
        let namespace = KeychainNamespace.testRun("w53-\(UUID().uuidString.prefix(8))")
        let signals = CountingSignals()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: AnyAccountAt(homeserver: homeserver), credentials: NoStoredCredentials(),
                transport: URLSessionTransport(appVersion: "test"), time: .system, spill: .memoryOnly))
        return LogoutScenario(
            instance: instance, proxy: proxy, coordinator: coordinator, homeserver: homeserver, paths: paths, keychain: keychain,
            namespace: namespace, custodian: KeyCustodian(backend: keychain, namespace: namespace, time: .system),
            registry: try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: signals),
            logouts: try await PendingServerLogouts.open(paths, profile: .host), signals: signals, removals: NotificationRemovals(),
            network: network)
    }

    /// A scenario of its parts.
    private init(
        instance: TuwunelInstance, proxy: FaultProxy, coordinator: RequestCoordinator, homeserver: HomeserverURL, paths: FabricPaths,
        keychain: MemoryKeychain, namespace: KeychainNamespace, custodian: KeyCustodian, registry: AccountRegistry,
        logouts: PendingServerLogouts, signals: CountingSignals, removals: NotificationRemovals,
        network: AsyncStream<NetworkObservation>.Continuation
    ) {
        self.instance = instance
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
/// the lease.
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
    func incoming() -> AsyncStream<FabricStore.ProcessSignal> {
        AsyncStream { $0.finish() }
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

/// A keychain in memory with the system's add, update, read and delete semantics, which can be locked.
final class MemoryKeychain: KeychainBackend {
    /// The items and the lock.
    private let state = Mutex(MemoryKeychainState())

    /// An empty keychain.
    init() {}

    /// Writes an item as login left it.
    func place(_ item: KeychainItemName, bytes: [UInt8]) {
        state.withLock { $0.items[item] = bytes }
    }

    /// The item's value, if any.
    func value(of item: KeychainItemName) -> [UInt8]? {
        state.withLock { $0.items[item] }
    }

    /// Locks or unlocks.
    func set(_ lock: KeychainLock) {
        state.withLock { $0.lock = lock }
    }

    /// Reads.
    func read(_ item: KeychainItemName) -> KeychainRead {
        state.withLock { state in
            guard case .unlocked = state.lock else {
                return .failed(.interactionNotAllowed)
            }
            return state.items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound)
        }
    }

    /// Adds without replacing.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        state.withLock { state in
            guard case .unlocked = state.lock else {
                return .interactionNotAllowed
            }
            guard state.items[item] == nil else {
                return .duplicateItem
            }
            state.items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Replaces an existing item.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        state.withLock { state in
            guard case .unlocked = state.lock else {
                return .interactionNotAllowed
            }
            guard state.items[item] != nil else {
                return .itemNotFound
            }
            state.items[item] = value.withSecretBytes { $0 }
            return .success
        }
    }

    /// Deletes.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        state.withLock { state in
            guard case .unlocked = state.lock else {
                return .interactionNotAllowed
            }
            return state.items.removeValue(forKey: item) == nil ? .itemNotFound : .success
        }
    }
}

/// The state of a `MemoryKeychain`.
private struct MemoryKeychainState {
    /// Item values.
    var items: [KeychainItemName: [UInt8]] = [:]
    /// The lock.
    var lock = KeychainLock.unlocked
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
