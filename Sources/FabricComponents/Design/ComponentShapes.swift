public import AppKit
internal import SwiftUI

/// The paths the components draw, built through `CGMutablePath`'s value-transform methods, so no pointer-taking
/// `CGPath` initialiser is needed (strict memory safety).
nonisolated package enum ComponentShapes {
    /// A rounded rectangle with circular corners of `radius` (continuous corners come from the layers).
    package static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let clamped = max(0, min(radius, min(rect.width, rect.height) / 2))
        path.addRoundedRect(in: rect, cornerWidth: clamped, cornerHeight: clamped)
        return path
    }

    /// A rounded rectangle with continuous corners of `radius`, the curve a layer's `cornerCurve = .continuous` draws,
    /// so an edge stroked along it stays concentric with the layer's own rounded fill.
    package static func continuousRoundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let clamped = max(0, min(radius, min(rect.width, rect.height) / 2))
        return RoundedRectangle(cornerRadius: clamped, style: .continuous).path(in: rect).cgPath
    }

    /// An ellipse inscribed in `rect`.
    package static func ellipse(_ rect: CGRect) -> CGPath {
        let path = CGMutablePath()
        path.addEllipse(in: rect)
        return path
    }
}

/// An edge drawn wholly inside a rounded rectangle: a stroke of `width` along the outline inset by half the width, so
/// the edge is one even line all the way round, as wide along the sides as around the corners (G21).
///
/// A layer's own `borderWidth` is not used for 1 pt edges: `cacheDisplay(in:to:)` draws a layer border centred on the
/// layer's bounds and clips its outer half along the straight sides, while the corner arcs keep their full width, so
/// every render showed a notch where each corner meets a side. A shape layer stroking an inset path draws the same
/// edge on screen and offscreen.
///
/// ```swift
/// edge.place(in: bounds, radius: 6, width: 1, colour: colour.cgColor)
/// ```
nonisolated open class ComponentInsideEdgeLayer: CAShapeLayer {
    /// An edge with no outline yet, never animated, drawn above its siblings.
    override package init() {
        super.init()
        fillColor = nil
        zPosition = 1
        actions = ["path": NSNull(), "strokeColor": NSNull(), "lineWidth": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    }

    /// The copy Core Animation makes for presentation.
    override package init(layer: Any) {
        super.init(layer: layer)
    }

    /// Edges are never decoded from archives.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Strokes `width` inside `rect`'s rounded rectangle of `radius` (continuous corners) in `colour`; nothing when
    /// `colour` is nil or `width` is 0.
    package func placeEdge(in rect: CGRect, radius: CGFloat, width: CGFloat, colour: CGColor?) {
        placeEdge(in: rect, width: width, colour: colour) { inset, half in
            ComponentShapes.continuousRoundedRect(inset, radius: max(0, radius - half))
        }
    }

    /// Strokes `width` inside the outline `outline` gives for a rectangle inset by half the width (the half width is
    /// its second argument, to shrink its radii by), in `colour`.
    package func placeEdge(in rect: CGRect, width: CGFloat, colour: CGColor?, outline: (CGRect, CGFloat) -> CGPath) {
        guard let colour, width > 0 else {
            isHidden = true
            return
        }
        isHidden = false
        frame = rect
        let half = width / 2
        path = outline(CGRect(origin: .zero, size: rect.size).insetBy(dx: half, dy: half), half)
        lineWidth = width
        strokeColor = colour
    }
}

/// Slack's focus look for its own controls (a focused select, field or people box, `preferences/026`'s Font select,
/// `gallery-2026-11/03…/02-create-channel/02`'s Name field): a 1 pt `link` edge and, outside it, a 4 pt halo of `link`
/// at 30% (#B7D0E4 over white). Fabric's own controls draw it; system controls keep the system ring.
nonisolated package enum ComponentSlackFocus {
    /// The focus edge's width.
    package static let edge: CGFloat = 1
    /// The halo's width outside the edge.
    package static let halo: CGFloat = 4
    /// The halo's opacity of `link`.
    package static let haloOpacity: CGFloat = 0.3
}

/// The halo of `ComponentSlackFocus` as a layer: a ring `ComponentSlackFocus.halo` wide just outside a rounded rectangle, drawn as a
/// shape (not a layer shadow), so offscreen captures draw it as the screen does. Its host keeps `masksToBounds` off.
nonisolated open class ComponentFocusHaloLayer: CAShapeLayer {
    /// The solid band between the rectangle and the halo, for a halo placed with a ring.
    private let ringLayer = CAShapeLayer()

    /// A hidden halo, never animated, drawn under its host's content.
    override package init() {
        super.init()
        fillRule = .evenOdd
        strokeColor = nil
        zPosition = -1
        isHidden = true
        actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
        ringLayer.fillRule = .evenOdd
        ringLayer.strokeColor = nil
        ringLayer.isHidden = true
        ringLayer.actions = actions
        addSublayer(ringLayer)
    }

    /// The copy Core Animation makes for presentation.
    override package init(layer: Any) {
        super.init(layer: layer)
    }

    /// Halos are never decoded from archives.
    public required init?(coder: NSCoder) {
        nil
    }

    /// Shows the halo around `rect`, past a solid `ring` of `link` where one is given, or hides it.
    package func placeHalo(around rect: CGRect, radius: CGFloat, link: CGColor?, shown: Bool, ring: CGFloat = 0) {
        guard shown, let link else {
            isHidden = true
            return
        }
        isHidden = false
        let reach = ComponentSlackFocus.halo + ring
        let outer = rect.insetBy(dx: -reach, dy: -reach)
        frame = outer
        let inner = CGRect(x: reach, y: reach, width: rect.width, height: rect.height)
        let path = CGMutablePath()
        path.addPath(ComponentShapes.roundedRect(CGRect(origin: .zero, size: outer.size), radius: radius + reach))
        path.addPath(ComponentShapes.roundedRect(inner, radius: radius))
        self.path = path
        fillColor = link.copy(alpha: ComponentSlackFocus.haloOpacity)
        ringLayer.isHidden = ring <= 0
        guard ring > 0 else { return }
        ringLayer.frame = CGRect(origin: .zero, size: outer.size)
        let band = CGMutablePath()
        band.addPath(ComponentShapes.roundedRect(inner.insetBy(dx: -ring, dy: -ring), radius: radius + ring))
        band.addPath(ComponentShapes.roundedRect(inner, radius: radius))
        ringLayer.path = band
        ringLayer.fillColor = link
    }
}
