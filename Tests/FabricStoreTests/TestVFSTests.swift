import CryptoKit
import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import SQLite3
import Synchronization
import Testing

/// The test VFS (docs/TESTING.md "Stores", ES 1.13): it forwards every call to the unix VFS except `xSync`, which
/// it records in the sync ledger of the file's world without flushing; it numbers a world's writes, truncates,
/// syncs and deletes, injects faults by that ordinal and builds power-loss images.
@Suite(.scratchDirectory)
struct TestVFSTests {
    /// The shim changes nothing a file receives: the same workload of inserts, updates, deletes and a truncating
    /// checkpoint leaves a database file byte for byte equal (by SHA-256, header counters aside) to the one the
    /// plain unix VFS writes, while the shim's world saw writes of both the log and the main file.
    @Test func passThroughLeavesTheSameDatabaseBytesAsThePlainUnixVFS() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "vfs")
        let plainFolder = folder.appending(path: "plain")
        let shimFolder = folder.appending(path: "shim")
        try FileManager.default.createDirectory(at: plainFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: shimFolder, withIntermediateDirectories: true)
        let world = try TestStorage.world(at: shimFolder)

        // Act
        let plain = try Self.runWorkload(at: plainFolder.appending(path: "db.sqlite"), fileSystem: .unix)
        let shimmed = try Self.runWorkload(at: shimFolder.appending(path: "db.sqlite"), fileSystem: .processDefault)
        let ledger = world.ledger

        // Assert
        #expect(plain.fileSystem == "unix")
        #expect(shimmed.fileSystem == SQLiteTestVFS.name)
        #expect(shimmed.digest == plain.digest)
        #expect(shimmed.rows == 120)
        #expect(ledger.writes(to: .wal) > 0)
        #expect(ledger.writes(to: .main) > 0)
    }

    /// A commit to a power-safe file (the account store: `synchronous=FULL`, `fullfsync=1`) syncs exactly one
    /// file once: the write-ahead log, with `SQLITE_SYNC_FULL`; the main file receives no write.
    @Test func powerSafeCommitSyncsTheLogOnceWithAFullSync() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        let before = store.world.ledger

        // Act
        try await store.writer.insertProbe(label: "second")
        let commit = store.world.ledger.since(before)

        // Assert
        #expect(commit.syncs.map(\.role) == [.wal])
        #expect(commit.syncs(of: .wal, strength: .full) == 1)
        #expect(commit.writes(to: .wal) > 0)
        #expect(commit.writes(to: .main) == 0)
    }

    /// A commit to a crash-safe file (agent status: `synchronous=NORMAL`) syncs nothing; its frames only reach
    /// the log.
    @Test func crashSafeCommitSyncsNothing() async throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "shared")
        let world = try TestStorage.world(at: root)
        let paths = FabricPaths(root: root)
        let modules = try SchemaModuleSet([NoteModule.self])
        let database = try await SharedDatabase.open(paths.agentStore, kind: .agentStatus, modules: modules, profile: .host)
            .database
        try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "first") }
        let before = world.ledger

        // Act
        try await database.write { txn throws(StoreFailure) in try txn.execute(NoteInsert.body, "second") }
        let commit = world.ledger.since(before)

        // Assert
        #expect(commit.syncs.isEmpty)
        #expect(commit.writes(to: .wal) > 0)
        #expect(commit.writes(to: .main) == 0)
    }

    /// A deferred commit of the power-safe account store (`CommitFlush.deferred`, the reconciler's record, PN 1.8.4)
    /// syncs nothing; its writer reads `synchronous = FULL` again once it returned, and the durable commit after it syncs
    /// the log once in full, which makes the deferred one power-safe too. The first deferred commit after a checkpoint
    /// emptied the log syncs only the restarted log's header, once.
    @Test func deferredCommitOfThePowerSafeStoreSyncsNothingAndLeavesTheWriterPowerSafe() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        let beforeDeferred = store.world.ledger

        // Act
        try await store.writer.insertProbe(label: "deferred", flush: .deferred)
        let deferred = store.world.ledger.since(beforeDeferred)
        let level = try await store.writer.durabilityReport().synchronous
        let beforeDurable = store.world.ledger
        try await store.writer.insertProbe(label: "durable")
        let durable = store.world.ledger.since(beforeDurable)
        _ = try await WALCheckpointer(store: store.fixture.store, profile: .host).truncate()
        let beforeRestart = store.world.ledger
        try await store.writer.insertProbe(label: "restart", flush: .deferred)
        let restart = store.world.ledger.since(beforeRestart)
        let labels = try await store.fixture.labels()

        // Assert
        #expect(deferred.syncs.isEmpty)
        #expect(deferred.writes(to: .wal) > 0)
        #expect(level == .full)
        #expect(durable.syncs.map(\.role) == [.wal])
        #expect(durable.syncs(of: .wal, strength: .full) == 1)
        #expect(restart.syncs.map(\.role) == [.wal])
        #expect(labels == ["first", "deferred", "durable", "restart"])
    }

    /// A checkpoint copies the log into the main file and then syncs the main file exactly once, with
    /// `SQLITE_SYNC_FULL` (`checkpoint_fullfsync=1` on every kind).
    @Test func checkpointSyncsTheMainFileOnceWithAFullSync() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        try await store.writer.insertProbe(label: "second")
        let before = store.world.ledger

        // Act
        let outcome = try await WALCheckpointer(store: store.fixture.store, profile: .host).truncate()
        let checkpoint = store.world.ledger.since(before)

        // Assert
        #expect(outcome == .truncated)
        #expect(checkpoint.syncs(of: .main) == 1)
        #expect(checkpoint.syncs(of: .main, strength: .full) == 1)
        #expect(checkpoint.writes(to: .main) > 0)
    }

    /// 100 power-safe commits record exactly 100 full syncs, all of the log, and no write of the main file: the
    /// count is exact however loaded the machine is, because nothing is flushed.
    @Test func hundredPowerSafeCommitsSyncTheLogAHundredTimes() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        let before = store.world.ledger

        // Act
        for index in 0..<100 {
            try await store.writer.insertProbe(label: "commit \(index)")
        }
        let commits = store.world.ledger.since(before)

        // Assert
        #expect(commits.syncs.count == 100)
        #expect(commits.syncs(of: .wal, strength: .full) == 100)
        #expect(commits.writes(to: .main) == 0)
    }

    /// A disk that is full at a commit's first write fails that commit with `diskFull` and keeps every earlier
    /// row; the space is back for the next commit, which lands.
    @Test func fullDiskAtACommitsFirstWriteFailsItAsDiskFull() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        let ordinal = try #require(Self.nextOrdinal(of: store.world))
        store.world.arm([SQLiteFaultRule(at: ordinal, .full)])

        // Act
        let failure = await #expect(throws: StoreFailure.self) { try await store.writer.insertProbe(label: "refused") }
        try await store.writer.insertProbe(label: "accepted")
        let event = store.world.ledger.events.first { $0.ordinal == ordinal }

        // Assert
        #expect(failure == .diskFull)
        #expect(event?.outcome == .failed(code: SQLITE_FULL))
        #expect(try await store.fixture.labels() == ["first", "accepted"])
    }

    /// A disk that fills for good refuses every write until it is released: two commits fail with `diskFull`,
    /// and after `releaseFull()` the next one lands.
    @Test func diskFullUntilReleasedRefusesEveryCommitUntilReleased() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        let ordinal = try #require(Self.nextOrdinal(of: store.world))
        store.world.arm([SQLiteFaultRule(at: ordinal, .fullUntilReleased)])

        // Act
        let firstFailure = await #expect(throws: StoreFailure.self) { try await store.writer.insertProbe(label: "a") }
        let secondFailure = await #expect(throws: StoreFailure.self) { try await store.writer.insertProbe(label: "b") }
        store.world.releaseFull()
        try await store.writer.insertProbe(label: "after release")

        // Assert
        #expect(firstFailure == .diskFull)
        #expect(secondFailure == .diskFull)
        #expect(try await store.fixture.labels() == ["first", "after release"])
    }

    /// An I/O error on the log's sync fails the commit with `SQLITE_IOERR_FSYNC` and the commit is not visible;
    /// the ordinal of the sync is found by a dry run of an identical commit.
    @Test func ioErrorOnTheLogSyncFailsTheCommitWithItsCode() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        let dryStart = store.world.ledger
        try await store.writer.insertProbe(label: "dry")
        let dryRun = store.world.ledger.since(dryStart)
        let syncOffset = try #require(dryRun.events.firstIndex { $0.role == .wal && Self.isSync($0.operation) })
        let ordinal = try #require(SQLiteIOOrdinal((dryRun.lastOrdinal?.value ?? 0) + 1 + syncOffset))
        store.world.arm([SQLiteFaultRule(at: ordinal, .ioError)])

        // Act
        let failure = await #expect(throws: StoreFailure.self) { try await store.writer.insertProbe(label: "lost") }
        let event = store.world.ledger.events.first { $0.ordinal == ordinal }

        // Assert
        #expect(failure == .io(code: SQLITE_IOERR | (4 << 8)))
        #expect(event.map { Self.isSync($0.operation) } == true)
        #expect(try await store.fixture.labels() == ["first", "dry"])
    }

    /// An injected I/O error reports `EIO` as its system error whatever `errno` the thread held before, as the failed
    /// system call would set it: a stale `ENOSPC` left by an earlier full disk on the same thread would otherwise make
    /// FabricStore read the injected fault as `diskFull` (CR-W13-74).
    @Test func injectedIOErrorReportsEIOWhateverErrnoTheThreadHeld() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "errno")
        let world = try TestStorage.world(at: folder)
        let connection = try Self.walDatabase(at: folder.appending(path: "db.sqlite"), synchronous: "FULL")
        let ordinal = try #require(Self.nextOrdinal(of: world))
        world.arm([SQLiteFaultRule(at: ordinal, .ioError)])
        errno = ENOSPC

        // Act
        let failure = #expect(throws: SQLiteFailure.self) { try connection.execute("INSERT INTO t (v) VALUES ('refused')") }

        // Assert
        #expect(failure?.extendedCode == SQLITE_IOERR | (3 << 8))
        #expect(failure?.systemError == .errno(EIO))
    }

    /// A kill at an ordinal hands the kill handler the files exactly as they were before that call (its clone
    /// holds the earlier commit and not the killed one), and every later call of the world is dropped.
    @Test func killHandsTheHandlerTheFilesBeforeTheCallAndDropsEveryLaterCall() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "first")
        let ordinal = try #require(Self.nextOrdinal(of: store.world))
        let successor = try TestScratch.newFolder(named: "successor").appending(path: "root")
        let cloned = CloneRecord()
        store.world.arm([SQLiteFaultRule(at: ordinal, .kill)]) { instant in
            do throws(PowerLossFailure) {
                try instant.clone(into: successor)
                cloned.record(.cloned)
            } catch {
                cloned.record(.failed(error))
            }
        }

        // Act
        await #expect(throws: StoreFailure.self) { try await store.writer.insertProbe(label: "killed") }
        await #expect(throws: StoreFailure.self) { try await store.writer.insertProbe(label: "after the kill") }
        let afterKill = store.world.ledger.events.filter { $0.ordinal >= ordinal }
        let successorLabels = try await StoreFixture(rootURL: successor, creation: .useExisting).labelsAfterAcquiring()

        // Assert
        #expect(cloned.result == .cloned)
        #expect(store.world.liveness == .killedAt(ordinal))
        #expect(!afterKill.isEmpty)
        #expect(afterKill.allSatisfy { $0.outcome == .dropped })
        #expect(successorLabels == ["first"])
    }

    /// A power cut keeps every commit of a `synchronous=FULL` file (each one synced its log) and loses the commits
    /// of a `synchronous=NORMAL` file since its last checkpoint; both images pass `integrity_check`.
    @Test func powerCutKeepsSyncedCommitsAndLosesUnsyncedOnes() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "power")
        let world = try TestStorage.world(at: root, tracking: .unsyncedWrites)
        let full = try Self.walDatabase(at: root.appending(path: "full.sqlite"), synchronous: "FULL")
        let normal = try Self.walDatabase(at: root.appending(path: "normal.sqlite"), synchronous: "NORMAL")
        let image = try TestScratch.newFolder(named: "image").appending(path: "root")

        // Act
        for connection in [full, normal] {
            for index in 1...3 {
                try connection.execute("INSERT INTO t (v) VALUES ('row \(index)')")
            }
        }
        try world.cutPower(.allUnsyncedWritesLost, into: image)
        let fullImage = try Self.inspect(image.appending(path: "full.sqlite"))
        let normalImage = try Self.inspect(image.appending(path: "normal.sqlite"))
        let writeAfterCut = Result { () throws(SQLiteFailure) in try full.execute("INSERT INTO t (v) VALUES ('late')") }

        // Assert
        #expect(fullImage == ImageReading(rows: 3, integrity: "ok"))
        #expect(normalImage == ImageReading(rows: 0, integrity: "ok"))
        #expect(world.liveness == .killedBetweenCalls)
        #expect((try? writeAfterCut.get()) == nil)
    }

    /// The seeded power-loss models are reproducible and the torn sector tears: the same seed builds the same log
    /// twice; the torn image's log is the live log cut inside a 512-byte sector and inside one of the log's writes
    /// (only a prefix of that write landed), longer than when every unsynced write is lost and shorter than the
    /// live log.
    @Test func seededPowerCutsRepeatAndATornSectorCutsTheLogInsideASector() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "power")
        let world = try TestStorage.world(at: root, tracking: .unsyncedWrites)
        let connection = try Self.walDatabase(at: root.appending(path: "normal.sqlite"), synchronous: "NORMAL")
        for index in 1...6 {
            try connection.execute("INSERT INTO t (v) VALUES (hex(zeroblob(\(600 * index))))")
        }
        let images = try TestScratch.newFolder(named: "images")
        let names = ["subset-a", "subset-b", "torn", "lost"]

        // Act
        try world.kill { instant throws(PowerLossFailure) in
            try instant.image(.seededSubsetLost(seed: 7), into: images.appending(path: names[0]))
            try instant.image(.seededSubsetLost(seed: 7), into: images.appending(path: names[1]))
            try instant.image(.tornSector(seed: 7), into: images.appending(path: names[2]))
            try instant.image(.allUnsyncedWritesLost, into: images.appending(path: names[3]))
        }
        let live = try Data(contentsOf: root.appending(path: "normal.sqlite-wal"))
        let logs = try names.map { try Data(contentsOf: images.appending(path: "\($0)/normal.sqlite-wal")) }
        let tornInsideAWrite = Self.endsInsideAWrite(logs[2].count, of: "normal.sqlite-wal", in: world.ledger)

        // Assert
        #expect(logs[0] == logs[1])
        #expect(logs[2].count > logs[3].count)
        #expect(logs[2].count < live.count)
        #expect(logs[2].count % 512 != 0)
        #expect(tornInsideAWrite)
        #expect(logs[2] == live.prefix(logs[2].count))
    }

    /// An observer of a call sees the files exactly as a kill at that call would leave them, and the world goes on.
    /// Observing the write of a commit's last frame, the image holds the commits before it only, while the observed
    /// commit and a later one reach the files.
    @Test func observedCallImagesTheFilesBeforeItAndTheWorldGoesOn() async throws {
        // Arrange
        let store = try await Self.storeInWorld()
        try await store.writer.insertProbe(label: "zero")
        let beforeFirst = store.world.ledger
        try await store.writer.insertProbe(label: "first")
        let firstCalls = Set(store.world.ledger.since(beforeFirst).events.map(\.ordinal)).sorted()
        let lastWrite = try #require(store.world.ledger.since(beforeFirst).events.last { Self.isWrite($0.operation) })
        let offset = try #require(firstCalls.firstIndex(of: lastWrite.ordinal))
        let next = try #require(Self.nextOrdinal(of: store.world))
        let commitFrame = try #require(SQLiteIOOrdinal(next.value + offset))
        let image = try TestScratch.newFolder(named: "observed").appending(path: "root")
        let cloned = CloneRecord()
        store.world.observe([commitFrame]) { _, instant in
            do throws(PowerLossFailure) {
                try instant.clone(into: image)
                cloned.record(.cloned)
            } catch {
                cloned.record(.failed(error))
            }
        }

        // Act
        try await store.writer.insertProbe(label: "second")
        try await store.writer.insertProbe(label: "third")
        let imageLabels = try await StoreFixture(rootURL: image, creation: .useExisting).labelsAfterAcquiring()
        let liveLabels = try await store.fixture.labels()

        // Assert
        #expect(cloned.result == .cloned)
        #expect(store.world.liveness == .alive)
        #expect(imageLabels == ["zero", "first"])
        #expect(liveLabels == ["zero", "first", "second", "third"])
    }

    /// A snapshot between two calls images the world without killing it; the models that lose different unsynced
    /// changes have different outcomes, and once a checkpoint synced everything every model has the same one.
    @Test func snapshotImagesWithoutKillingAndOutcomesDifferOnlyWhileChangesAreUnsynced() throws {
        // Arrange
        let root = try TestScratch.newFolder(named: "power")
        let world = try TestStorage.world(at: root, tracking: .unsyncedWrites)
        let connection = try Self.walDatabase(at: root.appending(path: "normal.sqlite"), synchronous: "NORMAL")
        for index in 1...4 {
            try connection.execute("INSERT INTO t (v) VALUES (hex(zeroblob(\(700 * index))))")
        }
        let image = try TestScratch.newFolder(named: "snapshot").appending(path: "root")
        let models: [PowerLossModel] = [.allUnsyncedWritesLost, .tornSector(seed: 7)]

        // Act
        let unsynced = try world.snapshot { instant throws(PowerLossFailure) in
            try instant.image(.allUnsyncedWritesLost, into: image)
            return models.map { instant.outcome(of: $0) }
        }
        try connection.execute("INSERT INTO t (v) VALUES ('after the snapshot')")
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let synced = world.snapshot { instant in models.map { instant.outcome(of: $0) } }
        let imaged = try Self.inspect(image.appending(path: "normal.sqlite"))
        let live = try Self.count(on: connection)

        // Assert
        #expect(world.liveness == .alive)
        #expect(unsynced[0] != unsynced[1])
        #expect(synced[0] == synced[1])
        #expect(imaged == ImageReading(rows: 0, integrity: "ok"))
        #expect(live == 5)
    }

    /// In a test process every connection opens on the test VFS, and the debug check of `ConnectionOpener`
    /// refuses a store connection on the plain unix VFS as a store invariant.
    @Test func plainUnixStoreConnectionIsRefusedInATestProcess() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "check")
        let onDefault = try SQLiteConnection(path: folder.appending(path: "a.sqlite").path(percentEncoded: false), mode: .createIfMissing)
        let onUnix = try SQLiteConnection(
            path: folder.appending(path: "b.sqlite").path(percentEncoded: false), mode: .createIfMissing, fileSystem: .unix)

        // Act
        let accepted = Result { () throws(StoreFailure) in try TestProcessFileSystem.verify(onDefault, processRunsTests: true) }
        let refused = Result { () throws(StoreFailure) in try TestProcessFileSystem.verify(onUnix, processRunsTests: true) }
        let outsideTests = Result { () throws(StoreFailure) in try TestProcessFileSystem.verify(onUnix, processRunsTests: false) }

        // Assert
        #expect(SQLiteTestVFS.processRunsTests)
        #expect(try onDefault.fileSystemName() == SQLiteTestVFS.name)
        #expect((try? accepted.get()) != nil)
        #expect((try? outsideTests.get()) != nil)
        guard case .failure(.constraint(let name)) = refused else {
            Issue.record("the plain unix VFS was accepted: \(refused)")
            return
        }
        #expect(name.kind == .storeInvariant)
    }

    // MARK: - Support

    /// An account store created under a root registered as a world first, with its writer (manual checkpoints,
    /// so no background pass adds I/O between a test's ledger readings).
    private static func storeInWorld() async throws -> WorldStore {
        let root = try TestScratch.newFolder(named: "store")
        let world = try TestStorage.world(at: root)
        let fixture = try StoreFixture(rootURL: root)
        let writer = try await fixture.writer(checkpoints: .manual)
        return WorldStore(world: world, fixture: fixture, writer: writer)
    }

    /// The ordinal the world's next counted call gets.
    private static func nextOrdinal(of world: SQLiteTestWorld) -> SQLiteIOOrdinal? {
        SQLiteIOOrdinal((world.ledger.lastOrdinal?.value ?? 0) + 1)
    }

    /// Whether a file cut at `size` bytes ends strictly inside one performed write of `file`: a prefix of that
    /// write landed, not all of it.
    private static func endsInsideAWrite(_ size: Int, of file: String, in ledger: SQLiteSyncLedger) -> Bool {
        ledger.events.contains { event in
            guard event.file == file, case .write(let offset, let bytes) = event.operation else {
                return false
            }
            return offset < Int64(size) && Int64(size) < offset + Int64(bytes)
        }
    }

    /// Whether an operation is a sync.
    private static func isSync(_ operation: SQLiteIOOperation) -> Bool {
        if case .sync = operation { true } else { false }
    }

    /// Whether an operation is a write.
    private static func isWrite(_ operation: SQLiteIOOperation) -> Bool {
        if case .write = operation { true } else { false }
    }

    /// Runs the pass-through workload on a new database at `url`: WAL, `synchronous=FULL`, 120 inserted rows in
    /// four transactions, an update, a delete, a truncating checkpoint and a close; returns the VFS it ran on, the
    /// digest of the database file and the rows left.
    private static func runWorkload(at url: URL, fileSystem: SQLiteFileSystem) throws -> WorkloadResult {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .createIfMissing, fileSystem: fileSystem)
        let name = try connection.fileSystemName()
        try connection.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = FULL; PRAGMA fullfsync = 1")
        try connection.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL)")
        for batch in 0..<4 {
            try connection.execute(
                """
                BEGIN;
                WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 40)
                INSERT INTO t (v) SELECT hex(zeroblob(100 * i + \(batch))) FROM n;
                COMMIT;
                """)
        }
        try connection.execute("UPDATE t SET v = 'updated' WHERE id % 7 = 0")
        try connection.execute("DELETE FROM t WHERE id > 120")
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        let rows = try count(on: connection)
        connection.close()
        let digest = try Self.contentDigest(url)
        return WorkloadResult(fileSystem: name, digest: digest, rows: rows)
    }

    /// The SHA-256 of a database file with the two header counters zeroed: the file change counter (bytes 24-27)
    /// and the version-valid-for number (bytes 92-95). SQLite derives them from what its page cache held, so two
    /// runs of the same workload on the plain unix VFS already differ there under load; every other byte is data.
    private static func contentDigest(_ url: URL) throws -> String {
        var bytes = [UInt8](try Data(contentsOf: url))
        for offset in [24, 25, 26, 27, 92, 93, 94, 95] where offset < bytes.count {
            bytes[offset] = 0
        }
        return SHA256.hash(data: bytes).map { String($0, radix: 16) }.joined(separator: ":")
    }

    /// A WAL database at `url` with one table, checkpointed so the file and its log are synced, at `synchronous`.
    private static func walDatabase(at url: URL, synchronous: String) throws -> SQLiteConnection {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .createIfMissing)
        try connection.execute("PRAGMA journal_mode = WAL; PRAGMA synchronous = \(synchronous); PRAGMA wal_autocheckpoint = 0")
        try connection.execute("CREATE TABLE t (id INTEGER PRIMARY KEY, v TEXT NOT NULL)")
        try connection.execute("PRAGMA wal_checkpoint(TRUNCATE)")
        return connection
    }

    /// The rows and the integrity verdict of the database file at `url`.
    private static func inspect(_ url: URL) throws -> ImageReading {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let integrity = try connection.prepareUncached("PRAGMA integrity_check")
        _ = try integrity.step()
        let verdict = integrity.column(at: 0)
        return ImageReading(rows: try count(on: connection), integrity: verdict == .text("ok") ? "ok" : "\(verdict)")
    }

    /// `SELECT count(*) FROM t`.
    private static func count(on connection: SQLiteConnection) throws -> Int64 {
        let statement = try connection.prepareUncached("SELECT count(*) FROM t")
        _ = try statement.step()
        guard case .integer(let rows) = statement.column(at: 0) else {
            return -1
        }
        return rows
    }
}

/// An account store in its own world.
private struct WorldStore {
    /// The world over the store's root.
    let world: SQLiteTestWorld
    /// The store.
    let fixture: StoreFixture
    /// Its writer.
    let writer: FencedWriter
}

/// What the pass-through workload left.
private struct WorkloadResult {
    /// The VFS it ran on.
    let fileSystem: String
    /// SHA-256 of the database file.
    let digest: String
    /// Rows left in the table.
    let rows: Int64
}

/// A power-loss image's database as a successor opens it.
private struct ImageReading: Equatable {
    /// Rows in its table.
    let rows: Int64
    /// `PRAGMA integrity_check`'s verdict.
    let integrity: String
}

/// What a kill handler's clone did.
private enum CloneResult: Equatable {
    /// The handler did not run.
    case notRun
    /// The clone was made.
    case cloned
    /// The clone failed.
    case failed(PowerLossFailure)
}

/// Where a kill handler, which runs on the killing thread, leaves what its clone did.
private final class CloneRecord: Sendable {
    /// The outcome so far.
    private let state = Mutex(CloneResult.notRun)

    /// Records `result`.
    func record(_ result: CloneResult) {
        state.withLock { $0 = result }
    }

    /// The recorded outcome.
    var result: CloneResult {
        state.withLock { $0 }
    }
}

extension StoreFixture {
    /// Acquires the store (as a successor would) and reads every probe label.
    fileprivate func labelsAfterAcquiring() async throws -> [String] {
        let writer = try await writer()
        let labels = try await labels()
        withExtendedLifetime(writer) {}
        return labels
    }
}
