import CryptoKit
import FabricAccount
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestTime
import FabricWork
import Foundation

/// A temporary account store holding DC's modules, FabricAccount's `account` and FabricE2EE's `e2ee`, with
/// its writer, readers and change feed, as the owner of one account has them.
///
/// The identity binding row that login writes (FabricAccount's login flow, a later package) is inserted
/// directly, at watermark 0 with a confirmed gate. Every commit is stamped with the instant of the test's clocks
/// (`time`), never the machine's.
struct E2EEStore: Sendable {
    /// The account's store.
    let location: StoreLocation
    /// The fenced writer.
    let writer: FencedWriter
    /// Reader snapshots.
    let readers: ReaderPool
    /// The in-process change feed the writer publishes to.
    let feed: ChangeFeed
    /// The clocks whose instant stamps the store's commits.
    let time: TimeSource

    /// A fresh store for `account`, acquired as the app, with its identity binding and `projections` registered, whose
    /// commits are stamped on `time`: the scenario's clocks, or by default clocks of the store's own that nothing moves,
    /// so every commit carries the instant the store was made at.
    static func create(
        account: AccountKey, projections: [any Projection] = [], time: TimeSource = ManualTimeSource().timeSource
    ) async throws -> E2EEStore {
        let folder = try TestScratch.newFolder(named: "e2ee")
        let location = StoreLocation(root: FabricPaths(root: folder), account: account)
        let modules = try SchemaModuleSet.accountStore(AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self])
        _ = try AccountStoreFile.create(location, modules: modules, creator: .app)
        let keys = TestSealingKey()
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(location, as: .app, wait: .immediate)
        let feed = ChangeFeed()
        ScenarioAudit.register(store: location, sealing: keys, projections: projections)
        let writer = try FencedWriter(store: location, lease: lease, registry: try ProjectionRegistry(projections), sealing: keys, feed: feed)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let store = E2EEStore(location: location, writer: writer, readers: readers, feed: feed, time: time)
        try await store.write { txn throws(StoreFailure) in try txn.execute(TestBinding.insert, NoBindings(), effect: .bookkeeping) }
        return store
    }

    /// Runs `body` in one fenced write and returns its value.
    @discardableResult
    func write<Value: Sendable>(_ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        let now = time.continuousNow
        return try await writer.write(
            .commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now), body
        ).value
    }

    /// Runs `body` on one reader snapshot.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await readers.read(body).value
    }

    /// The store's commit counter now: what a sync request issued now records as `issuedAtCommit`.
    func commitSeq() async throws -> CommitSeq {
        try CommitSeq(try await read { txn throws(StoreFailure) in try txn.query(CommitProbe.current, NoBindings()).first ?? 0 })
    }
}

/// One fixed sealing key for the test store.
final class TestSealingKey: SealingKeyProvider {
    /// The key.
    private let key: SealingKey

    /// A key derived from a fixed label.
    init() {
        let bytes = Array(SHA256.hash(data: Data("fabric e2ee core integration".utf8)))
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

/// The identity binding login writes.
enum TestBinding: StoreStatement {
    /// Inserts the row at watermark 0 with a confirmed gate.
    case insert

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO identity_binding
          (id, store_id, user_nid, device_id, host_uuid, key_check, watermark, watermark_commit, boot_session, gate,
           device_since, created_build)
        VALUES (1, zeroblob(16), 1, 'FIXTUREDEV', zeroblob(16), zeroblob(32), 0, NULL, zeroblob(16), 2, NULL, 1)
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Reads the commit counter.
enum CommitProbe: StoreQuery {
    /// The current value.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The counter.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT commit_seq FROM store_meta WHERE id = 1" }

    /// `core`.
    var module: SchemaModuleID { .core }
}
