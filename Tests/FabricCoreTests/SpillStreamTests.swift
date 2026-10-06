import FabricCore
import FabricJSON
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The stream reader over real spill files through `FileByteSource` (backbone 2.1, 2.2; DC 6.4; attack
/// R2-PERFORMANCE-10). The footprint bounds are measured in exit-test children (`IsolatedFootprint`), because
/// the other suites of the target share this process; serialized so only one large child runs at a time.
@Suite(.serialized, .scratchDirectory) struct SpillStreamTests {
    /// Footprint bound: a 50 MB spill file is read with the physical footprint growing by less than 24 MB,
    /// far below the body itself (weaker oracle: the system `footprint` tool sampling the reading child).
    @Test func streamReaderYieldsRoomsWithinFixedMemory() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "spill")

        // Act
        let measured = try await IsolatedFootprint.measure(.rooms, in: scratch, parentLoad: .idle)
        let report = try JSONDecoder().decode(RoomsStreamReport.self, from: measured.report)

        // Assert
        #expect(report.byteCount > 50_000_000)
        #expect(Array(report.order.prefix(3)) == ["next_batch", "to_device", "account_data"])
        #expect(report.order.dropFirst(3).allSatisfy { $0 == "room" })
        #expect(report.eventCounts.count == 5_000)
        #expect(report.eventCounts.allSatisfy { $0 == 10 })
        #expect(report.footprint.growth < 24_000_000, "footprint grew by \(report.footprint.growth) bytes")
    }

    /// Footprint bound: a 40,000-member state array (about 11 MB) is yielded in parts of at most 2,000 events
    /// with the footprint growing by less than 8 MB (weaker oracle: the system `footprint` tool sampling the
    /// reading child).
    @Test func stateArrayStreamsInPartsWithinFixedMemory() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "spill")

        // Act
        let measured = try await IsolatedFootprint.measure(.state, in: scratch, parentLoad: .idle)
        let report = try JSONDecoder().decode(StateStreamReport.self, from: measured.report)

        // Assert
        #expect(report.stateCount == SpillWorkload.stateMembers)
        #expect(report.stateByteCount > 10_000_000)
        #expect(report.placement == String(describing: ArrayPlacement.partitioned))
        #expect(report.stateEventsInRoomView == 0)
        #expect(report.timelineEventsInRoomView == 1)
        #expect(report.partSizes == Array(repeating: 2_000, count: 20))
        #expect(report.outOfOrderParts.isEmpty)
        #expect(report.footprint.growth < 8_000_000, "footprint grew by \(report.footprint.growth) bytes")
    }

    /// Memory the test process touches while the state array is read (as a concurrently running suite does)
    /// stays out of the bound: the test process grows by 48 MB inside the measuring window and the reader's
    /// growth still stays under 8 MB.
    @Test func memoryTouchedByTheTestProcessStaysOutOfTheStateArrayBound() async throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "spill")
        let load = ParentLoad.touching(bytes: 48 << 20)

        // Act
        let measured = try await IsolatedFootprint.measure(.state, in: scratch, parentLoad: load)
        let report = try JSONDecoder().decode(StateStreamReport.self, from: measured.report)

        // Assert
        #expect(measured.parentGrowth > 40_000_000, "test process grew by \(measured.parentGrowth) bytes")
        #expect(report.partSizes == Array(repeating: 2_000, count: 20))
        #expect(report.footprint.growth < 8_000_000, "footprint grew by \(report.footprint.growth) bytes")
    }

    /// A range longer than one 64 KiB read comes back byte for byte, and a file shortened past the first
    /// chunks is unreadable at the exact offset where it ends (backbone 2.1).
    @Test func longRangeIsReadExactlyAcrossChunksAndShortenedAtTheFailingOffset() throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "spill")
        let spill = scratch.appending(path: "sync.json")
        let bytes = (0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) }
        try Data(bytes).write(to: spill)
        let source = try FileByteSource(url: spill)

        // Act
        let middle = try source.read(1_000..<151_000)
        try Data(bytes.prefix(130_001)).write(to: spill)
        let shortened = Result { try source.read(65_000..<200_000) }

        // Assert
        #expect(middle == Array(bytes[1_000..<151_000]))
        #expect(throws: JSONByteSourceError.unreadable(offset: 130_001)) { try shortened.get() }
    }

    /// A spill file that vanished or was shortened after it was opened is reported as missing or unreadable
    /// at the failing offset, never read as an empty or truncated body (backbone 2.1).
    @Test func missingOrShortenedSpillFileIsUnreadableNotEmpty() throws {
        // Arrange
        let scratch = try TestScratch.newFolder(named: "spill")
        let spill = scratch.appending(path: "sync.json")
        try Data(#"{"next_batch":"s1","to_device":{"events":[]}}"#.utf8).write(to: spill)
        let source = try FileByteSource(url: spill)
        try Data(#"{"next_batch""#.utf8).write(to: spill)

        // Act
        let missing = Result { try FileByteSource(url: scratch.appending(path: "absent.json")) }
        let shortened = Result { try source.read(0..<source.byteCount) }

        // Assert
        #expect(throws: FileByteSourceError.missing) { try missing.get() }
        #expect(throws: JSONByteSourceError.unreadable(offset: 13)) { try shortened.get() }
        #expect(source.byteCount == 45)
    }
}
