package import AppKit
internal import SwiftUI

/// The paths the components draw, built through `CGMutablePath`'s value-transform methods, so no pointer-taking
/// `CGPath` initialiser is needed (strict memory safety).
nonisolated package enum Shapes {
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

/// One stop of a gradient the design system draws.
nonisolated package struct GradientStop: Sendable, Hashable {
    /// The colour, with its alpha.
    package let colour: SRGBValue
    /// The location, 0 to 1.
    package let location: CGFloat

    /// A stop.
    package init(_ colour: SRGBValue, at location: CGFloat) {
        self.colour = colour
        self.location = location
    }
}

/// Gradients drawn through `NSGradient` into a Core Graphics context, interpolating in sRGB as `CGGradient` does, with
/// no pointer-taking initialiser (strict memory safety).
@MainActor
package enum GradientDrawing {
    /// Draws a linear gradient from `start` to `end`, extended past both ends.
    package static func linear(_ stops: [GradientStop], from start: CGPoint, to end: CGPoint, in context: CGContext) {
        guard let gradient = gradient(stops) else {
            return
        }
        within(context) {
            gradient.draw(from: start, to: end, options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
        }
    }

    /// Draws a radial gradient from `centre` out to `radius`, not extended.
    package static func radial(_ stops: [GradientStop], centre: CGPoint, radius: CGFloat, in context: CGContext) {
        guard let gradient = gradient(stops) else {
            return
        }
        within(context) {
            gradient.draw(fromCenter: centre, radius: 0, toCenter: centre, radius: radius, options: [])
        }
    }

    /// The `NSGradient` of `stops` in sRGB: the themes' gradients have two to four stops; more fall back to even
    /// spacing.
    private static func gradient(_ stops: [GradientStop]) -> NSGradient? {
        let c = stops.map(\.colour.color), l = stops.map(\.location)
        switch stops.count {
        case 0: return nil
        case 1: return NSGradient(colorsAndLocations: (c[0], 0), (c[0], 1))
        case 2: return NSGradient(colorsAndLocations: (c[0], l[0]), (c[1], l[1]))
        case 3: return NSGradient(colorsAndLocations: (c[0], l[0]), (c[1], l[1]), (c[2], l[2]))
        case 4: return NSGradient(colorsAndLocations: (c[0], l[0]), (c[1], l[1]), (c[2], l[2]), (c[3], l[3]))
        default: return NSGradient(colors: c)
        }
    }

    /// Runs `draw` with `context` as the current AppKit context.
    private static func within(_ context: CGContext, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        draw()
        NSGraphicsContext.restoreGraphicsState()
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
/// edge.place(in: bounds, radius: 6, width: 1, colour: FabricColor.resolved(.controlEdge, in: appearance).color.cgColor)
/// ```
nonisolated package final class InsideEdgeLayer: CAShapeLayer {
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
    package required init?(coder: NSCoder) {
        nil
    }

    /// Strokes `width` inside `rect`'s rounded rectangle of `radius` (continuous corners) in `colour`; nothing when
    /// `colour` is nil or `width` is 0.
    package func place(in rect: CGRect, radius: CGFloat, width: CGFloat, colour: CGColor?) {
        place(in: rect, width: width, colour: colour) { inset, half in
            Shapes.continuousRoundedRect(inset, radius: max(0, radius - half))
        }
    }

    /// Strokes `width` inside the outline `outline` gives for a rectangle inset by half the width (the half width is
    /// its second argument, to shrink its radii by), in `colour`.
    package func place(in rect: CGRect, width: CGFloat, colour: CGColor?, outline: (CGRect, CGFloat) -> CGPath) {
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
nonisolated package enum SlackFocus {
    /// The focus edge's width.
    package static let edge: CGFloat = 1
    /// The halo's width outside the edge.
    package static let halo: CGFloat = 4
    /// The halo's opacity of `link`.
    package static let haloOpacity: CGFloat = 0.3
}

/// The halo of `SlackFocus` as a layer: a ring `SlackFocus.halo` wide just outside a rounded rectangle, drawn as a
/// shape (not a layer shadow), so offscreen captures draw it as the screen does. Its host keeps `masksToBounds` off.
nonisolated package final class FocusHaloLayer: CAShapeLayer {
    /// A hidden halo, never animated, drawn under its host's content.
    override package init() {
        super.init()
        fillRule = .evenOdd
        strokeColor = nil
        zPosition = -1
        isHidden = true
        actions = ["path": NSNull(), "fillColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "hidden": NSNull()]
    }

    /// The copy Core Animation makes for presentation.
    override package init(layer: Any) {
        super.init(layer: layer)
    }

    /// Halos are never decoded from archives.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows the ring around `rect`'s rounded rectangle of `radius` in `link` at the halo's opacity, or hides it.
    package func place(around rect: CGRect, radius: CGFloat, link: CGColor?, shown: Bool) {
        guard shown, let link else {
            isHidden = true
            return
        }
        isHidden = false
        let halo = SlackFocus.halo
        let outer = rect.insetBy(dx: -halo, dy: -halo)
        frame = outer
        let path = CGMutablePath()
        path.addPath(Shapes.roundedRect(CGRect(origin: .zero, size: outer.size), radius: radius + halo))
        path.addPath(Shapes.roundedRect(CGRect(x: halo, y: halo, width: rect.width, height: rect.height), radius: radius))
        self.path = path
        fillColor = link.copy(alpha: SlackFocus.haloOpacity)
    }
}
