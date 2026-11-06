import AppKit
import CoreGraphics

/// Reads displays and the window server's lists.
@MainActor
enum Screens {
    /// The main display's frame.
    static var frame: CGRect { NSScreen.main?.frame ?? .zero }
    /// Every display.
    static var count: Int { NSScreen.screens.count }
    /// The window list.
    static var listed: Any? { CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) }
    /// The main display.
    static var display: CGDirectDisplayID { CGMainDisplayID() }
}
