public import AppKit

/// A clear native host with top-down coordinates for measured shell and composer components.
open class FlippedContainerView: NSView {
    /// A clear host, optionally placed by its containing frame.
    override public init(frame frameRect: NSRect = .zero) {
        super.init(frame: frameRect)
    }

    /// Preserves AppKit's decoding path for native containers.
    public required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    /// The host's children use the same top-down measure as its containing frame.
    override public var isFlipped: Bool { true }
}
