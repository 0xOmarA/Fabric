internal import AppKit

/// The header's ringing bell among `SlackGlyph`'s cases: Slack's "All new posts" (`notifications-all-new-posts`), which
/// its header draws while a channel notifies for every message, measured on Slack's 2x pixels in its 28 px header
/// button. Its ink is 17 x 17 pt of 1.5 pt strokes with round ends and joins: a bell whose straight sides rise into a
/// dome with a narrow round top and flare at the foot into a rim, the rim open over a round clapper, and a short arc
/// 1.5 pt clear of each shoulder.
///
/// ```swift
/// bell.image = SlackGlyph.ringingBell.image(label: "")
/// ```
nonisolated extension SlackGlyph {
    /// The ringing bell's ink.
    static let ringingBellSize = CGSize(width: 17, height: 17)

    /// The ringing bell, y growing down from the ink's top and mirrored about x 8.5. The outline runs from the rim's
    /// leading corner at (0.93, 14.25) to the clapper, a half circle of radius 2 under the rim's middle, on to the
    /// trailing corner, and round the bell: down each side from the dome's top at (8.5, 0.75) to the side at
    /// (3.5, 6.63), straight on to (3.2, 9.63), then out along the flare to (0.9, 12.63) and down to the corner. Each arc
    /// is a part of a circle of radius 6.77 about (7.5, 6.88), or its mirror image, from 183.8 to 218.5 degrees.
    static func drawRingingBell(_ context: CGContext) {
        let middle: CGFloat = 8.5
        let rim: CGFloat = 14.25
        func mirrored(_ point: CGPoint) -> CGPoint {
            CGPoint(x: 2 * middle - point.x, y: point.y)
        }
        let top = CGPoint(x: middle, y: 0.75)
        let domeControls = (CGPoint(x: 8, y: 0.75), CGPoint(x: 3.5, y: 4.875))
        let side = CGPoint(x: 3.5, y: 6.625)
        let foot = CGPoint(x: 3.2, y: 9.625)
        let flareControls = (CGPoint(x: 3.1, y: 10.625), CGPoint(x: 0.9, y: 11.375))
        let flare = CGPoint(x: 0.9, y: 12.625)
        let corner = CGPoint(x: 0.93, y: rim)
        let clapper: CGFloat = 2

        let outline = CGMutablePath()
        outline.move(to: corner)
        outline.addLine(to: CGPoint(x: middle - clapper, y: rim))
        outline.addArc(center: CGPoint(x: middle, y: rim), radius: clapper, startAngle: .pi, endAngle: 0, clockwise: true)
        outline.addLine(to: mirrored(corner))
        outline.addLine(to: mirrored(flare))
        outline.addCurve(to: mirrored(foot), control1: mirrored(flareControls.1), control2: mirrored(flareControls.0))
        outline.addLine(to: mirrored(side))
        outline.addCurve(to: top, control1: mirrored(domeControls.1), control2: mirrored(domeControls.0))
        outline.addCurve(to: side, control1: domeControls.0, control2: domeControls.1)
        outline.addLine(to: foot)
        outline.addCurve(to: flare, control1: flareControls.0, control2: flareControls.1)
        outline.closeSubpath()
        context.addPath(outline)

        let degrees = CGFloat.pi / 180
        let leading = CGMutablePath()
        leading.addArc(center: CGPoint(x: 7.5, y: 6.875), radius: 6.77, startAngle: 183.8 * degrees, endAngle: 218.5 * degrees, clockwise: false)
        let trailing = CGMutablePath()
        trailing.addArc(center: CGPoint(x: 9.5, y: 6.875), radius: 6.77, startAngle: 321.5 * degrees, endAngle: 356.2 * degrees, clockwise: false)
        context.addPath(leading)
        context.addPath(trailing)
        context.strokePath()
    }
}
