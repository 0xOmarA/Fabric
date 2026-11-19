import AppKit

/// A row whose actions are set on it, which an outside client never reads.
final class DirectoryRow: NSView {
    /// The row's buttons as its actions, set.
    func build(buttons: [NSButton]) {
        setAccessibilityCustomActions(buttons.map { NSAccessibilityCustomAction(name: $0.title) { true } })
    }
}

/// A form button whose actions are the button's own, which an outside client never reaches: it reaches the cell.
class FormishButton: NSButton {
    /// Choose Photo….
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Choose Photo…") { true }]
    }
}

/// A subclass of that button, two levels under NSButton.
final class PhotoButton: FormishButton {
    /// Remove Photo.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: "Remove Photo") { true }]
    }
}
