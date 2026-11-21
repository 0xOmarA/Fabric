public import AppKit

/// A native host whose coordinates follow the composer's top-down layout.
open class ComposerTopDownView: NSView {
    /// The host can start with its measured frame or take a frame from its parent later.
    override public init(frame: NSRect = .zero) {
        super.init(frame: frame)
    }

    /// Preserves AppKit's decoding path for native containers.
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// Positions children from the top edge.
    override public var isFlipped: Bool { true }
}
