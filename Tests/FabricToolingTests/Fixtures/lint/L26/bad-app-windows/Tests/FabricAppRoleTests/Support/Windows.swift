import AppKit

/// Reads the application's shared window list.
@MainActor
enum Windows {
    /// Every window.
    static var all: [NSWindow] { NSApp.windows + NSApplication.shared.windows }
    /// The focused ones.
    static var focused: [NSWindow?] { [NSApp.keyWindow, NSApp.mainWindow, NSApp.orderedWindows.first] }
}
