import AppKit
import FabricUI
import Testing

/// A page's header (DESIGN.md 3.4.3), Slack's view header with a title alone (its Threads view, the reference Slack,
/// 2026-12-05): 49 pt, the title in the conversation header's 18 pt Black and Slack's body ink with its words 18 pt in,
/// on the band's middle, and the 1 pt line along the bottom inside the 49 pt.
@MainActor
@Suite
struct PageHeaderViewTests {
    /// The title starts 18 pt in and sits on the band's middle. The divider occupies the last point.
    @Test func theTitleAndTheLineStandWhereSlacksDo() {
        // Arrange
        let header = PageHeaderView(title: "Threads")
        header.frame = NSRect(x: 0, y: 0, width: 600, height: PageHeaderView.height)

        // Act
        header.layoutSubtreeIfNeeded()
        let title = header.title.frame

        // Assert
        #expect(PageHeaderView.height == 49)
        #expect(title.minX + 2 == 18)
        #expect(title.midY == header.bounds.midY)
        #expect(header.bottomLine == NSRect(x: 0, y: 48, width: 600, height: 1))
        #expect(header.title.font == FabricFont.font(.headerTitle))
        #expect(header.title.textColor == FabricColor.color(.bodyText))
        #expect(header.accessibilityRole() == .group && header.accessibilityLabel() == "Threads")
    }
}
