internal import AppKit

/// A room's hash among `SlackGlyph`'s cases: Slack's channel icon, measured on 2x captures of the reference Slack's
/// Create menu (2026-12-05), where its 20-unit icon draws at 20 pt, and on 4x captures of its channel foreword, where the
/// same icon draws at 28 pt with 22.4 pt of ink. At its own size the ink is 16 x 16 pt of 1.5 pt strokes with round
/// ends: two posts leaning forward, crossed by two bars, each bar shifted along the posts' lean.
///
/// ```swift
/// item.image = SlackGlyph.hash.image(label: "")
/// ```
nonisolated extension SlackGlyph {
    /// The hash's ink.
    static let hashSize = CGSize(width: 16, height: 16)

    /// The hash, y growing down from the ink's top, every stroke on its centre: the posts from (7.05, 0.75) to
    /// (4.45, 15.25) and from (11.85, 0.75) to (9.25, 15.25); the bars from (1.75, 4.75) to (15.25, 4.75) and from
    /// (0.75, 11.75) to (14.25, 11.75).
    static func drawHash(_ context: CGContext) {
        let strokes: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 7.05, y: 0.75), CGPoint(x: 4.45, y: 15.25)),
            (CGPoint(x: 11.85, y: 0.75), CGPoint(x: 9.25, y: 15.25)),
            (CGPoint(x: 1.75, y: 4.75), CGPoint(x: 15.25, y: 4.75)),
            (CGPoint(x: 0.75, y: 11.75), CGPoint(x: 14.25, y: 11.75)),
        ]
        for (start, end) in strokes {
            context.move(to: start)
            context.addLine(to: end)
        }
        context.strokePath()
    }
}
