package import AppKit
package import FabricComponents

/// The app's names for geometry supplied by the component library.
nonisolated package enum Shapes {
    /// A rounded rectangle with circular corners.
    package static func roundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        ComponentShapes.roundedRect(rect, radius: radius)
    }

    /// A rounded rectangle with continuous corners.
    package static func continuousRoundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
        ComponentShapes.continuousRoundedRect(rect, radius: radius)
    }

    /// An ellipse inscribed in the rectangle.
    package static func ellipse(_ rect: CGRect) -> CGPath {
        ComponentShapes.ellipse(rect)
    }
}

/// The shared inside edge with the app's existing construction and placement API.
nonisolated package final class InsideEdgeLayer: ComponentInsideEdgeLayer {
    /// An empty, unanimated edge.
    override package init() { super.init() }

    /// The copy Core Animation makes for presentation.
    override package init(layer: Any) { super.init(layer: layer) }

    /// Edges are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Draws a continuous rounded border just inside the rectangle.
    package func place(in rect: CGRect, radius: CGFloat, width: CGFloat, colour: CGColor?) {
        placeEdge(in: rect, radius: radius, width: width, colour: colour)
    }

    /// Uses the supplied outline, inset by half the border's width.
    package func place(in rect: CGRect, width: CGFloat, colour: CGColor?, outline: (CGRect, CGFloat) -> CGPath) {
        placeEdge(in: rect, width: width, colour: colour, outline: outline)
    }
}

/// The shared focus metrics used by the app's components.
nonisolated package enum SlackFocus {
    /// The visible focus edge's width.
    package static let edge = ComponentSlackFocus.edge
    /// The halo outside the focus edge.
    package static let halo = ComponentSlackFocus.halo
    /// The opacity of the focus halo.
    package static let haloOpacity = ComponentSlackFocus.haloOpacity
}
/// The shared focus decoration with the app's existing construction and placement API.
nonisolated package final class FocusHaloLayer: ComponentFocusHaloLayer {
    /// A hidden, unanimated halo.
    override package init() { super.init() }

    /// The copy Core Animation makes for presentation.
    override package init(layer: Any) { super.init(layer: layer) }

    /// Halos are built in code.
    package required init?(coder: NSCoder) { nil }

    /// Places the halo just outside the control's edge.
    package func place(around rect: CGRect, radius: CGFloat, link: CGColor?, shown: Bool) {
        placeHalo(around: rect, radius: radius, link: link, shown: shown)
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
