import CoreGraphics
import FabricComponents
import Testing

/// C65's full main menu and long receipts submenu in the smallest app window.
struct MenuCardViewportGalleryTests {
    /// A 490 pt main menu still keeps both margins and reveals its keyboard selection.
    @Test func crowdedMainMenuRevealsItsKeyboardSelection() {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 760, height: 480)
        let desired = CGSize(width: 300, height: 490)
        let last = CGRect(x: 0, y: 450, width: 0, height: 28)

        // Act
        let size = MenuCardViewport.fittedSize(desired, in: window)
        let origin = MenuCardViewport.origin(CGPoint(x: 454, y: -18), size: size, in: window)
        let viewport = MenuCardViewport(bounds: CGRect(origin: .zero, size: size), listHeight: desired.height, pinnedStart: nil)
        let firstFrame = viewport.visible(last, offset: 0)
        let selected = viewport.visible(last, offset: viewport.offset(revealing: last, from: 0))

        // Assert
        #expect(CGRect(origin: origin, size: size) == CGRect(x: 452, y: 8, width: 300, height: 464))
        #expect(firstFrame.height == 14)
        #expect(selected == CGRect(x: 0, y: 436, width: 300, height: 28))
        #expect(!selected.contains(CGPoint(x: -1, y: 450)) && !selected.contains(CGPoint(x: 301, y: 450)))
    }

    /// A 463 pt card must move from y 475 to y 429 after its rows have arrived in a 900 pt window.
    @Test func growingMenuReappliesItsTrailingClearance() {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 452, height: 463)

        // Act
        let contained = MenuCardViewport.updatedOrigin(CGPoint(x: 930, y: 475), size: size, in: window, rowShiftFromTop: 0, flipped: true)
        let anchored = MenuCardViewport.updatedOrigin(CGPoint(x: 930, y: 300), size: size, in: window, rowShiftFromTop: 28, flipped: true)

        // Assert
        #expect(contained == CGPoint(x: 930, y: 429))
        #expect(anchored == CGPoint(x: 930, y: 272))
        #expect(CGRect(origin: contained, size: size).maxY == 892)
    }

    /// A long receipt name stays inside the window and Show All keeps the same target while names scroll.
    @Test func longReceiptMenuKeepsItsFinalActionPinned() {
        // Arrange
        let window = CGRect(x: 0, y: 0, width: 760, height: 480)
        let desired = CGSize(width: 870, height: 629)
        let lastReader = CGRect(x: 0, y: 544, width: 0, height: 28)
        let all = CGRect(x: 0, y: 589, width: 0, height: 28)

        // Act
        let size = MenuCardViewport.fittedSize(desired, in: window)
        let origin = MenuCardViewport.origin(CGPoint(x: -268, y: 200), size: size, in: window)
        let viewport = MenuCardViewport(bounds: CGRect(origin: .zero, size: size), listHeight: desired.height, pinnedStart: 572)
        let end = viewport.offset(revealing: lastReader, from: 0)

        // Assert
        #expect(CGRect(origin: origin, size: size) == window.insetBy(dx: 8, dy: 8))
        #expect(viewport.visible(lastReader, offset: 0).isNull)
        #expect(viewport.visible(lastReader, offset: end) == CGRect(x: 0, y: 379, width: 744, height: 28))
        #expect(viewport.visible(all, offset: 0) == CGRect(x: 0, y: 424, width: 744, height: 28))
        #expect(viewport.visible(all, offset: end) == viewport.visible(all, offset: 0))
    }
}
