package import AppKit

/// The menu glyphs among `SlackGlyph`'s cases, measured on Slack's own 20-unit icons: the list header's gear, which
/// Slack draws at full size in its 28 px header button, the check a menu card shows before its chosen option, which
/// Slack draws at 0.8 in a 16 px box, and the arrow a row with a submenu shows, which Slack draws at 0.75 in a 15 px
/// box. Each ink's size is in those units, and `SlackGlyph.image(scale:label:)` draws it at Slack's scale.
///
/// ```swift
/// let check = SlackGlyph.menuCheck.image(scale: SlackGlyph.menuCheckScale, label: "")
/// ```
nonisolated extension SlackGlyph {
    /// The scale Slack draws its 20-unit check at, in a menu card's 16 px box.
    package static let menuCheckScale: CGFloat = 0.8
    /// The scale Slack draws its 20-unit submenu arrow at, in a menu card's 15 px box.
    package static let submenuArrowScale: CGFloat = 0.75

    /// The check's ink.
    static let menuCheckSize = CGSize(width: 15, height: 13)
    /// The gear's ink.
    static let gearSize = CGSize(width: 18, height: 18)
    /// The submenu arrow's ink.
    static let submenuArrowSize = CGSize(width: 5.25, height: 9)

    /// The check in Slack's 20-unit space, its ink from (2.57, 3.47): a stroke of 1.5 with round ends and join from
    /// (3.32, 10.41) down to the corner at (7.07, 15.72) and up to (16.82, 4.22).
    static func drawMenuCheck(_ context: CGContext) {
        context.addLines(between: [CGPoint(x: 0.75, y: 6.94), CGPoint(x: 4.5, y: 12.25), CGPoint(x: 14.25, y: 0.75)])
        context.strokePath()
    }

    /// The submenu arrow in Slack's 20-unit space, its ink from (7.5, 5.5): a stroke of 1.5 with round ends and join
    /// from (8.25, 6.25) down to the point at (12, 10) and back to (8.25, 13.75).
    static func drawSubmenuArrow(_ context: CGContext) {
        context.addLines(between: [CGPoint(x: 0.75, y: 0.75), CGPoint(x: 4.5, y: 4.5), CGPoint(x: 0.75, y: 8.25)])
        context.strokePath()
    }

    /// The gear in Slack's 20-unit space round (10, 10), its ink from 1, every stroke 1.5 on its centre: eight teeth, one
    /// on each axis and one between, each tip an arc 8.25 out across the 14 degrees about its middle, each flank straight
    /// down to 6.05 out 18 degrees from that middle, each valley an arc at 6.05 to the next flank; inside, a ring of 2.75.
    static func drawGear(_ context: CGContext) {
        let centre = CGPoint(x: 9, y: 9)
        let degree = CGFloat.pi / 180
        let path = CGMutablePath()
        for middle in stride(from: CGFloat(0), to: 360, by: 45) {
            path.addArc(center: centre, radius: 8.25, startAngle: (middle - 7) * degree, endAngle: (middle + 7) * degree, clockwise: false)
            path.addArc(center: centre, radius: 6.05, startAngle: (middle + 18) * degree, endAngle: (middle + 27) * degree, clockwise: false)
        }
        path.closeSubpath()
        path.addEllipse(in: CGRect(x: centre.x - 2.75, y: centre.y - 2.75, width: 5.5, height: 5.5))
        context.addPath(path)
        context.strokePath()
    }
}
