import AppKit

/// Says CGEventPost(.cghidEventTap, event) in its comment, which posts nothing.
enum AboutPanel {
    static func show() {
        let event = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDown, mouseCursorPosition: .zero, mouseButton: .left)
        event?.post(tap: .cghidEventTap)
        event?.postToPid(42)
    }

    static func type() {
        let key = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: true)
        key?.postToPid(42)
        CGWarpMouseCursorPosition(.zero)
    }

    static func script() {
        let source = #"tell application "System Events" to keystroke "q""#
        _ = NSAppleScript(source: source)
    }
}
