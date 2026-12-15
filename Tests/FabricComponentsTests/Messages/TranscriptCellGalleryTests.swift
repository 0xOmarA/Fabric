import AppKit
import FabricComponents
import Testing

/// The row host keeps the visible transcript and its accessibility cells in step.
@MainActor
struct TranscriptCellGalleryTests {
    /// Ordinary rows crossing the viewport skip the colours, layers and layout of inactive overlays.
    @Test func unusedMarkersStayIdleAndReusedMarkersFollowTheRow() throws {
        // Arrange
        let row = TranscriptRowChrome(frame: CGRect(x: 0, y: 0, width: 270, height: 56))
        row.wantsLayer = true
        let ink = NSView()
        row.addSubview(ink)
        row.installChrome(below: ink)
        var colours = 0
        func paint() -> NSColor {
            colours += 1
            return .systemBlue
        }

        // Act
        row.showJumpChrome(false, tint: paint(), bar: paint())
        row.showThreadChrome(false, ink: paint())
        row.showSelectionChrome(focused: false, highlighted: false, fill: paint(), focus: paint())
        row.layoutChrome()
        let idle = (colours, row.subviews.count)
        row.showThreadChrome(true, ink: paint())
        let left = try #require(row.threadRootBar)
        row.clearExtraChrome()
        row.showJumpChrome(true, tint: paint(), bar: paint())
        let jumped = row.showsJumpBar && row.jumpTintColour != nil && row.threadRootBar == nil
        row.clearExtraChrome()
        row.userInterfaceLayoutDirection = .rightToLeft
        row.setFrameSize(NSSize(width: 414, height: 74))
        row.showThreadChrome(true, ink: paint())
        let right = try #require(row.threadRootBar)
        row.clearExtraChrome()
        row.highlightFrame = CGRect(x: 0, y: -10, width: 414, height: 50)
        row.showSelectionChrome(focused: false, highlighted: true, fill: paint(), focus: paint())
        let hovered = row.showsSelectionChrome
        row.highlightFrame = nil
        row.showSelectionChrome(focused: false, highlighted: false, fill: paint(), focus: paint())

        // Assert
        #expect(idle.0 == 0 && idle.1 == 2)
        #expect(left.frame.minX == 0 && left.frame.height == 56)
        #expect(jumped)
        #expect(right.frame.maxX == 414 && right.frame.height == 74)
        #expect(hovered && !row.showsSelectionChrome)
        #expect(!row.showsJumpBar && row.threadRootBar == nil)
        #expect(colours == 5)
    }

    /// The marker over an accessibility cell keeps the underlying row's hit surface and names offscreen content.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func offscreenCellKeepsItsDescriptionAndPassesClicks(_ appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let element = MessageAccessibilityCell()
        let cell = MessageCellView(frame: .zero, element: element, identifier: NSUserInterfaceItemIdentifier("message-cell"))
        let row = TranscriptRowChrome(frame: CGRect(x: 0, y: 0, width: 260, height: 48))
        row.wantsLayer = true
        let label = NSTextField(labelWithString: "We can review the changes at noon.")
        label.frame = CGRect(x: 20, y: 14, width: 220, height: 20)
        row.addSubview(label)
        row.installChrome(below: label)
        row.addSubview(cell)

        // Act
        element.placeholderLabel = label.stringValue
        element.placeholderHelp = "Message in the conversation"
        cell.frame = row.bounds
        row.showSelectionChrome(focused: true, highlighted: true, fill: .quaternaryLabelColor, focus: .systemBlue)
        let image = try #require(ComponentGallery.bitmap(size: row.frame.size, appearance: appearance) { _ in row })
        // Assert
        #expect(element.accessibilityRole() == .cell)
        #expect(element.accessibilityLabel() == label.stringValue)
        #expect(element.accessibilityHelp() == "Message in the conversation")
        #expect(element.accessibilityChildren()?.isEmpty == true)
        #expect(cell.hitTest(CGPoint(x: 10, y: 10)) == nil)
        #expect(element.frame == row.bounds)
        try TranscriptOverlayGalleryTests.write(image, name: "transcript-cell", appearance: appearance)
    }
}
