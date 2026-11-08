import AppKit

/// The opt-in gui suite reads the real screens.
@MainActor
enum AppTests {
    /// The display.
    static var frame: CGRect { NSScreen.main?.frame ?? .zero }
}
