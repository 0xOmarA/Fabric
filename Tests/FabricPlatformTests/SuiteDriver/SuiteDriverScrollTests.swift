import AppKit
import FabricPlatform
import Testing

/// The in-app driver's set on a scroll area or its scroll bar: a fraction from 0 to 1 scrolls the view there, as a
/// scroll does, so a row can scroll a list the outside driver's wheel cannot reach.
@MainActor
struct SuiteDriverScrollTests {
    /// Mistake: a set leaving the view where it was, scrolling past the document's end, or taking a fraction outside 0 to 1.
    @Test func aFractionScrollsTheAreaThereAndOneOutsideIsRefused() throws {
        // Arrange
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        scroll.hasVerticalScroller = true
        let document = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 200, height: 500))
        scroll.documentView = document
        let area = try #require(AccessibilityElement(scroll))

        // Act
        let half = SuiteDriverCommands.setText("0.5", on: area, application: NSApplication.shared)
        let atHalf = scroll.contentView.bounds.minY
        let end = SuiteDriverCommands.setText("1", on: area, application: NSApplication.shared)
        let atEnd = scroll.contentView.bounds.minY
        let outside = SuiteDriverCommands.setText("1.5", on: area, application: NSApplication.shared)
        let afterOutside = scroll.contentView.bounds.minY

        // Assert
        #expect(half && atHalf == 200)
        #expect(end && atEnd == 400)
        #expect(!outside && afterOutside == 400)
    }
}

/// A document laid out from its top, as the app's lists are.
private final class FlippedDocument: NSView {
    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }
}
