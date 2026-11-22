import AppKit
import FabricPresentation
import FabricSearch
import FabricUI
import Testing

/// The facet row tracks a native release across the entire option.
@MainActor
@Suite
struct SearchFacetPressTests {
    /// Pressing a row outside the checkmark tracks release and commits the mark only through that release action.
    @Test func theFullRowTracksReleaseBeforeTogglingItsCheckbox() throws {
        // Arrange
        let picker = SearchFacetPopover(facet: .conversations, modifier: .in)
        picker.show([SearchFacetValue(value: "#plans:example.org", name: "Plans", mark: .room(.publicRoom), recent: false)], chosen: [])
        picker.layoutSubtreeIfNeeded()
        let row = try #require(picker.rows.first)
        let besideCheckbox = CGPoint(x: row.frame.maxX - 12, y: row.frame.midY)

        // Act
        let hit = try #require(row.hitTest(besideCheckbox) as? NSButton)
        let priorMask = hit.sendAction(on: .leftMouseUp)
        let actionEvents = NSEvent.EventTypeMask(rawValue: .init(truncatingIfNeeded: priorMask))
        let beforeRelease = row.checkbox.state
        hit.performClick(nil)

        // Assert
        #expect(hit !== row.checkbox)
        #expect(actionEvents.contains(.leftMouseUp))
        #expect(!actionEvents.contains(.leftMouseDown))
        #expect(beforeRelease == .off)
        #expect(row.checkbox.state == .on)
    }
}
