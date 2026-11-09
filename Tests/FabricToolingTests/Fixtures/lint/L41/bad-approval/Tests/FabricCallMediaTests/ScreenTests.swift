import ScreenCaptureKit

/// A default test that captures the screen.
enum ScreenTests {
    /// The shareable content.
    static func screen() { SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { _, _ in } }
}
