package import AppKit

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
