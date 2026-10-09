import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The session delegate's working set while a large body arrives (backbone 2.1, 9.1; BB-A22): URLSession hands body
/// bytes over as discontiguous network buffers, and the delegate writes them region by region. Measured in an
/// exit-test child, because the other suites of the target share this process; serialized so only one child runs at
/// a time.
@Suite(.serialized, .scratchDirectory)
struct SessionDeliveryFootprintTests {
    /// Twenty-four deliveries of 256 KiB regions, 2 to 3.5 MiB each and each of a size of its own, sent to the
    /// delegate as URLSession sends them, spill whole (67 MiB), and the child's footprint grows by less than 16 MB
    /// (5 to 6 MB measured: a delivery's regions and the spill file's writes). When the delegate took `Data`, each
    /// delivery was first copied into one block of its size, which the allocator kept, and the footprint grew by 76
    /// to 80 MB, the sum of the copies. Weaker oracle: the system `footprint` tool.
    @Test(.timeLimit(.minutes(5)))
    func discontiguousDeliveriesAreWrittenWithoutJoining() async throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "delivery").path(percentEncoded: false)

        // Act
        let result = await #expect(processExitsWith: .success, observing: [\.standardOutputContent]) { [folder = folder as String] in
            let report = try await DeliveryWorkload.deliver(folder: folder)
            print(DeliveryWorkload.reportMarker + String(decoding: try JSONEncoder().encode(report), as: UTF8.self))
        }
        let output = String(decoding: result?.standardOutputContent ?? [], as: UTF8.self)
        let line = try #require(output.split(separator: "\n").first { $0.hasPrefix(DeliveryWorkload.reportMarker) })
        let report = try JSONDecoder().decode(DeliveryFootprintReport.self, from: Data(line.dropFirst(DeliveryWorkload.reportMarker.count).utf8))

        // Assert
        #expect(report.spilledBytes == DeliveryWorkload.bodyBytes)
        #expect(report.growth < 16_000_000, "footprint grew by \(report.growth) bytes")
    }
}
