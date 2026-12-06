package import AppKit

/// Slack's presence dot after a person's name in a suggestion list (the composer's @ list, Forward…'s recipients):
/// `online` filled, `away` a ring, in the colours a card's avatar marks use, set off from the name.
///
/// ```swift
/// title.append(PresenceDot.text(.online, after: font))
/// ```
@MainActor
package enum PresenceDot {
    /// The dot's diameter.
    static let side: CGFloat = 9
    /// The name to the dot.
    static let gap: CGFloat = 10

    /// The dot with its gap, as text to append after a name set in `font`, centred on the name's capitals.
    package static func text(_ mark: PresenceMark, after font: NSFont) -> NSAttributedString {
        let dot = NSTextAttachment()
        dot.image = image(mark)
        dot.bounds = CGRect(x: 0, y: ((font.capHeight - side) / 2).rounded(), width: gap + side, height: side)
        return NSAttributedString(attachment: dot)
    }

    /// The dot after its gap.
    private static func image(_ mark: PresenceMark) -> NSImage {
        let side = side
        let gap = gap
        let ink = FabricColor.color(mark == .online ? .presenceOnline : .presenceAway)
        return NSImage(size: CGSize(width: gap + side, height: side), flipped: false) { _ in
            let dot = CGRect(x: gap, y: 0, width: side, height: side)
            if mark == .online {
                ink.setFill()
                NSBezierPath(ovalIn: dot).fill()
            } else {
                let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 1, dy: 1))
                ring.lineWidth = 2
                ink.setStroke()
                ring.stroke()
            }
            return true
        }
    }
}
