public import AppKit

/// A conversation tab's content fallback when none of its controls can take focus yet.
open class TabContentFocusView: NSView {
    /// The host can transfer focus here before hiding the previous tab's content.
    override public var acceptsFirstResponder: Bool {
        !isHiddenOrHasHiddenAncestor
    }

    /// The tab's own controls remain the stops in the key-view loop.
    override public var canBecomeKeyView: Bool {
        false
    }
}
