import AppKit

/// A toggle.
final class Toggle: NSButton {
    /// Names the toggle.
    func name(_ label: String) {
        setAccessibilityLabel(label)
    }
}
