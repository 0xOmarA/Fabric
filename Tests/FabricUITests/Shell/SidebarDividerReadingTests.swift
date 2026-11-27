import AppKit
import FabricComponents
import FabricUI
import Testing

/// The sidebar divider's keyboard stop is read inside the split group, as AppKit's splitters are (K7: drawn on the
/// window's field over the split's edge, it was the field's child beside the split group, two elements lying in one
/// place for VoiceOver), and its frame for Accessibility is the gap between the panes, over neither.
@MainActor
struct SidebarDividerReadingTests {
    /// Mistake: the stop listed by the window's field beside the split group, or missing from the split group, or naming
    /// the field as its parent.
    @Test func theDividerStopIsTheSplitGroupsChild() throws {
        // Arrange
        let (shell, window) = FieldCoverTests.shell()
        shell.view.layoutSubtreeIfNeeded()
        let stop = shell.sidebarDivider
        let split = shell.split.splitView

        // Act
        let fieldChildren = (shell.field.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
        let splitChildren = (split.accessibilityChildren() ?? []).compactMap { $0 as? NSView }
        let parent = stop.accessibilityParent() as? NSView
        let band = stop.accessibilityBand.map { stop.convert($0, to: shell.field) }
        let pane = shell.listPane.view.convert(shell.listPane.view.bounds, to: shell.field)
        let card = shell.conversationCard.view.convert(shell.conversationCard.view.bounds, to: shell.field)
        window.close()

        // Assert
        #expect(!fieldChildren.contains { $0 === stop }, "the field still lists the divider beside the split group")
        #expect(fieldChildren.contains { $0 === split } || fieldChildren.contains { split.isDescendant(of: $0) })
        #expect(stop.isHidden || splitChildren.contains { $0 === stop })
        #expect(parent === split)
        #expect(band.map { $0.intersection(pane).width < 0.5 && $0.intersection(card).width < 0.5 } == true, "\(String(describing: band)) over \(pane) or \(card)")
    }
}
