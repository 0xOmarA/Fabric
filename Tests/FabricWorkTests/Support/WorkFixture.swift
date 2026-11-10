import CryptoKit
import FabricCore
import FabricJSON
import FabricStore
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation
import Synchronization

/// A temporary Fabric root with one account store (modules `core`, `work` and the test effects module), and
/// the pieces the engine and importer tests build around it.
struct WorkFixture {
    /// The data root.
    let root: FabricPaths
    /// The folder of the root.
    let rootURL: URL
    /// The account.
    let account: AccountKey
    /// The account's store.
    let store: StoreLocation
    /// The account-store modules.
    let modules: SchemaModuleSet
    /// The sealing key source.
    let keys: FixedKeys

    /// A fixture over the root at `rootURL` whose account store already exists (a successor opening a root an earlier
    /// fixture created, or a power cut's image of one).
    init(existingRoot rootURL: URL) throws {
        self.rootURL = rootURL
        root = FabricPaths(root: rootURL)
        account = try AccountKey("fedcba9876543210fedcba9876543210")
        store = StoreLocation(root: root, account: account)
        modules = try SchemaModuleSet.accountStore([WorkModule.self, TestEffectsModule.self])
        keys = FixedKeys()
    }

    /// A fixture in a fresh folder of the test's scratch scope (the suite carries `.scratchDirectory`), its account
    /// store cloned from the process's template for these modules (`StoreTemplates`): the store `AccountStoreFile.create`
    /// makes, without running its creation for every test.
    static func fresh() async throws -> WorkFixture {
        let fixture = try WorkFixture(existingRoot: TestScratch.newFolder(named: "work"))
        _ = try await StoreTemplates.createAccountStore(fixture.store, modules: fixture.modules, creator: .app)
        return fixture
    }

    /// Acquires the store as `role` and builds its writer, publishing to `feed`.
    func writer(role: ProcessRole = .app, feed: ChangeFeed) async throws -> FencedWriter {
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: role, wait: .immediate)
        return try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
    }

    /// A reader pool of `count` connections on the store (a host's two unless a test needs more).
    func readers(_ count: Int = 2) throws -> ReaderPool {
        try ReaderPool(store: store, connections: ReaderCount(count), profile: .host, sealing: keys)
    }

    /// The account's inbox.
    func inbox(role: ProcessRole = .app) async throws -> InboxWriter {
        try await InboxWriter.open(store.paths, profile: ConnectionProfile(role), sealing: keys, modules: .inbox)
    }

    /// One owner process's pieces: writer, a pool of `readers` readers and feed.
    func owner(role: ProcessRole = .app, readers count: Int = 2) async throws -> Owner {
        let feed = ChangeFeed()
        return Owner(writer: try await writer(role: role, feed: feed), readers: try readers(count), feed: feed)
    }

    /// One app owner's pieces whose two readers unseal with `readerKeys` and whose writer unseals with the fixture's
    /// key: a test that makes the key unavailable to the engine's snapshots (`SwitchableKeys`) gives every read of a
    /// sealed payload storage trouble while the engine's writes go on.
    func owner(readerKeys: any SealingKeyProvider) async throws -> Owner {
        let feed = ChangeFeed()
        let readers = try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: readerKeys)
        return Owner(writer: try await writer(feed: feed), readers: readers, feed: feed)
    }

    /// Moves the store to `initialized` as the app's first sync would, so the agent may own it (backbone 2.6:
    /// the agent owns only initialised stores), and releases the app's ownership.
    func markInitialized() async throws {
        let app = try await owner(role: .app)
        try await app.write { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        await app.release()
    }

    /// A commit context for tests, at the instant of a manual clock nobody advances: the work these tests check never
    /// reads the time of a test's own commit.
    static var context: CommitContext {
        let now = commitClock.continuousInstant
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }

    /// The clock of `context`.
    private static let commitClock = ManualClock()
}

/// The pieces of one owner process.
struct Owner {
    /// The fenced writer.
    let writer: FencedWriter
    /// The reader pool.
    let readers: ReaderPool
    /// The change feed.
    let feed: ChangeFeed

    /// Every intent header of any state, read in a snapshot.
    func allIntents() async throws -> [IntentHeader] {
        try await readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(AllIntentsQuery.all, NoBindings())
        }.value
    }

    /// The header of one intent, or `noRow`.
    func header(_ id: IntentID) async throws -> IntentLookup<IntentHeader> {
        try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.header(of: id, in: snapshot) }.value
    }

    /// The decoded payload of one intent of `Kind`.
    func payload<Kind: IntentKind>(_ id: IntentID, as kind: Kind.Type) async throws -> IntentPayloadLookup<Kind.Payload> {
        try await readers.read { snapshot throws(StoreFailure) in
            try IntentRecords.payload(of: id, as: kind, in: snapshot)
        }.value
    }

    /// The source of one intent.
    func source(_ id: IntentID) async throws -> IntentLookup<IntentSource> {
        try await readers.read { snapshot throws(StoreFailure) in try IntentRecords.source(of: id, in: snapshot) }.value
    }

    /// The `last_failure` of one intent: one element when the column is set, none when it is NULL or the
    /// row does not exist.
    func lastFailure(_ id: IntentID) async throws -> [String] {
        try await readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(LastFailureQuery.ofIntent, id.bytes)
        }.value
    }

    /// The number of `imported_command` tombstones.
    func tombstoneCount() async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(TombstoneCountQuery.count, NoBindings()).first ?? 0
        }.value
    }

    /// Runs `body` in one test transaction.
    func write<Value: Sendable>(_ body: @escaping @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value)
        async throws -> Value
    {
        try await writer.write(.commandImport(TraceID.random()), context: WorkFixture.context, body).value
    }

    /// Releases ownership, as a killed process would by losing its lock.
    func release() async {
        await writer.release()
    }
}

/// Every intent header of any state, in creation order.
enum AllIntentsQuery: StoreQuery {
    /// All rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One header.
    typealias Row = IntentHeader

    /// The SQL.
    var sql: StaticString {
        """
        SELECT intent_id, kind, idempotency_key, lane, lane_seq, state, step, payload_version, attempts,
               park_reason, terminal_reason, created_commit, trace
        FROM intent ORDER BY created_commit, intent_id
        """
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// The `last_failure` of one intent when it is set.
enum LastFailureQuery: StoreQuery {
    /// The column of the intent with the bound ID.
    case ofIntent

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// The failure class name.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT last_failure FROM intent WHERE intent_id = ? AND last_failure IS NOT NULL" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// The number of `imported_command` tombstones.
enum TombstoneCountQuery: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM imported_command" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Overwrites one counter column of an intent with a value Fabric itself never writes, so tests can show how
/// the engine and the creator treat a corrupt or exhausted row.
enum IntentCounterOverwrite: StoreStatement {
    /// Sets `lane_seq`.
    case lanePosition
    /// Sets `attempts`.
    case attempts

    /// The new value and the intent ID.
    typealias Bindings = Parameters<Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .lanePosition: "UPDATE intent SET lane_seq = ? WHERE intent_id = ?"
        case .attempts: "UPDATE intent SET attempts = ? WHERE intent_id = ?"
        }
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Parks an intent as the engine's park writes it, without the engine: for tests of what the stored rows say about a
/// parked head, where running an engine to park it would only add a wait.
enum IntentParkOverwrite: StoreStatement {
    /// Sets `state` to parked with a reason.
    case park

    /// The stored reason and the intent ID.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL of the engine's park (`IntentParkStatement`).
    var sql: StaticString {
        "UPDATE intent SET state = 3, park_reason = ?, terminal_reason = NULL WHERE intent_id = ?"
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }

    /// The stored text of `reason`.
    static func stored(_ reason: ParkReason) -> String {
        String(decoding: reason.jsonValue().encoded(), as: UTF8.self)
    }
}

/// A sealing key source holding one fixed key, the same in every process of a test.
final class FixedKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey

    /// The fixed key: SHA-256 of a constant.
    init() {
        let bytes = Array(SHA256.hash(data: Data("fabric work tests".utf8)))
        guard let key = try? SealingKey(SecretBytes(bytes)) else {
            preconditionFailure("a SHA-256 digest is 32 bytes")
        }
        self.key = key
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}

/// The fixture's key, which a test can make unavailable as a locked keychain makes it: while it is locked, every unseal
/// through it fails with `sealingKeyUnavailable`, storage trouble the engine retries after a local backoff (backbone
/// 5.2).
final class SwitchableKeys: SealingKeyProvider {
    /// The key while unlocked.
    private let keys = FixedKeys()
    /// Whether the key is unavailable now.
    private let locked = Mutex(false)

    /// An unlocked key.
    init() {}

    /// Makes the key unavailable.
    func lock() {
        locked.withLock { $0 = true }
    }

    /// Makes the key available again.
    func unlock() {
        locked.withLock { $0 = false }
    }

    /// The fixture's key, or `locked` while locked.
    func currentSealingKey() -> SealingKeyRead {
        locked.withLock { $0 } ? .unavailable(.locked) : keys.currentSealingKey()
    }
}
