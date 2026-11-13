import AppKit

/// The forms' parts.
enum FormKit {
    /// A label reading `text`.
    static func label(_ text: String) -> NSTextField {
        NSTextField(labelWithString: text)
    }

    /// A view holding `text`.
    static func panel(_ text: String) -> NSView {
        NSView()
    }
}
