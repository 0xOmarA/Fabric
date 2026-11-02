import CryptoKit
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Foundation
import Testing

/// The one real disk-full test of a store (run-17 CR-STORAGE; docs/TESTING.md "Crash injection"): every other test of
/// a store on a full disk fills it with the test VFS's `fullUntilReleased` fault, so this checks once that the fault
/// stands for the real thing. APFS refusing a write with `ENOSPC`, SQLite turning it into `SQLITE_FULL` and FabricStore
/// classifying it must end exactly as the modelled fault does. The other real full volume is the media cache's
/// (`MediaIntegrationTests/mediaCacheOnFullDiskShowsPlaceholderAndLeavesStoreIntact`, 64 MB, C79): the cache writes
/// plain files outside SQLite, which the test VFS cannot fault (ES 1.13.5, DC 20.3).
@Suite(.scratchDirectory)
struct DiskFullParityTests {
    /// The same workload runs on a store on a 16 MB APFS volume that is then filled to its last block, and on a store
    /// in a test-VFS world whose disk fills by the fault at its next call: ten rows committed, then one transaction of
    /// about a megabyte. Both fail with `diskFull`, both keep the ten rows and their database file byte for byte, and
    /// once space is back (the volume's ballast deleted, the fault released) both commit the same transaction once.
    @Test func realFullVolumeFailsAStoreWriteAsTheTestVFSFullFaultDoes() async throws {
        // Arrange
        let image = try DiskImage.create(in: try TestScratch.newFolder(named: "volume"), size: 16 * 1024 * 1024)
        defer { image.detach() }
        let real = try await ParityProbeStore.make(at: image.mountPoint.appending(path: "real", directoryHint: .isDirectory), world: .none)
        let modelled = try await ParityProbeStore.make(at: try TestScratch.newFolder(named: "modelled"), world: .registered)
        let remainder = try VolumeRemainder.reserve(on: image.mountPoint)

        // Act
        try image.exhaustSpace()
        try remainder.fill()
        let realFailure = await real.attemptBulk()
        let modelledFailure = await modelled.attemptBulkOnFullDisk()
        let whileFull = [try await real.reading(), try await modelled.reading()]
        try remainder.delete()
        try image.releaseSpace()
        modelled.releaseFull()
        let realResumed = await real.attemptBulk()
        let modelledResumed = await modelled.attemptBulk()
        let afterRelease = [try await real.reading(), try await modelled.reading()]

        // Assert
        #expect(realFailure == .failed(.diskFull))
        #expect(modelledFailure == realFailure)
        #expect(whileFull == [real.committed, modelled.committed])
        #expect(realResumed == .committed && modelledResumed == .committed)
        #expect(afterRelease.map(\.labels) == Array(repeating: ParityProbeStore.committedLabels + ParityProbeStore.bulk, count: 2))
    }
}

/// Whether a parity store's root is a test-VFS world.
private enum ParityWorld {
    /// The store's files are counted by nobody: the test VFS forwards every call to the unix VFS.
    case none
    /// The root is a world registered before the store is created.
    case registered
}

/// What a bulk transaction did.
private enum BulkOutcome: Equatable {
    /// It committed.
    case committed
    /// It failed with this storage failure.
    case failed(StoreFailure)
}

/// An account store with the parity probe module, ten committed rows and a writer that checkpoints only when asked, so
/// its database file changes only through a checkpoint the test never runs.
private struct ParityProbeStore {
    /// The labels committed before the disk fills.
    static let committedLabels = (0..<10).map { "committed \($0)" }
    /// The bulk transaction's labels: 400 rows of 2,500 characters, about a megabyte of log.
    static let bulk = (0..<400).map { "bulk \($0) " + String(repeating: "x", count: 2_500) }

    /// The store.
    let store: StoreLocation
    /// Its writer.
    let writer: FencedWriter
    /// Its readers, opened before the disk fills.
    let readers: ReaderPool
    /// The world over its root, when there is one.
    let world: SQLiteTestWorld?
    /// The store once the ten rows were committed.
    let committed: ParityProbeReading

    /// A store under `root` with the ten rows committed.
    static func make(at root: URL, world: ParityWorld) async throws -> ParityProbeStore {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let registered: SQLiteTestWorld? =
            switch world {
            case .none: nil
            case .registered: try TestStorage.world(at: root)
            }
        let store = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let modules = try SchemaModuleSet.accountStore([ParityProbeModule.self])
        _ = try AccountStoreFile.create(store, modules: modules, creator: .app)
        let lease = try await FileLeaseAcquirer(modules: modules).acquire(store, as: .app, wait: .immediate)
        let keys = PosterKeys()
        let writer = try FencedWriter(store: store, lease: lease, registry: .empty, sealing: keys, feed: ChangeFeed(), checkpoints: .manual)
        let readers = try ReaderPool(store: store, connections: ReaderCount(1), profile: .host, sealing: keys)
        for label in committedLabels {
            try await insert([label], writer: writer)
        }
        let committed = try await reading(of: store, readers: readers)
        return ParityProbeStore(store: store, writer: writer, readers: readers, world: registered, committed: committed)
    }

    /// Runs the bulk transaction.
    func attemptBulk() async -> BulkOutcome {
        do throws(StoreFailure) {
            try await Self.insert(Self.bulk, writer: writer)
            return .committed
        } catch {
            return .failed(error)
        }
    }

    /// Fills the world's disk at its next call, then runs the bulk transaction.
    func attemptBulkOnFullDisk() async -> BulkOutcome {
        if let world, let next = SQLiteIOOrdinal((world.ledger.lastOrdinal?.value ?? 0) + 1) {
            world.arm([SQLiteFaultRule(at: next, .fullUntilReleased)])
        }
        return await attemptBulk()
    }

    /// Frees the world's disk.
    func releaseFull() {
        world?.releaseFull()
    }

    /// The labels and the database file's digest now.
    func reading() async throws -> ParityProbeReading {
        try await Self.reading(of: store, readers: readers)
    }

    /// The labels and the database file's digest of `store`.
    private static func reading(of store: StoreLocation, readers: ReaderPool) async throws -> ParityProbeReading {
        let labels = try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ParityProbeLabels.all, NoBindings()) }.value
        let file = SHA256.hash(data: try Data(contentsOf: store.paths.store)).map { String($0, radix: 16) }.joined()
        return ParityProbeReading(labels: labels, file: file)
    }

    /// Inserts `labels` in one transaction, dated by a manual clock nothing advances (no decision of the store reads it).
    private static func insert(_ labels: [String], writer: FencedWriter) async throws(StoreFailure) {
        let now = ManualTimeSource().timeSource.continuousNow
        _ = try await writer.write(.commandImport(TraceID.random()), context: CommitContext(attention: .none, now: now, receivedAt: now)) {
            txn throws(StoreFailure) in
            for label in labels {
                try txn.execute(ParityProbeInsert.row, label, effect: .bookkeeping)
            }
        }
    }
}

/// A parity store as the test compares it.
private struct ParityProbeReading: Equatable {
    /// Every label, in order.
    let labels: [String]
    /// SHA-256 of the database file.
    let file: String
}

/// The volume's last free blocks: a file created while the volume still has room (creating one on a full volume can
/// fail), then written in 4 KB pieces once `DiskImage.exhaustSpace` stopped at its first 256 KB write that did not fit.
private struct VolumeRemainder {
    /// The file.
    let file: URL
    /// Its handle, open from before the volume filled.
    let handle: FileHandle

    /// Creates the file on `volume` and opens it.
    static func reserve(on volume: URL) throws -> VolumeRemainder {
        let file = volume.appending(path: ".ballast-remainder", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: nil) else {
            throw HarnessFailure.diskImage(command: "create remainder", reason: file.path(percentEncoded: false))
        }
        return VolumeRemainder(file: file, handle: try FileHandle(forWritingTo: file))
    }

    /// Writes 4 KB pieces until the volume refuses one.
    func fill() throws {
        let piece = Data(count: 4_096)
        while (try? handle.write(contentsOf: piece)) != nil {}
        try handle.synchronize()
    }

    /// Closes and deletes the file.
    func delete() throws {
        try handle.close()
        try FileManager.default.removeItem(at: file)
    }
}

/// The schema module of the parity stores: one table of labelled rows.
private enum ParityProbeModule: SchemaModule {
    /// `parityProbe`.
    static let id = SchemaModuleID("parityProbe")
    /// Version 1.
    static let currentVersion = SchemaVersion.first
    /// Every build reads it.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes it.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The table.
    static let creation: [StaticString] = ["CREATE TABLE parity_row (id INTEGER PRIMARY KEY, label TEXT NOT NULL) STRICT"]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// Inserts one labelled row.
private enum ParityProbeInsert: StoreStatement {
    /// The row.
    case row

    /// The label.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "INSERT INTO parity_row (label) VALUES (?1)" }
    /// The parity probe module.
    var module: SchemaModuleID { ParityProbeModule.id }
}

/// Every label, in insertion order.
private enum ParityProbeLabels: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The label.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT label FROM parity_row ORDER BY id" }
    /// The parity probe module.
    var module: SchemaModuleID { ParityProbeModule.id }
}
