public import AppKit

/// A native host whose coordinates follow the composer's top-down layout.
open class ComposerTopDownView: NSView {
    /// Positions children from the top edge.
    override public var isFlipped: Bool { true }
}
