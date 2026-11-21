import AppKit
import FabricComponents
import Testing

/// Measures the call stage's placement at the two supported window sizes.
struct CallStageGeometryTests {
    /// Camera and local share keep their aspect ratio and both fit in the minimum window's live stage.
    @Test func twoPreviewsFitBetweenTheMinimumWindowsBands() throws {
        // Arrange
        let width = CallWindowMetrics.videoMinimum.width
        let stage = CGRect(x: 0, y: 60, width: width, height: CallWindowMetrics.videoMinimum.height - 36 - 60)

        // Act
        let tiles = CallWindowMetrics.stackedTiles(count: 2, in: stage)
        let lower = try #require(tiles.first)
        let upper = try #require(tiles.last)

        // Assert
        #expect(tiles.count == 2)
        #expect(stage.height == 204)
        #expect(lower.height == 82 && upper.height == 82)
        #expect(abs(lower.width / lower.height - 1.6) < 0.001)
        #expect(lower.minY - stage.minY == 16)
        #expect(stage.maxY - upper.maxY == 16)
        #expect(upper.minY - lower.maxY == 8)
        #expect(stage.contains(lower) && stage.contains(upper))
    }
}
