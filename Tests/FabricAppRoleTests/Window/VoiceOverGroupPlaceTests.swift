import AppKit
import FabricAppRole
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// A named group VoiceOver reads around controls (the rail's "Views" here) answers where its members are and which of
/// them show at the time it is asked, in the production window: after the window moves, its outline and Accessibility
/// hit-testing (VoiceOver following the pointer, Voice Control) are where the tabs are now, and a tab hidden since is no
/// longer listed, though VoiceOver has not read the rail's children again.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct VoiceOverGroupPlaceTests {
    /// The window moves 60 pt right and 40 pt up after the rail was read: the group's frame moves with it and equals its
    /// tabs' frames together; a tab hidden afterwards leaves the group's children.
    @Test func theGroupsFrameAndMembersFollowTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = try #require(open.window.window)
        window.layoutIfNeeded()
        let group = try #require(
            VoiceOverSweep.elements(of: window).first { $0.accessibilityRole() == .tabGroup && $0.accessibilityLabel() == L10n.a11yRailViews() })
        let tiles = open.window.shell.rail.tabTiles
        let before = group.accessibilityFrame()
        let listed = group.accessibilityChildren()?.count

        // Act
        window.setFrameOrigin(NSPoint(x: window.frame.minX + 60, y: window.frame.minY + 40))
        let moved = group.accessibilityFrame()
        let drawn = tiles.map { $0.accessibilityFrame() }.reduce(NSRect.null) { $0.union($1) }
        tiles[2].isHidden = true
        let afterHiding = group.accessibilityChildren()?.count
        tiles[2].isHidden = false
        await open.close()

        // Assert
        #expect(!before.isEmpty)
        #expect(moved == before.offsetBy(dx: 60, dy: 40), "\(before) → \(moved)")
        #expect(moved == drawn, "\(moved) drawn at \(drawn)")
        #expect(listed == 3 && afterHiding == 2, "\(String(describing: listed)) then \(String(describing: afterHiding))")
    }
}
