import ScreenCaptureKit

/// The GUI test driver captures a window.
enum WindowCapture {
    /// The shareable content.
    static func capture() { SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { _, _ in } }
}
