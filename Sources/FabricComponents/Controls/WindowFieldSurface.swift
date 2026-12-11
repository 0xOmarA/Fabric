public import AppKit

/// Window-relative geometry and artwork for a sidebar wash.
package struct WindowFieldPane {
    /// The pane's frame in the same coordinates as the field.
    package let frame: CGRect
    /// The pane's measured corner clip in field coordinates.
    package let clip: CGPath
    /// The rim round the pane, when the current palette draws it.
    package let rim: WindowFieldRim?
    /// Paints the wash in the supplied clip, aligned to the background.
    package let paint: @MainActor (CGContext, CGRect, CGPath) -> Void

    /// Supplies the wash geometry and its theme renderer.
    package init(frame: CGRect, clip: CGPath, rim: WindowFieldRim?, paint: @escaping @MainActor (CGContext, CGRect, CGPath) -> Void) {
        self.frame = frame
        self.clip = clip
        self.rim = rim
        self.paint = paint
    }
}

/// The sidebar's visible rim: along its top, its two rounded outside corners and its bottom, and down the edge it shares
/// with the card after it, square at that edge's corners, so the one divider between them is the pane's last column,
/// as Slack's sidebar's `border-right` is (the card after it leaves its own leading rim open).
package struct WindowFieldRim {
    /// The visual leading edge, used when mirroring the window.
    private let leftToRight: Bool
    /// The panel's corner radius.
    private let radius: CGFloat
    /// The thickness of its inside rim.
    private let width: CGFloat
    /// The role colour in the current appearance.
    private let colour: CGColor

    /// A rim `width` thick in `colour`, its outside corners `radius`, on the leading side for `leftToRight`.
    package init(leftToRight: Bool, radius: CGFloat, width: CGFloat, colour: CGColor) {
        self.leftToRight = leftToRight
        self.radius = radius
        self.width = width
        self.colour = colour
    }

    /// The rim's centre line: from the shared edge along the top, outside corners and bottom, then back up the shared edge.
    private func path(in pane: CGRect) -> CGPath {
        let inset = pane.insetBy(dx: width / 2, dy: width / 2)
        let (shared, leading) = leftToRight ? (inset.maxX, inset.minX) : (inset.minX, inset.maxX)
        let corner = max(radius - width / 2, 0)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: shared, y: inset.minY))
        path.addArc(tangent1End: CGPoint(x: leading, y: inset.minY), tangent2End: CGPoint(x: leading, y: inset.maxY), radius: corner)
        path.addArc(tangent1End: CGPoint(x: leading, y: inset.maxY), tangent2End: CGPoint(x: shared, y: inset.maxY), radius: corner)
        path.addLine(to: CGPoint(x: shared, y: inset.maxY))
        path.closeSubpath()
        return path
    }

    /// Leaves the already drawn field exposed below the translucent rim.
    fileprivate func excludeFromWash(in pane: CGRect, context: CGContext) {
        context.addPath(path(in: pane))
        context.setLineWidth(width)
        context.replacePathWithStrokedPath()
        context.addRect(pane.insetBy(dx: -width, dy: -width))
        context.clip(using: .evenOdd)
    }

    /// Strokes the rim.
    fileprivate func draw(in pane: CGRect, context: CGContext) {
        context.addPath(path(in: pane))
        context.setStrokeColor(colour)
        context.setLineWidth(width)
        context.strokePath()
    }

    /// Gives the compositor the same stroke and the exclusion that keeps wash out from under it.
    package func configure(stroke: CAShapeLayer, exclusion: CAShapeLayer, in pane: CGRect) {
        let outline = path(in: pane)
        stroke.path = outline
        stroke.lineWidth = width
        stroke.strokeColor = colour
        stroke.fillColor = nil
        exclusion.frame = pane
        let outside = CGMutablePath()
        outside.addRect(pane.insetBy(dx: -width, dy: -width))
        outside.addPath(outline.copy(strokingWithWidth: width, lineCap: .butt, lineJoin: .miter, miterLimit: 10))
        exclusion.path = outside
        exclusion.fillRule = .evenOdd
    }
}

/// Supplies one common background renderer and, for a sidebar, the measured wash and rim.
package struct WindowFieldArtwork {
    /// Renders the window background in the supplied window-relative clip.
    fileprivate let background: @MainActor (CGContext, CGRect?) -> Void
    /// The foreground wash, absent for the window background itself.
    fileprivate let pane: WindowFieldPane?

    /// Supplies theme artwork for the whole window or an aligned sidebar.
    package init(background: @escaping @MainActor (CGContext, CGRect?) -> Void, pane: WindowFieldPane? = nil) {
        self.background = background
        self.pane = pane
    }
}

/// A static window field or list wash. Its host provides resolved artwork and owns window routing and display options.
open class WindowFieldSurface: NSView {
    /// Provides the latest palette and pane placement when AppKit requests a draw.
    package var artwork: (@MainActor () -> WindowFieldArtwork?)?
    /// The main window field is opaque and the sidebar uses the standard view contract.
    private let coversWholeField: Bool
    /// Settings retains bottom-left window coordinates.
    private let usesFlippedCoordinates: Bool
    /// Redraw count used by the static-field regression checks.
    package private(set) var drawCount = 0

    package func recordArtworkUpdate() { drawCount += 1 }

    /// Creates a static, nonanimated backing for the window or the list pane.
    package init(frame: CGRect = .zero, opaque: Bool, flipped: Bool = true) {
        coversWholeField = opaque
        usesFlippedCoordinates = flipped
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    /// Creates the flat, opaque Settings background using the same static drawing surface.
    package static func windowRoot(frame: CGRect, fill: @escaping (NSAppearance) -> NSColor) -> WindowFieldSurface {
        let surface = WindowFieldSurface(frame: frame, opaque: true, flipped: false)
        surface.artwork = { [weak surface] in
            guard let surface else { return nil }
            let colour = fill(surface.effectiveAppearance).cgColor
            let bounds = surface.bounds
            return WindowFieldArtwork { context, clip in
                context.setFillColor(colour)
                context.fill(clip ?? bounds)
            }
        }
        return surface
    }

    /// Surfaces are installed in code only.
    public required init?(coder: NSCoder) {
        nil
    }

    /// The main artwork uses top-left coordinates and Settings retains its native origin.
    override public var isFlipped: Bool { usesFlippedCoordinates }

    /// The whole-window field covers everything beneath its contents.
    override public var isOpaque: Bool { coversWholeField }

    /// The background and wash resolve their own colours.
    override public var allowsVibrancy: Bool { false }

    /// A new size redraws the same artwork without a layer animation.
    override public func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsDisplay = true
        }
    }

    /// The next draw supplies the new appearance.
    override public func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// A custom backing layer keeps the 1x scale unless told the screen's, which blurs the rim.
    override public func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = convertToBacking(NSSize(width: 1, height: 1)).width
        guard layer?.contentsScale != scale else { return }
        layer?.contentsScale = scale
        needsDisplay = true
    }

    /// The artwork must not crossfade or animate position or size.
    override public func makeBackingLayer() -> CALayer {
        let layer = CALayer()
        layer.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull()]
        return layer
    }

    /// Places the same background at the same window point in the field and the sidebar.
    override open func draw(_ dirtyRect: CGRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let artwork = artwork?() else {
            return
        }
        recordArtworkUpdate()
        guard let pane = artwork.pane else {
            artwork.background(context, dirtyRect)
            return
        }
        context.saveGState()
        defer { context.restoreGState() }
        context.translateBy(x: -pane.frame.minX, y: -pane.frame.minY)
        artwork.background(context, pane.frame)
        context.saveGState()
        pane.rim?.excludeFromWash(in: pane.frame, context: context)
        pane.paint(context, pane.frame, pane.clip)
        context.restoreGState()
        pane.rim?.draw(in: pane.frame, context: context)
    }
}
