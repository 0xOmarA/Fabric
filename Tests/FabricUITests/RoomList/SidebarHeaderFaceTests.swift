import AppKit
import FabricUI
import Testing

/// Only a section header's drawn heading acts; the gap above it is inert (B-110).
@MainActor
@Suite
struct SidebarHeaderFaceTests {
    /// The first header's whole 28 pt row is its face; a later header's 38 pt row leaves out the 10 pt gap at its top,
    /// so a point 5 pt into that gap neither hovers nor collapses, and a point on the heading does.
    @Test func theGapAboveAHeadingIsNotPartOfIt() {
        // Arrange
        let first = NSRect(x: 0, y: 0, width: 240, height: SidebarSectionHeaderView.height(first: true))
        let later = NSRect(x: 0, y: 200, width: 240, height: SidebarSectionHeaderView.height(first: false))

        // Act
        let firstFace = SidebarSectionHeaderView.face(of: first, first: true)
        let laterFace = SidebarSectionHeaderView.face(of: later, first: false)

        // Assert
        #expect(firstFace == first)
        #expect(laterFace == NSRect(x: 0, y: 210, width: 240, height: 28))
        #expect(!laterFace.contains(NSPoint(x: 100, y: 205)))
        #expect(laterFace.contains(NSPoint(x: 100, y: 224)))
    }
}
