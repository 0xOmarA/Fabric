import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The collector's working set while a large catch-up body arrives (backbone 2.1; BB-A22): bytes are kept as the
/// chunks they arrived in and written to the spill file chunk by chunk, so receiving a 20 MiB body never holds a
/// grown contiguous buffer or a copy of it. Measured in an exit-test child, because the other suites of the target
/// share this process; serialized so only one child runs at a time.
@Suite(.serialized, .scratchDirectory)
struct ResponseCollectorFootprintTests {
    /// A 20 MiB body without `Content-Length` spills whole, and the receiving child's footprint grows by less than
    /// 9 MB (about 6 MB measured: the 4 MiB of chunks held up to the threshold), where a doubling buffer of up to
    /// 8 MiB copied into a `Data` before the spill grew it by about 15 MB and left those large blocks cached by the
    /// allocator. Weaker oracle: the system `footprint` tool sampling the child every 256 KiB.
    @Test(.timeLimit(.minutes(5)))
    func twentyMebibyteBodyWithoutLengthSpillsWithinAFewMegabytes() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "collector").path(percentEncoded: false)

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [folder = folder as String] in
            let report = try CollectorWorkload.deliver(folder: folder)
            print(CollectorWorkload.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(CollectorWorkload.reportMarker) })
        let report = try JSONDecoder().decode(CollectorFootprintReport.self, from: Data(line.dropFirst(CollectorWorkload.reportMarker.count).utf8))

        // Assert
        #expect(report.spilledBytes == CollectorWorkload.bodyBytes)
        #expect(report.memoryBytes == 0)
        #expect(report.growth < 9_000_000, "footprint grew by \(report.growth) bytes")
    }
}
