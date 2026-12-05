internal import AppKit

/// The list header's New Message glyph among `SlackGlyph`'s cases: Slack's compose icon, which its sidebar header draws
/// at full size in its 28 px New message button, measured on a 16x render of the reference Slack's button (2026-12-05).
/// Its ink is 17 x 17 pt of 1.5 pt strokes with round ends and joins: a square with round corners, open at its top
/// trailing corner, and an outlined pencil lying on the diagonal through that opening, its round end out past the
/// corner and its point inside the square.
///
/// ```swift
/// newMessage.image = SlackGlyph.compose.image(label: "")
/// ```
nonisolated extension SlackGlyph {
    /// The compose glyph's ink.
    static let composeSize = CGSize(width: 17, height: 17)

    /// The compose glyph, y growing down from the ink's top, every stroke on its centre. The square runs from 0.75 to
    /// 15.25 across and 1.75 to 16.25 down with 3 pt corners: from (8.25, 1.75) on its top, round its leading corners
    /// and along the bottom, up its trailing side to (15.25, 8.75). The pencil lies on the diagonal x + y = 17, its sides
    /// 1.75 either side of it: a half circle about (14.5, 2.5) closes its end, a band crosses it about (13.5, 3.5), and
    /// its sides run straight down to (7.75, 9.25) on the diagonal, where two short edges meet in its point at
    /// (5.75, 11.25).
    static func drawCompose(_ context: CGContext) {
        let square = CGRect(x: stroke / 2, y: 1.75, width: 14.5, height: 14.5)
        let corner: CGFloat = 3
        let box = CGMutablePath()
        box.move(to: CGPoint(x: 8.25, y: square.minY))
        box.addArc(tangent1End: CGPoint(x: square.minX, y: square.minY), tangent2End: CGPoint(x: square.minX, y: square.maxY), radius: corner)
        box.addArc(tangent1End: CGPoint(x: square.minX, y: square.maxY), tangent2End: CGPoint(x: square.maxX, y: square.maxY), radius: corner)
        box.addArc(tangent1End: CGPoint(x: square.maxX, y: square.maxY), tangent2End: CGPoint(x: square.maxX, y: square.minY), radius: corner)
        box.addLine(to: CGPoint(x: square.maxX, y: 8.75))
        context.addPath(box)

        // Each side's offset from the diagonal along x and along y.
        let side: CGFloat = 1.75
        let offset = side / 2.squareRoot()
        let end = CGPoint(x: 14.5, y: 2.5)
        let band = CGPoint(x: 13.5, y: 3.5)
        let shoulder = CGPoint(x: 7.75, y: 9.25)
        let point = CGPoint(x: 5.75, y: 11.25)
        let pencil = CGMutablePath()
        pencil.move(to: CGPoint(x: shoulder.x - offset, y: shoulder.y - offset))
        pencil.addLine(to: CGPoint(x: end.x - offset, y: end.y - offset))
        pencil.addArc(center: end, radius: side, startAngle: -3 * .pi / 4, endAngle: .pi / 4, clockwise: false)
        pencil.addLine(to: CGPoint(x: shoulder.x + offset, y: shoulder.y + offset))
        pencil.addLine(to: point)
        pencil.closeSubpath()
        pencil.move(to: CGPoint(x: band.x - offset, y: band.y - offset))
        pencil.addLine(to: CGPoint(x: band.x + offset, y: band.y + offset))
        context.addPath(pencil)
        context.strokePath()
    }
}
