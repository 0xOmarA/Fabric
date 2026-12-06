package import AppKit

/// Slack's default avatar (DESIGN.md C28, [D35]): a plain person, a round head over rounded shoulders, in the figure
/// colour of one of Slack's 26 pairs on a square of its background colour, clipped to the avatar's radius. Drawn here
/// as a vector, so it is the same at every size; Slack's own pictures are never bundled.
///
/// The figure was measured on Slack's 512 px `ava_0001`, `ava_0008` and `ava_0019` (the three draw the same figure)
/// and fits each row of them within 0.2 px: the head is a circle, the shoulders two cubic curves meeting at the top,
/// running straight down from 3 px above the bottom edge.
///
/// ```swift
/// let picture = DefaultAvatarRenderer.image(DefaultAvatarPalette.pair(for: "@ava:example.org"), side: 36)
/// ```
nonisolated package enum DefaultAvatarRenderer {
    /// The figure's measurements on Slack's 512-unit square, y growing down.
    package enum Figure {
        /// The square the measurements are in.
        package static let unit: CGFloat = 512
        /// The head's centre.
        package static let headCentre = CGPoint(x: 256, y: 199.1)
        /// The head's radius.
        package static let headRadius: CGFloat = 113.8
        /// The shoulders' top, on the centre line.
        package static let shoulderTop: CGFloat = 340
        /// The shoulders' half width where they run straight down.
        package static let shoulderHalfWidth: CGFloat = 241.75
        /// Where the shoulders' curve ends and the sides run straight down.
        package static let shoulderBottom: CGFloat = 509
        /// The first control point's distance out from the centre line, level with the top.
        package static let topControl: CGFloat = 175
        /// The second control point's depth below the top, at the full half width.
        package static let sideControl: CGFloat = 108
    }

    /// The figure's outline in `rect` (y up, as Core Graphics draws), the head and the shoulders as two closed
    /// subpaths; the shoulders run past the bottom edge, which the tile clips.
    package static func figure(in rect: CGRect) -> CGPath {
        let scale = rect.width / Figure.unit
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * scale, y: rect.maxY - y * scale)
        }
        let path = CGMutablePath()
        let radius = Figure.headRadius * scale
        let head = point(Figure.headCentre.x, Figure.headCentre.y)
        path.addEllipse(in: CGRect(x: head.x - radius, y: head.y - radius, width: 2 * radius, height: 2 * radius))
        let centre = Figure.unit / 2
        let left = centre - Figure.shoulderHalfWidth
        let right = centre + Figure.shoulderHalfWidth
        let below = Figure.unit + 8
        path.move(to: point(left, below))
        path.addLine(to: point(left, Figure.shoulderBottom))
        path.addCurve(
            to: point(centre, Figure.shoulderTop), control1: point(left, Figure.shoulderTop + Figure.sideControl),
            control2: point(centre - Figure.topControl, Figure.shoulderTop))
        path.addCurve(
            to: point(right, Figure.shoulderBottom), control1: point(centre + Figure.topControl, Figure.shoulderTop),
            control2: point(right, Figure.shoulderTop + Figure.sideControl))
        path.addLine(to: point(right, below))
        path.closeSubpath()
        return path
    }

    /// The default avatar of `pair` at `side`, as an image. AppKit may run the image's drawing on any thread (Core
    /// Animation draws layer contents on its commit thread), so the drawing closure is not tied to the main actor.
    @MainActor
    package static func image(_ pair: DefaultAvatarPalette.Pair, side: CGFloat, radius: CGFloat? = nil) -> NSImage {
        NSImage(size: CGSize(width: side, height: side), flipped: false) { @Sendable rect in
            guard let context = NSGraphicsContext.current?.cgContext else {
                return false
            }
            draw(pair, in: rect, context: context, radius: radius)
            return true
        }
    }

    /// Draws the default avatar of `pair` into `rect` of `context` (y up), clipped to `radius`, else C28's for its side.
    package static func draw(_ pair: DefaultAvatarPalette.Pair, in rect: CGRect, context: CGContext, radius: CGFloat? = nil) {
        context.saveGState()
        let radius = radius ?? PersonPictureTokens.radius(side: rect.width)
        let clip = CGMutablePath()
        clip.addRoundedRect(in: rect, cornerWidth: radius, cornerHeight: radius)
        context.addPath(clip)
        context.clip()
        context.setFillColor(ink(pair.background))
        context.fill(rect)
        context.addPath(figure(in: rect))
        context.setFillColor(ink(pair.figure))
        context.fillPath()
        context.restoreGState()
    }

    /// Resolves a measured RGB value in the sRGB colour space.
    private static func ink(_ hex: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1)
    }
}
