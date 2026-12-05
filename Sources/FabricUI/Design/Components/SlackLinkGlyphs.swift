internal import AppKit

/// The icons of the links at the top of the Home list among `SlackGlyph`'s cases, Slack's Threads, Drafts & sent and
/// Directories, measured on the reference Slack's 8x capture of its sidebar (2026-12-05). Slack draws them as its
/// 20-unit icons at 0.8, in a 16 px box 8 px inside the link's pill, each stroke 1.5 units (1.2 pt) with round ends and
/// joins. Each ink's size is the whole 20-unit square, so the box lands where Slack's does and the ink keeps its place
/// in it; `SlackGlyph.image(scale:label:)` at `sectionIconScale` draws one at Slack's size.
///
/// ```swift
/// icon.image = SlackGlyph.threadsLink.image(scale: SlackGlyph.sectionIconScale, label: "")
/// ```
nonisolated extension SlackGlyph {
    /// The square each link icon is drawn into, in Slack's units.
    static let linkSize = CGSize(width: 20, height: 20)

    /// Threads: a bubble, a circle of 7.75 round the square's middle whose quarter at the bottom trailing side gives way
    /// to a corner at (17.75, 17.75), the circle meeting the corner's sides at 30 and 60 degrees (angles clockwise from
    /// the trailing side, as y grows down); inside it two lines, the upper from 6.75 to 13.25 at 8.25 and the lower
    /// from 6.75 to 11.25 at 11.75.
    static func drawThreadsLink(_ context: CGContext) {
        let centre = CGPoint(x: 10, y: 10)
        let radius: CGFloat = 7.75
        let radians = { (degrees: CGFloat) in degrees * .pi / 180 }
        let bubble = CGMutablePath()
        bubble.move(to: CGPoint(x: centre.x + radius * cos(radians(60)), y: centre.y + radius * sin(radians(60))))
        bubble.addArc(center: centre, radius: radius, startAngle: radians(60), endAngle: radians(30), clockwise: false)
        bubble.addLine(to: CGPoint(x: 17.75, y: 17.75))
        bubble.closeSubpath()
        context.addPath(bubble)
        context.addLines(between: [CGPoint(x: 6.75, y: 8.25), CGPoint(x: 13.25, y: 8.25)])
        context.addLines(between: [CGPoint(x: 6.75, y: 11.75), CGPoint(x: 11.25, y: 11.75)])
        context.strokePath()
    }

    /// Drafts & sent: a paper plane pointing to the trailing side, its back at 2.25 from (2.25, 2.3) to (2.25, 17.7)
    /// with a notch of 0.7 at its middle, its point at (17.85, 10); and its fold, filled, from the notch to a round end
    /// at 10.35, 1.92 thick at the back and 1.46 at the end, as Slack's narrows.
    static func drawDraftsLink(_ context: CGContext) {
        let outline = CGMutablePath()
        outline.addLines(between: [
            CGPoint(x: 2.25, y: 2.3), CGPoint(x: 17.85, y: 10), CGPoint(x: 2.25, y: 17.7), CGPoint(x: 2.25, y: 11.4), CGPoint(x: 2.95, y: 10),
            CGPoint(x: 2.25, y: 8.6),
        ])
        outline.closeSubpath()
        context.addPath(outline)
        context.strokePath()
        let fold = CGMutablePath()
        fold.move(to: CGPoint(x: 2.95, y: 10 - 0.96))
        fold.addLine(to: CGPoint(x: 10.35, y: 10 - 0.73))
        fold.addArc(center: CGPoint(x: 10.35, y: 10), radius: 0.73, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        fold.addLine(to: CGPoint(x: 2.95, y: 10 + 0.96))
        fold.closeSubpath()
        context.addPath(fold)
        context.fillPath()
    }

    /// Directories: a contact book, its cover from 2.25 to 17.75 down and to 16.75 across, corners of 2 on the trailing
    /// side and 1.25 on the leading one, open on the leading side between short ends that reach 3.75; three binding
    /// marks from 2.15 to 4.25 at 6.75, 10 and 13.25; and a person, a head 3.44 wide and 3.64 high round (10.5, 8.07)
    /// over shoulders whose top is half an ellipse 6.5 wide and 4.38 high round (10.5, 13), on a base at 13.75 with
    /// corners of 0.75.
    static func drawDirectoriesLink(_ context: CGContext) {
        let book = CGMutablePath()
        book.move(to: CGPoint(x: 3.75, y: 3.75))
        book.addLine(to: CGPoint(x: 3.75, y: 3.5))
        book.addArc(tangent1End: CGPoint(x: 3.75, y: 2.25), tangent2End: CGPoint(x: 5, y: 2.25), radius: 1.25)
        book.addArc(tangent1End: CGPoint(x: 16.75, y: 2.25), tangent2End: CGPoint(x: 16.75, y: 4.25), radius: 2)
        book.addArc(tangent1End: CGPoint(x: 16.75, y: 17.75), tangent2End: CGPoint(x: 14.75, y: 17.75), radius: 2)
        book.addArc(tangent1End: CGPoint(x: 3.75, y: 17.75), tangent2End: CGPoint(x: 3.75, y: 16.5), radius: 1.25)
        book.addLine(to: CGPoint(x: 3.75, y: 16.25))
        for y in [6.75, 10, 13.25] as [CGFloat] {
            book.move(to: CGPoint(x: 2.15, y: y))
            book.addLine(to: CGPoint(x: 4.25, y: y))
        }
        book.addRoundedRect(in: CGRect(x: 8.78, y: 6.25, width: 3.44, height: 3.64), cornerWidth: 1.72, cornerHeight: 1.72)
        let shoulders = CGMutablePath()
        shoulders.move(to: CGPoint(x: 7.25, y: 13))
        shoulders.addArc(
            center: .zero, radius: 1, startAngle: .pi, endAngle: 2 * .pi, clockwise: false,
            transform: CGAffineTransform(translationX: 10.5, y: 13).scaledBy(x: 3.25, y: 2.19))
        shoulders.addArc(tangent1End: CGPoint(x: 13.75, y: 13.75), tangent2End: CGPoint(x: 13, y: 13.75), radius: 0.75)
        shoulders.addArc(tangent1End: CGPoint(x: 7.25, y: 13.75), tangent2End: CGPoint(x: 7.25, y: 13), radius: 0.75)
        shoulders.closeSubpath()
        book.addPath(shoulders)
        context.addPath(book)
        context.strokePath()
    }
}
