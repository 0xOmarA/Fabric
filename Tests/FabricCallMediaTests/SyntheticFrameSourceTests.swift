@testable import FabricCallMedia
import Testing
import WebRTC

/// The unsafe island's two directions over WebRTC's own colour conversion: a drawn BGRA frame, converted to I420
/// by WebRTC as its encoder would, reads back as its counter, also after WebRTC scaled it down.
///
/// Weaker oracle (ES 4.2): Fabric reads its own picture here; the aiortc call peer decodes it independently in
/// the `calls` suite after a real codec round trip.
@Suite struct SyntheticFrameSourceTests {
    /// Frames drawn with several counters read back as those counters.
    @Test(arguments: [UInt16(0), 1, 300, 32_768, 65_535])
    func drawnFrameReadsBackAsItsCounter(counter: UInt16) throws {
        // Arrange
        let buffer = try SyntheticFrameSource.pixelBuffer(counter: counter, size: .synthetic)

        // Act
        let reading = SyntheticFrameSource.reading(of: RTCCVPixelBuffer(pixelBuffer: buffer).toI420())

        // Assert
        #expect(reading == .counter(counter))
    }

    /// A frame scaled to half its size, as bandwidth adaptation does, still reads.
    @Test func halfSizeFrameStillReads() throws {
        // Arrange
        let buffer = RTCCVPixelBuffer(pixelBuffer: try SyntheticFrameSource.pixelBuffer(counter: 4_242, size: .synthetic))
        let scaled = buffer.cropAndScale(with: 0, offsetY: 0, cropWidth: 320, cropHeight: 240, scaleWidth: 160, scaleHeight: 120)

        // Act
        let reading = SyntheticFrameSource.reading(of: scaled.toI420())

        // Assert
        #expect(reading == .counter(4_242))
    }
}
