import CryptoKit
import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestTime
import Foundation
import Synchronization

/// A temporary Fabric root with one account store created in it, and the pieces tests build around it.
struct StoreFixture {
    /// The data root.
    let root: FabricPaths
    /// The account.
    let account: AccountKey
    /// The account's store.
    let store: StoreLocation
    /// The account-store modules (core and probe).
    let modules: SchemaModuleSet
    /// The sealing key source.
    let keys: SwitchableKeys

    /// A fixture under `rootURL`, creating the account store unless the caller opens an existing root.
    init(rootURL: URL, creation: FixtureCreation = .createStore, modules: [any SchemaModule.Type] = [ProbeModule.self])
        throws
    {
        root = FabricPaths(root: rootURL)
        account = try AccountKey("0123456789abcdef0123456789abcdef")
        store = StoreLocation(root: root, account: account)
        self.modules = try SchemaModuleSet.accountStore(modules)
        keys = SwitchableKeys()
        if case .createStore = creation {
            _ = try AccountStoreFile.create(store, modules: self.modules, creator: .app)
        }
    }

    /// A fixture in a fresh temporary folder.
    static func fresh(modules: [any SchemaModule.Type] = [ProbeModule.self]) throws -> StoreFixture {
        try StoreFixture(rootURL: TestScratch.newFolder(named: "store"), modules: modules)
    }

    /// The acquirer of this build.
    func acquirer(build: BuildNumber = BuildIdentity.buildNumber) -> FileLeaseAcquirer {
        FileLeaseAcquirer(modules: modules, build: build)
    }

    /// Acquires the store and builds its writer, whose background checkpointer follows `checkpoints`.
    func writer(
        role: ProcessRole = .app, registry: ProjectionRegistry = .empty, feed: ChangeFeed = ChangeFeed(),
        checkpoints: CheckpointPolicy = .standard, profile: ConnectionProfile? = nil
    ) async throws -> FencedWriter {
        let lease = try await acquirer().acquire(store, as: role, wait: .immediate)
        return try FencedWriter(
            store: store, lease: lease, profile: profile ?? ConnectionProfile(role), registry: registry, sealing: keys, feed: feed,
            checkpoints: checkpoints)
    }

    /// A reader pool on the store.
    func readers(connections: Int = 1) throws -> ReaderPool {
        try ReaderPool(store: store, connections: ReaderCount(connections), profile: .host, sealing: keys)
    }

    /// Every probe label, read in a snapshot.
    func labels() async throws -> [String] {
        try await readers().read { snapshot throws(StoreFailure) in try snapshot.query(TestProbeSQL.labels, NoBindings()) }
            .value
    }

    /// The instant every commit of `context` is stamped with: one never-advanced manual clock's continuous reading,
    /// never the system clock (docs/TESTING.md rule 2), as `CommitInstants` stamps the notify fixtures' commits. A test
    /// that orders commits by instant names later ones with `commitInstant.advanced(by:)`.
    static let commitInstant = ManualTimeSource().continuous.continuousInstant

    /// A commit context for tests (no app attention).
    static var context: CommitContext {
        CommitContext(attention: .none, now: commitInstant, receivedAt: commitInstant)
    }

    /// A trace for tests.
    static var trace: TraceID { TraceID.random() }
}

extension FencedWriter {
    /// Inserts one probe item in its own transaction committed with `flush`, marking the room's timeline.
    @discardableResult
    func insertProbe(room: String = "!probe:example.org", label: String, amount: Int64 = 1, flush: CommitFlush = .durable) async throws
        -> CommitRecord
    {
        let scope = DirtyScope.room(try RoomId(room))
        return try write(.commandImport(StoreFixture.trace), context: StoreFixture.context, flush: flush) { txn throws(StoreFailure) in
            try txn.execute(TestProbeSQL.insert, Parameters(room, label, amount), effect: .changes([.timeline: [scope]]))
        }.record
    }
}

/// Whether a fixture creates its store.
enum FixtureCreation {
    /// Create the account store.
    case createStore
    /// Use the store already under the root (a child process).
    case useExisting
}

/// A sealing key source whose answer tests switch between a fixed key and unavailability.
final class SwitchableKeys: SealingKeyProvider {
    /// The current answer.
    private let state: Mutex<KeyState>

    /// A source holding a fixed 32-byte key.
    init() {
        state = Mutex(.available(SwitchableKeys.fixedKey()))
    }

    /// The current answer.
    func currentSealingKey() -> SealingKeyRead {
        state.withLock { state in
            switch state {
            case .available(let key): .available(key)
            case .unavailable(let reason): .unavailable(reason)
            }
        }
    }

    /// Makes the key unavailable for `reason`.
    func makeUnavailable(_ reason: Unavailability) {
        state.withLock { $0 = .unavailable(reason) }
    }

    /// The fixed key: SHA-256 of a constant, so every process of a test derives the same key.
    private static func fixedKey() -> SealingKey {
        let bytes = Array(SHA256.hash(data: Data("fabric store tests".utf8)))
        guard let key = try? SealingKey(SecretBytes(bytes)) else {
            preconditionFailure("a SHA-256 digest is 32 bytes")
        }
        return key
    }
}

/// The answers a `SwitchableKeys` can give.
private enum KeyState: Sendable {
    /// The key is available.
    case available(SealingKey)
    /// The key is unavailable.
    case unavailable(Unavailability)
}

/// Byte-level views of files, for "byte-identical" assertions and damage injection.
enum FileBytes {
    /// The SHA-256 of a file's bytes, or of nothing when the file does not exist.
    static func digest(_ url: URL) throws -> String {
        guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
            return "absent"
        }
        return SHA256.hash(data: try Data(contentsOf: url)).map { String($0, radix: 16) }.joined(separator: ":")
    }

    /// The digests of a database file and of its write-ahead log, an absent and an empty log counting alike
    /// (both hold no frames). The `-shm` index is left out: SQLite rebuilds it from the log and creates it on
    /// every open in WAL mode, so it holds no data of its own.
    static func databaseDigests(_ url: URL) throws -> [String] {
        let log = URL(filePath: url.path(percentEncoded: false) + "-wal")
        let size = (try? FileManager.default.attributesOfItem(atPath: log.path(percentEncoded: false))[.size] as? Int) ?? 0
        return [try digest(url), size == 0 ? "no frames" : try digest(log)]
    }

    /// Flips every byte of a range of the file (damage of a closed file, DC 20.3).
    static func flip(_ url: URL, range: Range<Int>) throws {
        var data = try Data(contentsOf: url)
        for index in range where index < data.count {
            data[index] ^= 0xFF
        }
        try data.write(to: url)
    }

    /// The names in a folder.
    static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).sorted()
    }
}
