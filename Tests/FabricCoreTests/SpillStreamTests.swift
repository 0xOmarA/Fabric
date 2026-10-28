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
