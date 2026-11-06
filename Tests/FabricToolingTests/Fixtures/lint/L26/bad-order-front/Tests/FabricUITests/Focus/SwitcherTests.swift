import AppKit
import Testing

/// Puts panels on screen.
@MainActor
struct SwitcherTests {
    /// The switcher shows.
    @Test func switcherShows() {
        // Arrange
        let panel = NSPanel()

        // Act
        panel.makeKeyAndOrderFront(nil)
        panel.orderFront(nil)
        panel.orderFrontRegardless()
        panel.orderWindow(.above, relativeTo: 0)

        // Assert
        #expect(panel.isVisible)
    }
}
