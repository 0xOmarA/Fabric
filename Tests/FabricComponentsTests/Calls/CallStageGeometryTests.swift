import AppKit
import FabricComponents
import Testing

/// Measures the call stage's placement at the two supported window sizes.
struct CallStageGeometryTests {
    /// Camera and local share keep their aspect ratio and both fit in the minimum window's live stage.
    @Test func twoPreviewsFitBetweenTheMinimumWindowsBands() throws {
        // Arrange
        let window = CGSize(width: 480, height: 300)
        let layout = CallWindowLayout(size: window, window: .large, controls: [], leave: 0, titleCentre: 16, bands: true)

        // Act
        let tiles = CallWindowLayout.stackedTiles(count: 2, in: layout.stage)
        let lower = try #require(tiles.first)
        let upper = try #require(tiles.last)

        // Assert
        #expect(tiles.count == 2)
        #expect(layout.stage.height == 204)
        #expect(lower.height == 82 && upper.height == 82)
        #expect(abs(lower.width / lower.height - 1.6) < 0.001)
        #expect(lower.minY - layout.stage.minY == 16)
        #expect(layout.stage.maxY - upper.maxY == 16)
        #expect(upper.minY - lower.maxY == 8)
        #expect(layout.stage.contains(lower) && layout.stage.contains(upper))
    }
}
