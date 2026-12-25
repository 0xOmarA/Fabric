import CoreGraphics
import FabricComponents
import Testing

/// Tests the viewer's fit, resize and zoom limits.
struct MediaViewerZoomTests {
    @Test(arguments: [CGFloat(0.24), 0.32, 0.49, 0.658, 0.743, 0.98])
    func fittedZoomSkipsANearbyPresetInBothDirections(_ fit: CGFloat) {
        var zoom = MediaViewerZoom(picture: CGSize(width: 1600, height: 900), area: CGSize(width: fit * 1600, height: 900))
        let initial = zoom.scale
        zoom.zoomIn()
        #expect(zoom.scale >= initial * 1.10)
        zoom.zoomOut()
        #expect(zoom.scale == initial)
        zoom.actualSize()
        #expect(zoom.scale == 1)
    }

    /// Steps and pinch stay between the fitted scale and 800 percent.
    @Test func zoomStepsStayWithinTheLimits() {
        var zoom = MediaViewerZoom(picture: CGSize(width: 4000, height: 3000), area: CGSize(width: 1000, height: 1000))

        let fitted = zoom.scale
        zoom.zoomIn()
        let firstStep = zoom.scale
        for _ in 0..<40 {
            zoom.zoomIn()
        }
        let top = (zoom.scale, zoom.canZoomIn)
        for _ in 0..<40 {
            zoom.zoomOut()
        }
        let bottom = (zoom.scale, zoom.canZoomOut)
        zoom.set(100)
        let pinchedUp = zoom.scale
        zoom.set(0.01)
        let pinchedDown = zoom.scale

        #expect(fitted == 0.25)
        #expect(firstStep == 1.0 / 3)
        #expect(top == (8, false))
        #expect(bottom == (0.25, false))
        #expect(pinchedUp == 8)
        #expect(pinchedDown == 0.25)
    }

    /// A picture smaller than the space is never enlarged to fit: it opens at actual size, and it cannot be made smaller
    /// than that.
    @Test func aSmallPictureOpensAtActualSizeAndGoesNoSmaller() {
        var zoom = MediaViewerZoom(picture: CGSize(width: 200, height: 100), area: CGSize(width: 1000, height: 800))

        let opened = zoom.scale
        zoom.zoomOut()

        #expect(opened == 1)
        #expect(zoom.scale == 1)
        #expect(!zoom.canZoomOut && !zoom.overfills)
    }

    /// A double click switches between fitted and actual size, and where those are the same, between fitted and 200
    /// percent; Actual Size and Zoom to Fit go where they say.
    @Test func doubleClickSwitchesBetweenFittedAndActualSize() {
        var large = MediaViewerZoom(picture: CGSize(width: 2000, height: 1000), area: CGSize(width: 1000, height: 1000))
        var small = MediaViewerZoom(picture: CGSize(width: 300, height: 200), area: CGSize(width: 1000, height: 1000))

        large.toggle()
        let largeIn = (large.scale, large.overfills)
        large.toggle()
        let largeBack = large.scale
        small.toggle()
        let smallIn = small.scale
        small.toggle()
        let smallBack = small.scale
        large.actualSize()
        let actual = large.scale
        large.fit()

        #expect(largeIn == (1, true))
        #expect(largeBack == 0.5)
        #expect(smallIn == 2)
        #expect(smallBack == 1)
        #expect(actual == 1)
        #expect(large.isFitted)
    }

    /// A fitted picture stays fitted when the window changes size; a zoomed one keeps its scale.
    @Test func resizingKeepsFittedOrTheScale() {
        var zoomed = MediaViewerZoom(picture: CGSize(width: 2000, height: 1000), area: CGSize(width: 1000, height: 1000))
        let fitted = zoomed
        zoomed.zoomIn()

        let fittedAfter = fitted.resized(to: CGSize(width: 500, height: 500))
        let zoomedAfter = zoomed.resized(to: CGSize(width: 500, height: 500))

        #expect(fittedAfter.isFitted && fittedAfter.scale == 0.25)
        #expect(zoomedAfter.scale == zoomed.scale)
    }
}
