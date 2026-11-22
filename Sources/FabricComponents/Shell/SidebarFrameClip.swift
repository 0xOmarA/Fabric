package import AppKit

/// Clips the sidebar's live content to the same outline as the surrounding pane (DESIGN 2.4).
package final class SidebarFrameClip: NSView {
    /// The existing painter's outline in top-down coordinates, mirrored for right-to-left.
    package var outline: (CGRect, Bool) -> CGPath = { bounds, _ in
        /// The default outline clips to the full pane bounds.
        let path = CGMutablePath()
        path.addRect(bounds)
        return path
    } {
        didSet { updateMask() }
    }
    /// A retained mask avoids replacing the content layer on resize, collapse, or direction changes.
    private let shape = CAShapeLayer()

    /// The clip starts empty and takes the size of the sidebar's backing pane.
    package init() {
        super.init(frame: .zero)
        wantsLayer = true
        shape.actions = ["bounds": NSNull(), "position": NSNull(), "path": NSNull()]
        layer?.mask = shape
    }

    /// Sidebar frames are composed in code.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Rebuilds the outline after a native split changes the pane size.
    override package func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        updateMask()
    }

    /// The same leading corners move to the other side as the rest of the sidebar.
    override package var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet { updateMask() }
    }

    /// Converts the painter's top-down shape to the layer's bottom-up coordinate space.
    private func updateMask() {
        shape.frame = bounds
        let transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: bounds.height)
        /// The default outline clips to the full pane bounds.
        let path = CGMutablePath()
        path.addPath(outline(shape.bounds, userInterfaceLayoutDirection == .leftToRight), transform: transform)
        shape.path = path
    }
}
