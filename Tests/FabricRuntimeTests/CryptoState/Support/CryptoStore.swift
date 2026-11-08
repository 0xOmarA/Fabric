import CryptoKit
import FabricAccount
import FabricCore
import FabricE2EE
import FabricSQLite
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation
import Synchronization

/// A temporary account store holding every module `AccountRuntime` registers so far (DC's, FabricAccount's
/// `account` and FabricE2EE's `e2ee`), with the writer, readers and raw access the crypto-state tests use.
///
/// A fresh store is cloned from the process's template (`StoreTemplates`, docs/TESTING.md 2) rather than created, and
/// the fixture opens one reader pool, on first use, for all its reads: creating the store and opening reader
/// connections were most of a test's time, and neither is what these tests are about.
///
/// These tests live in `FabricRuntimeTests` because FabricE2EE's repositories write a table of FabricAccount's
/// module (`identity_binding`), and FabricRuntime is the lowest target that links both.
struct CryptoStore: Sendable {
    /// The folder of the root.
    let rootURL: URL
    /// The account's store.
    let store: StoreLocation
    /// The account-store modules.
    let modules: SchemaModuleSet
    /// The sealing key source.
    let keys: FixtureSealingKey
    /// The fixture's one reader pool, opened by the first read.
    private let pool: ReaderSlot

    /// The fixture of a store under `rootURL`, made by the real creation path when `creation` says so and otherwise
    /// left to the caller, who clones a template or copies a fixture file there.
    init(rootURL: URL, creation: StoreCreation) throws {
        self.rootURL = rootURL
        store = StoreLocation(root: FabricPaths(root: rootURL), account: try AccountKey("fedcba9876543210fedcba9876543210"))
        modules = try Self.moduleSet()
        keys = FixtureSealingKey()
        pool = ReaderSlot()
        if case .create = creation {
            _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        }
    }

    /// A fresh store, cloned from the process's template of `moduleSet()`.
    static func fresh() async throws -> CryptoStore {
        let fixture = try CryptoStore(rootURL: TestScratch.newFolder(named: "crypto"), creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(fixture.store, modules: fixture.modules, creator: .app)
        return fixture
    }

    /// A fresh store made by the real creation path (`AccountStoreFile.create`), for the fixture generator: the files
    /// it publishes are what a created store holds, whatever the templates do.
    static func created() throws -> CryptoStore {
        try CryptoStore(rootURL: TestScratch.newFolder(named: "crypto"), creation: .create)
    }

    /// A fresh store with its identity binding written at watermark 0, as login leaves it; its writer publishes to
    /// `feed`.
    static func bound(feed: ChangeFeed = ChangeFeed()) async throws -> BoundStore {
        let fixture = try await fresh()
        let writer = try await fixture.writer(feed: feed)
        try await write(writer) { txn throws(StoreFailure) in try RawBinding.insert(in: &txn) }
        return BoundStore(fixture: fixture, writer: writer)
    }

    /// DC's modules, then `account` and `e2ee`, behind FabricStore's `core`.
    static func moduleSet() throws -> SchemaModuleSet {
        try SchemaModuleSet.accountStore(moduleTypes)
    }

    /// The modules `moduleSet()` registers, `core` first, so a test can compare each one's catalog row with the
    /// version this build writes.
    static var moduleTypes: [any SchemaModule.Type] {
        [CoreModule.self] + AccountSchema.dataCoreModules + [AccountModule.self, E2EEModule.self]
    }

    /// Acquires the store as the app and builds its writer, publishing to `feed`.
    func writer(feed: ChangeFeed = ChangeFeed()) async throws -> FencedWriter {
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        return try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: feed)
    }

    /// The fixture's reader pool on the store, opened by the first call once the store file exists; every later call
    /// returns the same pool.
    func readers() throws -> ReaderPool {
        let store = store
        let keys = keys
        return try pool.pool { () throws(StoreFailure) in
            try ReaderPool(store: store, connections: .forRole(.host), profile: .host, sealing: keys)
        }
    }

    /// Runs `body` in one fenced write as a test commit and returns the committed value with its record.
    @discardableResult
    static func write<Value: Sendable>(
        _ writer: FencedWriter, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws -> Committed<Value> {
        try await writer.write(.commandImport(TraceID.random()), context: context, body)
    }

    /// Runs `body` on one reader snapshot.
    static func read<Value: Sendable>(
        _ readers: ReaderPool, _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws -> Value {
        try await readers.read(body).value
    }

    /// A commit context for tests, at the fixed instant of `TestInstant`.
    static var context: CommitContext {
        CommitContext(attention: .none, now: TestInstant.now, receivedAt: TestInstant.now)
    }
}

/// The one instant the store fixtures' commit contexts carry: a manual clock's start, so no fixture reads the real
/// clock (docs/TESTING.md rule 2) and every run commits at the same instant.
enum TestInstant {
    /// The instant.
    static let now = FabricTestTime.ManualClock().continuousInstant
}

/// A reader pool opened on first use and shared by every later read of one fixture.
final class ReaderSlot: Sendable {
    /// The pool, once opened.
    private let opened = Mutex<ReaderPool?>(nil)

    /// The pool, opened with `open` by the first call.
    func pool(_ open: () throws(StoreFailure) -> ReaderPool) throws(StoreFailure) -> ReaderPool {
        try opened.withLock { (slot: inout ReaderPool?) throws(StoreFailure) -> ReaderPool in
            if let pool = slot {
                return pool
            }
            let pool = try open()
            slot = pool
            return pool
        }
    }
}

/// A fresh store with its binding and an open writer.
struct BoundStore {
    /// The store.
    let fixture: CryptoStore
    /// Its writer.
    let writer: FencedWriter
}

/// Whether a `CryptoStore` makes its store file or leaves it to the caller.
enum StoreCreation {
    /// Create the account store by the real creation path (`AccountStoreFile.create`).
    case create
    /// Use the file the caller puts in place: a template clone or a copy of a fixture.
    case useExisting
}

/// A sealing key source holding one fixed key, derived from a label so a fixture generator and its readers
/// agree on it.
final class FixtureSealingKey: SealingKeyProvider {
    /// The label every crypto-state test and fixture uses.
    static let label = "fabric e2ee crypto-state fixtures"

    /// The key.
    private let key: SealingKey

    /// The key derived from `label`: SHA-256 of its UTF-8 bytes.
    init(label: String = FixtureSealingKey.label) {
        let bytes = Array(SHA256.hash(data: Data(label.utf8)))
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

/// The identity binding row login writes, inserted directly because its writer (FabricAccount's login flow)
/// comes in a later package.
enum RawBinding: StoreStatement {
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

    /// Inserts the row.
    static func insert(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RawBinding.insert, NoBindings(), effect: .bookkeeping)
    }
}

/// Plain SQLite access to a store file, for the manipulations a test makes outside any Fabric API.
enum RawFile {
    /// Runs SQL on its own connection.
    static func execute(_ sql: String, on url: URL) throws {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        try connection.execute(sql)
    }

    /// The integer a one-row query returns.
    static func integer(_ sql: String, on url: URL) throws -> Int64 {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached(sql)
        guard try statement.step() == .row, case .integer(let value) = statement.column(at: 0) else {
            throw RawFileError.noInteger(sql)
        }
        return value
    }

    /// SHA-256 of a file's bytes, hex encoded.
    static func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }
}

/// Why a raw read failed.
enum RawFileError: Error {
    /// The query returned no integer.
    case noInteger(String)
}

extension SecretBytes {
    /// The bytes, for assertions.
    var revealedForTest: [UInt8] { withSecretBytes { $0 } }
}

/// Lifts a crypto operation's typed error into the store failure a write body may throw.
func lifted<Value, Failure: Error>(_ body: () throws(Failure) -> Value) throws(StoreFailure) -> Value {
    do {
        return try body()
    } catch {
        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "crypto operation failed: \(error)"))
    }
}
