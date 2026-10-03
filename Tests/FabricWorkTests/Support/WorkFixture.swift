import CryptoKit
import FabricCore
import FabricStore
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

    /// A fixture under `rootURL`, creating the account store unless the caller opens an existing root.
    init(rootURL: URL, creation: FixtureCreation = .createStore) throws {
        self.rootURL = rootURL
        root = FabricPaths(root: rootURL)
        account = try AccountKey("fedcba9876543210fedcba9876543210")
        store = StoreLocation(root: root, account: account)
        modules = try SchemaModuleSet.accountStore([WorkModule.self, TestEffectsModule.self])
        keys = FixedKeys()
        if case .createStore = creation {
            _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        }
    }

    /// A fixture in a fresh temporary folder.
    static func fresh() throws -> WorkFixture {
        try WorkFixture(rootURL: TemporaryFolder.make())
    }

    /// Acquires the store as `role` and builds its writer, publishing to `feed`.
    func writer(role: ProcessRole = .app, feed: ChangeFeed) async throws -> FencedWriter {
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: role, wait: .immediate)
        return try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
    }

    /// A reader pool on the store.
    func readers() throws -> ReaderPool {
        try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
    }

    /// The account's inbox.
    func inbox(role: ProcessRole = .app) async throws -> InboxWriter {
        try await InboxWriter.open(store.paths, profile: ConnectionProfile(role), sealing: keys, modules: .inbox)
    }

    /// One owner process's pieces: writer, readers and feed.
    func owner(role: ProcessRole = .app) async throws -> Owner {
        let feed = ChangeFeed()
        return Owner(writer: try await writer(role: role, feed: feed), readers: try readers(), feed: feed)
    }

    /// Moves the store to `initialized` as the app's first sync would, so the agent may own it (backbone 2.6:
    /// the agent owns only initialised stores), and releases the app's ownership.
    func markInitialized() async throws {
        let app = try await owner(role: .app)
        try await app.write { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        await app.release()
    }

    /// A commit context for tests.
    static var context: CommitContext {
        let now = ContinuousClock.now
        return CommitContext(attention: .none, now: now, receivedAt: now)
    }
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

/// Whether a fixture creates its store.
enum FixtureCreation {
    /// Create the account store.
    case createStore
    /// Use the store already under the root (a child process).
    case useExisting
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

/// Temporary folders for tests.
enum TemporaryFolder {
    /// A new, empty folder.
    static func make() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-work-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
