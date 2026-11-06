import AppKit

/// The GUI test driver reads the real screens.
@MainActor
enum MenuExtras {
    /// Every display.
    static var screens: [NSScreen] { NSScreen.screens }
}
