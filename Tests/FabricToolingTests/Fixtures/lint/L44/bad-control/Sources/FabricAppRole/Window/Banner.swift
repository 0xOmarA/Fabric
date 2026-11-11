import AppKit

/// The window's banner line.
final class Banner: NSView {
    /// The line's words.
    let line = NSTextField(labelWithString: "")

    /// A banner reading `text`.
    func show(_ text: String) {
        line.setAccessibilityRole(.staticText)
        line.stringValue = text
    }
}
