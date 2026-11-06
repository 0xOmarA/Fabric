import AppKit
import Testing

/// Activates and runs the shared application.
@MainActor
struct LaunchTests {
    /// The app launches.
    @Test func appLaunches() {
        // Arrange
        let app = NSApplication.shared

        // Act
        app.finishLaunching()
        NSApp.activate()
        app.activate(ignoringOtherApps: true)
        NSApp.run()

        // Assert
        #expect(app.isRunning)
    }
}
