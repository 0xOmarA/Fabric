import AppKit
import FabricComponents
import Testing

/// Renders the docked bar as it rests and while leaving.
@MainActor
struct DockedCallGalleryTests {
    /// The docked pop-out keeps its own 6 pt radius at each window width.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func thePopOutKeepsItsOwnRadiusAndHitTarget(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let popOut = ActionButtonView()
        let leave = ActionButtonView()
        leave.title = "Leave"
        let bar = DockedCallBar(
            height: 56, identifier: NSUserInterfaceItemIdentifier("docked"), font: .boldSystemFont(ofSize: 17),
            headphones: nil, popOut: popOut, leave: leave, fittingLeaveWidth: { leave.fittingSize.width },
            colours: { _ in (.black, .darkGray, .white) })
        bar.showTitle("Call with Aster", spoken: "Call with Aster, 02:14")

        // Act
        let frames = try [CGFloat(760), CGFloat(1440)].map { width in
            _ = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: 56), appearance: appearance) { _ in bar })
            return (width, popOut.frame, leave.frame, popOut.layer?.cornerRadius)
        }
        bar.leaveBar()
        _ = try #require(ComponentGallery.bitmap(size: CGSize(width: 760, height: 56), appearance: appearance) { _ in bar })

        // Assert
        for (width, tile, leaveFrame, radius) in frames {
            #expect(tile.size == CGSize(width: 36, height: 36))
            #expect(tile.minY == 10 && leaveFrame.minY == 10)
            #expect(radius == 6)
            #expect(leaveFrame.minX - tile.maxX == 8)
            #expect(width - leaveFrame.maxX == 16)
        }
        #expect(bar.isLeaving && popOut.isHidden && leave.isHidden)
        #expect(bar.hitTest(CGPoint(x: 20, y: 20)) == nil)
    }
}
