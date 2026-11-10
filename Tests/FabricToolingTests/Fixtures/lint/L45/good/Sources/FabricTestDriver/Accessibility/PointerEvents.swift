import AppKit

/// Posts to the scratch bundle's process alone, never through CGEventPost(.cghidEventTap, event) or a warp of the
/// pointer (CGWarpMouseCursorPosition): `event.post(tap:)` would land in the person's frontmost app.
enum PointerEvents {
    static func press(_ event: CGEvent, pid: pid_t) {
        event.postToPid(pid)
    }

    /// An AppleScript the driver never runs: tell application "System Events" to keystroke "q".
    static let note = "no keystrokes are sent"
}
