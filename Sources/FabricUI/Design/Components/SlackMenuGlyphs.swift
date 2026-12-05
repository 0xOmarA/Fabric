package import AppKit

/// The menu glyph among `SlackGlyph`'s cases, measured on Slack's own 20-unit icon: the check a menu card shows before
/// its chosen option, which Slack draws at 0.8 in a 16 px box. The ink's size is in those units, and
/// `SlackGlyph.image(scale:label:)` draws it at Slack's scale.
///
/// ```swift
/// let check = SlackGlyph.menuCheck.image(scale: SlackGlyph.menuCheckScale, label: "")
/// ```
nonisolated extension SlackGlyph {
    /// The scale Slack draws its 20-unit check at, in a menu card's 16 px box.
    package static let menuCheckScale: CGFloat = 0.8

    /// The check's ink.
    static let menuCheckSize = CGSize(width: 15, height: 13)

    /// The check in Slack's 20-unit space, its ink from (2.57, 3.47): a stroke of 1.5 with round ends and join from
    /// (3.32, 10.41) down to the corner at (7.07, 15.72) and up to (16.82, 4.22).
    static func drawMenuCheck(_ context: CGContext) {
        context.addLines(between: [CGPoint(x: 0.75, y: 6.94), CGPoint(x: 4.5, y: 12.25), CGPoint(x: 14.25, y: 0.75)])
        context.strokePath()
    }
}
