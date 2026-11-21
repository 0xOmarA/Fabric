package import AppKit

/// A clear native host with top-down coordinates for measured frame components.
package final class FlippedContainerView: NSView {
    /// A clear host, optionally placed by its containing frame.
    override package init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    /// Shell components are composed in code.
    package required init?(coder: NSCoder) { nil }

    /// The host's children use the same top-down measure as its containing frame.
    override package var isFlipped: Bool { true }
}
