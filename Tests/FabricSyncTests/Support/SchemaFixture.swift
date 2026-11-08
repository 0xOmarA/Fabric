import CryptoKit
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore
import FabricTestTime
import Foundation

/// A temporary Fabric root with one account store of DC's modules (or a caller's module list), and the
/// writer, readers and migrator built around it.
struct SchemaFixture {
    /// The folder of the root.
    let rootURL: URL
    /// The account's store.
    let store: StoreLocation
    /// The account-store modules.
    let modules: SchemaModuleSet
    /// The sealing key source.
    let keys: FixedKeys

    /// A fixture under `rootURL` with `modules`, creating the store unless the caller opens an existing one.
    init(rootURL: URL, modules: SchemaModuleSet, creation: FixtureCreation = .createStore) throws {
        self.rootURL = rootURL
        store = StoreLocation(root: FabricPaths(root: rootURL), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        self.modules = modules
        keys = FixedKeys()
        if case .createStore = creation {
            _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        }
    }

    /// A fresh fixture with DC's account-store modules.
    static func fresh() throws -> SchemaFixture {
        try SchemaFixture(rootURL: TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet())
    }

    /// A fresh fixture whose store is cloned from the process's template of `modules` (DC's account-store modules unless
    /// given) instead of created: the store `create` makes, at the cost of a file clone (`StoreTemplates`), built off
    /// the cooperative pool.
    static func templated(modules: SchemaModuleSet? = nil) async throws -> SchemaFixture {
        let modules = try modules ?? AccountSchema.dataCoreModuleSet()
        let fixture = try SchemaFixture(rootURL: TestScratch.newFolder(named: "sync"), modules: modules, creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(fixture.store, modules: modules, creator: .app)
        return fixture
    }

    /// Acquires the store as `role` and builds its writer, whose background checkpointing is `checkpoints` (a crash
    /// world passes `.manual`, so nothing writes the files between its boundaries).
    func writer(
        role: ProcessRole = .app, build: BuildNumber = BuildIdentity.buildNumber, checkpoints: CheckpointPolicy = .standard
    ) async throws -> FencedWriter {
        let lease = try await FileLeaseAcquirer(modules: modules, build: build).acquire(store, as: role, wait: .immediate)
        return try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed(), checkpoints: checkpoints)
    }

    /// A reader pool on the store.
    func readers() throws -> ReaderPool {
        try ReaderPool(store: store, connections: ReaderCount(2), profile: .host, sealing: keys)
    }

    /// The migrator of this fixture's modules with `migrations`.
    func migrator(_ migrations: DataMigrationCatalog = .empty) -> Migrator {
        Migrator(modules: modules, dataMigrations: migrations, profile: .host)
    }

    /// Runs `body` in one fenced write as a test commit.
    static func write<Value: Sendable>(
        _ writer: FencedWriter, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws -> Value {
        try await writer.write(.commandImport(TraceID.random()), context: context, body).value
    }

    /// The instant every commit of `context` is stamped with: one never-advanced manual clock's continuous reading,
    /// never the system clock (docs/TESTING.md rule 2), as `CommitInstants` stamps the notify fixtures' commits. A test
    /// that orders commits by instant names later ones with `commitInstant.advanced(by:)`.
    static let commitInstant = ManualTimeSource().continuous.continuousInstant

    /// A commit context for tests.
    static var context: CommitContext {
        CommitContext(attention: .none, now: commitInstant, receivedAt: commitInstant)
    }
}

/// Whether a fixture creates its store.
enum FixtureCreation {
    /// Create the account store.
    case createStore
    /// Use the store already under the root.
    case useExisting
}

/// A sealing key source holding one fixed key, the same in every process of a test.
final class FixedKeys: SealingKeyProvider {
    /// The key.
    private let key: SealingKey

    /// The fixed key: SHA-256 of a constant.
    init() {
        let bytes = Array(SHA256.hash(data: Data("fabric sync schema tests".utf8)))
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

/// A sealing key source whose key is locked.
struct LockedKeys: SealingKeyProvider {
    /// Always locked.
    func currentSealingKey() -> SealingKeyRead {
        .unavailable(.locked)
    }
}

/// Byte-level views of database files.
enum FileBytes {
    /// SHA-256 of a file's bytes, hex encoded.
    static func digest(_ url: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: url)).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
    }

    /// The size of a file in bytes, zero when it does not exist.
    static func size(_ url: URL) throws -> Int64 {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return 0
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path(percentEncoded: false))
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }
}

/// The repository root, found from this file's location.
enum Repository {
    /// The root folder of the package.
    static var root: URL {
        URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    /// The fixture folder of DC's schema modules (DC 2.6).
    static var fixtures: URL {
        root.appending(path: "Tests/FabricStoreTests/Fixtures")
    }
}
