import FabricCore
import FabricStore
import Foundation
import Testing

/// The checkpoint policy (backbone 5.2; DC 2.1, 16; attack R1-IC-13; C27).
struct CheckpointTests {
    /// R1-IC-13 with a reader in another OS process: while it holds a snapshot, a `TRUNCATE` checkpoint on the
    /// separate connection returns `deferred` at once instead of waiting; once the reader is done the next
    /// checkpoint truncates the WAL. The reader is Fabric's own `ReaderPool` in the child, a weaker oracle
    /// than a third-party reader, which none of the sanctioned counterparts provides.
    @Test func truncateCheckpointDefersWhileOtherProcessReads() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        for index in 0..<20 {
            try await writer.insertProbe(label: "before \(index)")
        }
        let child = try ChildProcess.start(.holdReadSnapshot, root: fixture.root.root)
        try await child.waitForMarker(ChildMarker.ready)
        for index in 0..<20 {
            try await writer.insertProbe(label: "during \(index)")
        }
        let checkpointer = WALCheckpointer(store: fixture.store, profile: .host)
        let clock = ContinuousClock()

        // Act
        let start = clock.now
        let whileReading = try await checkpointer.truncate()
        let waited = clock.now - start
        try child.signal(ChildMarker.release)
        let childResult = try await child.result()
        let afterwards = try await checkpointer.truncate()

        // Assert
        #expect(whileReading == .deferred)
        #expect(waited < .seconds(1))
        #expect(childResult == "rows=20")
        #expect(afterwards == .truncated)
        #expect(try Self.walSize(fixture) == 0)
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

    /// The size of the store's write-ahead log.
    private static func walSize(_ fixture: StoreFixture) throws -> Int {
        let log = fixture.store.paths.store.path(percentEncoded: false) + "-wal"
        return try FileManager.default.attributesOfItem(atPath: log)[.size] as? Int ?? -1
    }
}
