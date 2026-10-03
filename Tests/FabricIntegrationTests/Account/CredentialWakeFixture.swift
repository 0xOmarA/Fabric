import CryptoKit
import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricStore
import Foundation
import Synchronization

/// A signed-in account wired the way the runtime wires it: a bound account store with a sealed `credentials`
/// row, its sealing-key item in an in-memory keychain, the custody check, a `CredentialStore` attached to the
/// store's readers and following the account's sealing key, and a `RequestCoordinator` that reads its tokens
/// from that store over a recording transport.
///
/// The item bytes and the store's key check are built with CryptoKit from EI 1.6's layout, independently of
/// FabricAccount's codec. Reads through the store are counted, so a request spinning through `unavailable`
/// shows as extra reads.
struct CredentialWakeFixture: Sendable {
    /// The account.
    let account: AccountKey
    /// The keychain the custody check reads.
    let keychain: LockableKeychain
    /// The custody check.
    let custody: StoreCustody
    /// The custodian, for the account's sealing-key slot.
    let custodian: KeyCustodian
    /// The credential store under test.
    let credentials: CredentialStore
    /// The coordinator's view of the credential store, counting its reads.
    let counted: CountingCredentialSource
    /// The wire.
    let transport: RecordingTransport
    /// The coordinator under test.
    let coordinator: RequestCoordinator
    /// The store's writer, released by `release()`.
    let writer: FencedWriter

    /// A store whose `credentials` row holds `token` at `generation`, checked, attached and wired.
    static func make(token: String, generation: Int64) async throws -> CredentialWakeFixture {
        let paths = FabricPaths(root: try Self.temporaryFolder())
        let account = try AccountKey("fedcba9876543210fedcba9876543210")
        let store = StoreLocation(root: paths, account: account)
        let modules = try SchemaModuleSet.accountStore([DataCoreModule.self, AccountModule.self])
        let storeID = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let keyBytes = (0..<32).map { UInt8(($0 * 11 + 5) % 256) }
        let host = FixedHost()
        let keychain = LockableKeychain()
        let namespace = KeychainNamespace.testRun("credential-wake")
        let custodian = KeyCustodian(backend: keychain, namespace: namespace, time: .system)
        let custody = StoreCustody(custodian: custodian, host: host, bindings: StoreBindingReader(profile: .host), root: paths)
        let sealing = custodian.sealingKey(for: account)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: sealing, feed: ChangeFeed())
        let binding = NewIdentityBinding(
            storeID: storeID, userId: try UserId("@carol:example.org"), deviceId: try DeviceId("CAROLDEVICE"),
            hostUUID: try host.hostUUID(), keyCheck: try KeyCheck(bytes: Self.keyCheck(key: keyBytes, storeID: storeID)),
            bootSession: try host.bootSession(), build: BuildIdentity.buildNumber)
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            try IdentityBindingRecord.create(binding, in: &txn)
        }
        keychain.place(namespace.sealingKeyItem(account), bytes: [1] + storeID.bytes + keyBytes + Array(repeating: 0, count: 8))
        guard case .usable = await custody.check(account, deadline: .launch) else {
            throw CredentialWakeSetupError.custodyNotUsable
        }
        _ = try await writer.write(.commandImport(TraceID.random()), context: Self.context) { txn throws(StoreFailure) in
            let sealed = try txn.seal(
                Array(token.utf8), column: AccountSealedColumns.accessToken, rowKey: AccountSealedColumns.credentialsRowKey)
            try txn.execute(CredentialsUpsert.upsert, Parameters(generation, sealed), effect: .bookkeeping)
        }
        let credentials = CredentialStore(registry: try await Self.activeRegistry(paths, account: account))
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: sealing)
        await credentials.attach(account, readers: readers, route: .owner(NoRefresh()))
        let counted = CountingCredentialSource(wrapping: credentials)
        let transport = RecordingTransport()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: OneAccount(account: account, homeserver: try HomeserverURL(validating: "https://example.org")),
                credentials: counted, transport: transport, time: .system, spill: .memoryOnly))
        return CredentialWakeFixture(
            account: account, keychain: keychain, custody: custody, custodian: custodian, credentials: credentials,
            counted: counted, transport: transport, coordinator: coordinator, writer: writer)
    }

    /// Starts a capabilities read, waits until it has read the token as `unavailable`, then runs `whileWaiting`
    /// while the credential store follows the account's sealing key (as the account runtime does from attach to
    /// detach), and returns what `whileWaiting` observed with the read's outcome once the read ends.
    ///
    /// The follower starts only after the read first waits, so the read subscribes while the store still
    /// remembers the generation it read readable on attach: a source that replayed it would wake the read at once.
    func readFollowingSealingKey<Observed: Sendable>(
        _ whileWaiting: () async throws -> Observed
    ) async throws -> WokenRead<Observed> {
        try await withThrowingTaskGroup(of: CapabilitiesRead?.self) { group in
            group.addTask { await readCapabilities() }
            await counted.firstUnavailableRead()
            group.addTask {
                await credentials.follow(account, sealingKey: custodian.sealingKey(for: account))
                return nil
            }
            let observed = try await whileWaiting()
            let outcome = try await group.first { $0 != nil }
            group.cancelAll()
            return WokenRead(observed: observed, outcome: outcome.flatMap { $0 })
        }
    }

    /// Reads the server's capabilities through the coordinator with the account's required token.
    func readCapabilities() async -> CapabilitiesRead {
        do throws(NetworkFailure) {
            _ = try await coordinator.read(
                GetCapabilities(), scope: .account(account),
                options: ReadOptions(base: SendOptions(priority: .userInitiated, dependency: .homeserverOnly, trace: .random())))
            return .received
        } catch {
            return .failed(error)
        }
    }

    /// Releases the store's writer.
    func release() async {
        await writer.release()
    }

    /// The registry of `paths` with `account` registered and moved to `active`, as login leaves it.
    private static func activeRegistry(_ paths: FabricPaths, account: AccountKey) async throws -> AccountRegistry {
        let registry = try await AccountRegistry.open(paths, writer: .app, profile: .host, signals: SilentSignals())
        let row = try await registry.create(
            NewRegistration(
                key: account, userId: try UserId("@carol:example.org"), deviceId: try DeviceId("CAROLDEVICE"),
                homeserver: try HomeserverURL(validating: "https://example.org")))
        guard case .applied(let creating) = try await registry.transition(account, from: row.sequence, to: .creating(.creatingStore)),
            case .applied = try await registry.transition(account, from: creating.sequence, to: .active)
        else {
            throw CredentialWakeSetupError.registryNotActive
        }
        return registry
    }

    /// HMAC-SHA-256(key, "fabric.sealing.check" ‖ store ID), computed with CryptoKit.
    private static func keyCheck(key: [UInt8], storeID: StoreID) -> [UInt8] {
        Array(
            HMAC<SHA256>.authenticationCode(
                for: Array("fabric.sealing.check".utf8) + storeID.bytes, using: SymmetricKey(data: key)))
    }

    /// A fresh, empty temporary folder.
    private static func temporaryFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-credential-wake-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A commit context for the fixture's writes.
    private static var context: CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
}

/// What a test observed while a read waited, and how the read ended.
struct WokenRead<Observed: Sendable>: Sendable {
    /// What the test observed while the read waited.
    let observed: Observed
    /// How the read ended; `nil` only if the read never ended before the group did.
    let outcome: CapabilitiesRead?
}

/// How a capabilities read through the coordinator ended.
enum CapabilitiesRead: Sendable, Equatable {
    /// The server answered and the response decoded.
    case received
    /// The coordinator returned this failure.
    case failed(NetworkFailure)
}

/// A keychain in memory that can be locked: while locked every call answers `errSecInteractionNotAllowed`, the
/// status a locked login keychain gives a process that may not show a dialog (EI 1.6, K3).
final class LockableKeychain: KeychainBackend {
    /// The items and the lock.
    private let state = Mutex(LockableKeychainState())

    /// An empty, unlocked keychain.
    init() {}

    /// Writes an item as login left it, without going through the custodian.
    func place(_ item: KeychainItemName, bytes: [UInt8]) {
        state.withLock { $0.items[item] = bytes }
    }

    /// Locks or unlocks the keychain.
    func set(_ lock: KeychainLock) {
        state.withLock { $0.lock = lock }
    }

    /// Reads the item.
    func read(_ item: KeychainItemName) -> KeychainRead {
        state.withLock { state in
            switch state.lock {
            case .locked: return .failed(.interactionNotAllowed)
            case .unlocked: return state.items[item].map { .found(SecretBytes($0)) } ?? .failed(.itemNotFound)
            }
        }
    }

    /// Refuses: the fixture's flows never add an item.
    func add(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        .interactionNotAllowed
    }

    /// Refuses: the fixture's flows never mirror a watermark.
    func update(_ item: KeychainItemName, value: SecretBytes) -> KeychainStatus {
        .interactionNotAllowed
    }

    /// Refuses: the fixture's flows never delete an item.
    func delete(_ item: KeychainItemName) -> KeychainStatus {
        .interactionNotAllowed
    }
}

/// Whether a `LockableKeychain` answers.
enum KeychainLock: Sendable {
    /// Every call answers `errSecInteractionNotAllowed`.
    case locked
    /// Calls answer from the items.
    case unlocked
}

/// The state of a `LockableKeychain`.
private struct LockableKeychainState {
    /// Item values.
    var items: [KeychainItemName: [UInt8]] = [:]
    /// The lock.
    var lock = KeychainLock.unlocked
}

/// The coordinator's credential source: forwards to the credential store and counts its token reads, and lets
/// a test wait until a read answered `unavailable`.
final class CountingCredentialSource: CredentialSource {
    /// The store every call goes to.
    private let wrapped: CredentialStore
    /// The reads so far and the callers waiting for an `unavailable` read.
    private let state = Mutex(ReadTally())

    /// A counting view of `wrapped`.
    init(wrapping wrapped: CredentialStore) {
        self.wrapped = wrapped
    }

    /// The token reads so far.
    var reads: Int {
        state.withLock { $0.reads }
    }

    /// Returns once a read has answered `unavailable`.
    func firstUnavailableRead() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let seen = state.withLock { tally -> Bool in
                guard tally.unavailableSeen else {
                    tally.waiting.append(continuation)
                    return false
                }
                return true
            }
            if seen {
                continuation.resume()
            }
        }
    }

    /// Reads through the store and counts the read.
    func current(for account: AccountKey) async -> CredentialRead {
        let read = await wrapped.current(for: account)
        let released = state.withLock { tally -> [CheckedContinuation<Void, Never>] in
            tally.reads += 1
            guard case .unavailable = read else {
                return []
            }
            tally.unavailableSeen = true
            defer { tally.waiting.removeAll() }
            return tally.waiting
        }
        released.forEach { $0.resume() }
        return read
    }

    /// Forwards the rejection.
    func tokenRejected(_ rejection: TokenRejection) async -> CredentialRecovery {
        await wrapped.tokenRejected(rejection)
    }

    /// Forwards the subscription.
    func generationChanges(_ account: AccountKey) -> AsyncStream<CredentialGeneration> {
        wrapped.generationChanges(account)
    }
}

/// The reads a `CountingCredentialSource` saw.
private struct ReadTally {
    /// Token reads.
    var reads = 0
    /// Whether a read answered `unavailable`.
    var unavailableSeen = false
    /// Callers of `firstUnavailableRead()`.
    var waiting: [CheckedContinuation<Void, Never>] = []
}

/// A wire that records every request and answers each at once with `200 {"capabilities":{}}`.
final class RecordingTransport: HTTPTransport {
    /// The requests so far.
    private let log = Mutex<[TransportRequest]>([])

    /// No requests yet.
    init() {}

    /// The requests so far.
    var requests: [TransportRequest] {
        log.withLock { $0 }
    }

    /// Records and answers the request.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        log.withLock { $0.append(request) }
        let body = Array(#"{"capabilities":{}}"#.utf8)
        observer.transportReceivedHead()
        observer.transportReceived(byteCount: body.count)
        observer.transportFinished(.response(TransportResponse(status: 200, headers: ResponseHeaders(fields: []), body: .memory(body))))
        return AnsweredExchange()
    }

    /// Nothing to flush.
    func flushConnections() async {}
}

/// The handle of an exchange that completed when it started.
private struct AnsweredExchange: TransportHandle {
    /// Nothing left to cancel.
    func cancel() {}
}

/// One account with a fixed homeserver.
private struct OneAccount: AccountEndpoints {
    /// The account.
    let account: AccountKey
    /// Its homeserver.
    let homeserver: HomeserverURL

    /// The homeserver of the fixture's account.
    func homeserver(of account: AccountKey) async -> HomeserverLookup {
        account == self.account ? .found(homeserver) : .notRegistered
    }
}

/// An owner refresher the fixture never reaches: no token is rejected.
private struct NoRefresh: CredentialRefreshing {
    /// Waits for the owner, which is never asked.
    func refresh(after rejection: TokenRejection) async -> CredentialRecovery {
        .waitForOwner
    }
}

/// This Mac, with fixed answers.
private struct FixedHost: HostIdentitySource {
    /// A fixed host UUID.
    func hostUUID() throws(HostIdentityError) -> HostUUID {
        try HostUUID(bytes: Array(repeating: 0x33, count: 16))
    }

    /// A fixed boot session.
    func bootSession() throws(HostIdentityError) -> BootSessionUUID {
        try BootSessionUUID(bytes: Array(repeating: 0x44, count: 16))
    }
}

/// A process-signal sink that drops what is posted.
private struct SilentSignals: ProcessSignals {
    /// Drops `signal`.
    func post(_ signal: ProcessSignal) {}

    /// No incoming signals.
    func incoming() -> AsyncStream<ProcessSignal> {
        AsyncStream { $0.finish() }
    }
}

/// Writes the one `credentials` row (legacy API, idle refresh, no schedule).
private enum CredentialsUpsert: StoreStatement {
    /// Insert or replace the row.
    case upsert

    /// Generation and sealed access token.
    typealias Bindings = Parameters<Int64, SealedBlob>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO credentials
          (id, generation, auth_api, access_token, refresh_token, oauth_session, refresh_state, refresh_due_at, expires_at)
        VALUES (1, ?, 1, ?, NULL, NULL, 1, NULL, NULL)
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// A fixture step that did not reach the state the test starts from.
enum CredentialWakeSetupError: Error {
    /// The custody check did not find the store usable.
    case custodyNotUsable
    /// The registry did not reach `active`.
    case registryNotActive
}
