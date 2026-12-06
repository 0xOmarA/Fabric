package import AppKit

/// The sidebar's section icons and section buttons among `SlackGlyph`'s cases, measured on Slack's own 20-unit icons:
/// the Channels, direct messages and Starred headings' icons, which Slack draws at 0.8 (a 16 px icon), and the + and
/// More actions buttons' glyphs, which it draws at 0.75 (a 15 px one). Each ink's size is in those units, and
/// `SlackGlyph.image(scale:label:)` draws it at Slack's scale.
///
/// ```swift
/// icon.image = SlackGlyph.channelSection.image(scale: SlackGlyph.sectionIconScale, label: "")
/// ```
nonisolated extension SlackGlyph {
    /// The scale Slack draws a 20-unit section icon at, in its 16 px box.
    package static let sectionIconScale: CGFloat = 0.8
    /// The scale Slack draws a section button's 20-unit glyph at, in its 15 px box.
    package static let sectionButtonScale: CGFloat = 0.75

    /// The Channels icon's ink.
    static let channelSectionSize = CGSize(width: 16.5, height: 16.5)
    /// The direct messages icon's ink.
    static let directMessagesSectionSize = CGSize(width: 17, height: 17)
    /// The star's ink.
    static let starSectionSize = CGSize(width: 17.15, height: 16.55)
    /// The +'s ink.
    static let plusSize = CGSize(width: 15, height: 15)
    /// The Add rooms tile's +'s canvas, centred on the tile.
    static let addPlusSize = CGSize(width: 20, height: 20)
    /// The More actions dots' ink.
    static let verticalEllipsisSize = CGSize(width: 3.5, height: 16)
    /// The find field glyph's square, in points: the glyph is drawn into the whole square, so its image lands on whole
    /// points and draws pixel for pixel.
    static let findFieldSize = CGSize(width: 16, height: 16)

    /// The Channels icon in Slack's 20-unit space, its ink from 1.75: a 15-unit square on its stroke's centre from 2.5
    /// with corners of 3, round a hash whose bars run level at 8.03 and 12.28 and whose posts lean 0.17 forward for
    /// every unit down, each stroke 1.5 with round ends.
    static func drawChannelSection(_ context: CGContext) {
        context.translateBy(x: -1.75, y: -1.75)
        let square = CGMutablePath()
        square.addRoundedRect(in: CGRect(x: 2.5, y: 2.5, width: 15, height: 15), cornerWidth: 3, cornerHeight: 3)
        context.addPath(square)
        let strokes: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 6.2, y: 8.03), CGPoint(x: 14.41, y: 8.03)), (CGPoint(x: 5.59, y: 12.28), CGPoint(x: 13.8, y: 12.28)),
            (CGPoint(x: 9.39, y: 5.59), CGPoint(x: 7.87, y: 14.4)), (CGPoint(x: 12.28, y: 5.6), CGPoint(x: 10.76, y: 14.4)),
        ]
        for (from, to) in strokes {
            context.move(to: from)
            context.addLine(to: to)
        }
        context.strokePath()
    }

    /// The direct messages icon in Slack's 20-unit space, its ink from 1.5, every stroke 1.5 on its centre: the back
    /// bubble a circle of 5.5 round (12.25, 7.75) from 195.6 degrees over the top to 26.9, where its tail runs down to a
    /// corner at (17.75, 13.25) and back to the circle at 63 degrees, ending at 71.45 with a round end; the front bubble a
    /// closed circle of 4.25 round (6.5, 13.5) whose bottom leading eighth gives way to a tail cornered at (2.25, 17.75).
    /// Angles run clockwise from the trailing side, as y grows down.
    static func drawDirectMessagesSection(_ context: CGContext) {
        context.translateBy(x: -1.5, y: -1.5)
        let radians = { (degrees: CGFloat) in degrees * .pi / 180 }
        let back = CGPoint(x: 12.25, y: 7.75)
        let onBack = { (degrees: CGFloat) in CGPoint(x: back.x + 5.5 * cos(radians(degrees)), y: back.y + 5.5 * sin(radians(degrees))) }
        let path = CGMutablePath()
        path.move(to: onBack(195.6))
        path.addArc(center: back, radius: 5.5, startAngle: radians(195.6), endAngle: radians(26.9), clockwise: false)
        path.addLine(to: CGPoint(x: 17.75, y: 13.25))
        path.addLine(to: onBack(63))
        path.addArc(center: back, radius: 5.5, startAngle: radians(63), endAngle: radians(71.45), clockwise: false)
        let front = CGPoint(x: 6.5, y: 13.5)
        path.move(to: CGPoint(x: front.x + 4.25 * cos(radians(117)), y: front.y + 4.25 * sin(radians(117))))
        path.addArc(center: front, radius: 4.25, startAngle: radians(117), endAngle: radians(153), clockwise: true)
        path.addLine(to: CGPoint(x: 2.25, y: 17.75))
        path.closeSubpath()
        context.addPath(path)
        context.strokePath()
    }

    /// The star in Slack's 20-unit space, its ink from (1.4, 1.7): a regular five-point star round (9.99, 10.6) on its
    /// stroke's centre, tips 12.2 out and valleys 4.2, each tip rounded by an arc of 1.5 and each valley by one of 0.5,
    /// which keeps its outline within a fraction of a unit of Slack's rounder star.
    static func drawStarSection(_ context: CGContext) {
        context.translateBy(x: -1.4, y: -1.7)
        let centre = CGPoint(x: 9.99, y: 10.6)
        let corners = (0..<10).map { index -> CGPoint in
            let angle = (-90 + CGFloat(index) * 36) * .pi / 180
            let radius: CGFloat = index.isMultiple(of: 2) ? 12.2 : 4.2
            return CGPoint(x: centre.x + radius * cos(angle), y: centre.y + radius * sin(angle))
        }
        let path = CGMutablePath()
        path.move(to: CGPoint(x: (corners[9].x + corners[0].x) / 2, y: (corners[9].y + corners[0].y) / 2))
        for index in corners.indices {
            path.addArc(tangent1End: corners[index], tangent2End: corners[(index + 1) % corners.count], radius: index.isMultiple(of: 2) ? 1.5 : 0.5)
        }
        path.closeSubpath()
        context.addPath(path)
        context.strokePath()
    }

    /// The +: a level and an upright stroke of 1.5 with round ends crossing at the middle, each 15 units end to end.
    static func drawPlus(_ context: CGContext) {
        let half = stroke / 2
        context.addLines(between: [CGPoint(x: 7.5, y: half), CGPoint(x: 7.5, y: 15 - half)])
        context.addLines(between: [CGPoint(x: half, y: 7.5), CGPoint(x: 15 - half, y: 7.5)])
        context.strokePath()
    }

    /// The Add rooms tile's +, measured in points on the reference Slack's 4x capture of its Add channels row
    /// (2026-12-05): a level and an upright stroke of 1.5 with round ends crossing at the middle, each 8.4 end to end.
    static func drawAddPlus(_ context: CGContext) {
        let half = stroke / 2
        let side = addPlusSize.width
        context.addLines(between: [CGPoint(x: side / 2, y: half), CGPoint(x: side / 2, y: side - half)])
        context.addLines(between: [CGPoint(x: half, y: side / 2), CGPoint(x: side - half, y: side / 2)])
        context.strokePath()
    }

    /// The find field's glyph, measured in points on the reference Slack's 2x capture (2026-12-05) in the 16 pt square
    /// its field keeps for it: four lines 3 pt apart, their centres from 3.375 down and their ink from 1.25 across to
    /// 12.375, 6.625, 5.5 and 6.625; and a magnifier, a ring of 2.75 round (10.75, 9.625) with a handle to (14.5, 13.5);
    /// every stroke 1.25 pt with round ends.
    static func drawFindField(_ context: CGContext) {
        let stroke: CGFloat = 1.25
        let cap = stroke / 2
        context.setLineWidth(stroke)
        for (y, end) in [(3.375, 12.375), (6.375, 6.625), (9.375, 5.5), (12.375, 6.625)] as [(CGFloat, CGFloat)] {
            context.addLines(between: [CGPoint(x: 1.25 + cap, y: y), CGPoint(x: end - cap, y: y)])
        }
        context.strokePath()
        let centre = CGPoint(x: 10.75, y: 9.625)
        let radius: CGFloat = 2.75
        context.addEllipse(in: CGRect(x: centre.x - radius, y: centre.y - radius, width: 2 * radius, height: 2 * radius))
        let reach = radius / 2.squareRoot()
        context.addLines(between: [CGPoint(x: centre.x + reach, y: centre.y + reach), CGPoint(x: 14.5, y: 13.5)])
        context.strokePath()
    }

    /// The More actions dots: three of 3.5 units across, their centres 6.25 apart.
    static func drawVerticalEllipsis(_ context: CGContext) {
        for top in [0, 6.25, 12.5] as [CGFloat] {
            context.addEllipse(in: CGRect(x: 0, y: top, width: 3.5, height: 3.5))
        }
        context.fillPath()
    }
}
