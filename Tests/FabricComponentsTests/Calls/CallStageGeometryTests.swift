import AppKit
import FabricComponents
import Testing

/// Measures the call stage's placement at the two supported window sizes.
struct CallStageGeometryTests {
    /// An expanded audio stage retains its controls through the same idle interval as a small audio stage.
    @Test func onlyExpandedVideoAllowsIdleChromeToHide() {
        // Arrange
        let windowStates = [(false, false), (true, false), (false, true), (true, true)]

        // Act
        let fades = windowStates.map { expanded, video in
            CallWindowMetrics.hidesIdleChrome(isExpanded: expanded, displaysVideo: video)
        }

        // Assert
        #expect(fades == [false, false, false, true])
    }

    /// At 480 pt the whole toolbar is centered, while the 960 pt window can separate Leave.
    @Test func videoToolbarCentersTheFullRowWhenSpaceIsTight() {
        // Arrange
        let controls: [CGFloat] = [77, 77, 47, 47]
        let leaveWidth: CGFloat = 72

        // Act
        let minimum = CallWindowMetrics.videoToolbar(in: 480, controls: controls, leave: leaveWidth)
        let expanded = CallWindowMetrics.videoToolbar(in: 960, controls: controls, leave: leaveWidth)

        // Assert
        #expect(minimum.controls == 59)
        #expect(minimum.leave - minimum.controls - 275 == 16)
        #expect(abs(minimum.controls - (480 - minimum.leave - leaveWidth)) == 1)
        #expect(expanded.controls == 343 && expanded.leave == 872)
    }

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
