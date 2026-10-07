import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The cursor's working set over a spilled catch-up (backbone 2.1; DC 6.4; BB-A22): the head's to-device events are
/// decoded one portion at a time and room units are produced one at a time, so the footprint stays far below the
/// to-device section alone. Measured in an exit-test child, because the other suites of the target share this
/// process; serialized so only one child runs at a time.
@Suite(.serialized, .scratchDirectory)
struct SegmentCursorFootprintTests {
    /// 3,000 to-device events (about 5 MB of Olm ciphertext) and 200 rooms of 20 messages, rooms first in the bytes:
    /// the head comes first in portions of at most 100 that add up to every event, every room is applied, and the
    /// reading child's footprint grows by less than 12 MB (6 to 7 MB measured), where decoding the whole section up
    /// front kept its bytes, its tape and every event alive for the whole response and grew it by about 20 MB
    /// (BB-A22). Weaker oracle: the system `footprint` tool sampling the child after each unit.
    @Test(.timeLimit(.minutes(5)))
    func catchUpToDeviceIsHeldOnePortionAtATime() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "cursor")
        let spill = folder.appending(path: "sync.json")
        try CursorWorkload.writeBody(to: spill)
        let path = spill.path(percentEncoded: false)

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [path = path as String] in
            let report = try CursorWorkload.read(path: path)
            print(CursorWorkload.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(CursorWorkload.reportMarker) })
        let report = try JSONDecoder().decode(CursorFootprintReport.self, from: Data(line.dropFirst(CursorWorkload.reportMarker.count).utf8))

        // Assert
        #expect(report.portions.reduce(0, +) == CursorWorkload.toDeviceEvents)
        #expect(report.portions.allSatisfy { $0 <= 100 })
        #expect(report.portions.count >= 30)
        #expect(report.rooms == CursorWorkload.rooms)
        #expect(report.growth < 12_000_000, "footprint grew by \(report.growth) bytes")
    }
}
