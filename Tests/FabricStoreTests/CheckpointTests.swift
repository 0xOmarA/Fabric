import FabricCore
import FabricSQLite
@testable import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The checkpoint policy (backbone 5.2; DC 2.1, 16; attack R1-IC-13; C27): commits never checkpoint, a
/// background checkpointer runs `PASSIVE` passes on its own connection, and compaction truncates.
@Suite(.scratchDirectory)
struct CheckpointTests {
    /// R1-IC-13: while a second connection holds a read snapshot, which SQLite's WAL index locks treat as they treat a
    /// reader in another process, the compaction job's `TRUNCATE` checkpoint returns `deferred` without waiting (its
    /// connection's `busy_timeout` is 0) and leaves the log in place; once the reader ends its snapshot the next
    /// checkpoint truncates the log, and the reader saw exactly the rows committed before its snapshot.
    @Test func truncateCheckpointDefersWhileASecondConnectionReads() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        for index in 0..<20 {
            try await writer.insertProbe(label: "before \(index)")
        }
        let opener = ConnectionOpener(kind: .accountStore, profile: .host)
        let reader = try opener.open(fixture.store.paths.store, as: .reader, mode: .existingOnly)
        defer { reader.close() }
        try reader.execute("BEGIN")
        let seen = try Self.single(reader, "SELECT count(*) FROM probe_item")
        for index in 0..<20 {
            try await writer.insertProbe(label: "during \(index)")
        }
        let probe = try opener.open(fixture.store.paths.store, as: .checkpoint, mode: .existingOnly)
        let busyTimeout = try Self.single(probe, "PRAGMA busy_timeout")
        probe.close()
        let checkpointer = WALCheckpointer(store: fixture.store, profile: .host)

        // Act
        let whileReading = try await checkpointer.truncate()
        let logWhileReading = try Self.walSize(fixture)
        try reader.execute("COMMIT")
        let afterwards = try await checkpointer.truncate()

        // Assert
        #expect(seen == .integer(20))
        #expect(busyTimeout == .integer(0))
        #expect(whileReading == .deferred)
        #expect(logWhileReading > 0)
        #expect(afterwards == .truncated)
        #expect(try Self.walSize(fixture) == 0)
        #expect(try await fixture.labels().count == 40)
    }

    /// With no reader holding a snapshot, the compaction job's `TRUNCATE` checkpoint empties the log and keeps every
    /// committed row (backbone 5.2).
    @Test func truncateWithoutReadersEmptiesTheLog() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        try await writer.insertProbe(label: "logged")
        let sizeBefore = try Self.walSize(fixture)

        // Act
        let outcome = try await WALCheckpointer(store: fixture.store, profile: .host).truncate()

        // Assert
        #expect(sizeBefore > 0)
        #expect(outcome == .truncated)
        #expect(try Self.walSize(fixture) == 0)
        #expect(try await fixture.labels() == ["logged"])
    }

    /// DC 2.1: a commit never checkpoints. With the background checkpointer off, 120 commits of about 200 KiB
    /// each, far past the 4,000 frames at which SQLite's own automatic checkpoint used to run inside a commit,
    /// leave the database file exactly as large as before them while the log holds every frame; the writer
    /// reports `wal_autocheckpoint` off.
    @Test func aCommitNeverCheckpointsTheLog() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer(checkpoints: .manual)
        try await writer.insertProbe(label: "first")
        let databaseBefore = try Self.size(of: fixture.store.paths.store)
        let label = String(repeating: "x", count: 200 * 1024)

        // Act
        for index in 0..<120 {
            try await writer.insertProbe(label: "\(index) \(label)")
        }
        let history = await writer.checkpointer.settled()
        let report = try await writer.durabilityReport()

        // Assert
        #expect(try Self.size(of: fixture.store.paths.store) == databaseBefore)
        #expect(history.passes == 0)
        #expect(history.largestLogFrames > 6_000)
        #expect(try Self.walSize(fixture) > 120 * 200 * 1024)
        #expect(report.autoCheckpoint == .off)
    }

    /// DC 2.1: under 300 commits of about 64 KiB each with background passes every 256 frames, no commit leaves
    /// more than the threshold plus two commits' frames in the log and the log file never outgrows that many
    /// frames, because each pass copies the log on the checkpointer's own connection and the next commit
    /// restarts it; every pass copied the whole log.
    @Test func backgroundPassesKeepTheLogBoundedUnderSustainedWrites() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let threshold = try CheckpointThreshold(frames: 256)
        let writer = try await fixture.writer(checkpoints: .passive(after: threshold))
        let label = String(repeating: "y", count: 64 * 1024)
        let frameBytes = 4_096 + 24
        let bound = threshold.frames + 64

        // Act
        var largestFile = 0
        for index in 0..<300 {
            try await writer.insertProbe(label: "\(index) \(label)")
            _ = await writer.checkpointer.settled()
            largestFile = max(largestFile, try Self.walSize(fixture))
        }
        let history = await writer.checkpointer.settled()

        // Assert
        #expect(history.passes >= 15)
        #expect(history.largestLogFrames >= threshold.frames)
        #expect(history.largestLogFrames < bound)
        #expect(largestFile <= Int(bound) * frameBytes + 32)
        #expect(history.lastPass.map(Self.copiedWholeLog) == true, "\(String(describing: history.lastPass))")
        #expect(try await fixture.labels().count == 300)
    }

    /// Whether a pass copied every frame of the log.
    private static func copiedWholeLog(_ outcome: PassiveCheckpointOutcome) -> Bool {
        switch outcome {
        case .copied(let pass): pass.logFrames > 0 && pass.copiedFrames == pass.logFrames
        case .deferred, .failed: false
        }
    }

    /// The first column of the one row `sql` returns on `connection`.
    private static func single(_ connection: SQLiteConnection, _ sql: String) throws -> SQLiteValue {
        let statement = try connection.prepareUncached(sql)
        guard try statement.step() == .row else {
            return .null
        }
        return statement.column(at: 0)
    }

    /// The size of the store's write-ahead log.
    private static func walSize(_ fixture: StoreFixture) throws -> Int {
        try size(of: URL(filePath: fixture.store.paths.store.path(percentEncoded: false) + "-wal"))
    }

    /// The size of a file.
    private static func size(of file: URL) throws -> Int {
        try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.size] as? Int ?? -1
    }
}
