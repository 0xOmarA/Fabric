package import AppKit

/// What Slack's dark hover card says (DESIGN.md C49, `message-actions/062`, `066`, `010`): over a reaction pill, the
/// emoji large on a white tile and who reacted with it; over the Add Reaction pill, its tip.
nonisolated package enum MessageHoverCardContent: Sendable, Equatable {
    /// A reaction: `emoji` on the tile, then `sentence` ("Ava Chen, Ben Ortiz and 3 others reacted with Party Popper"),
    /// its leading `names` in `hoverCardText` and the rest in `hoverCardSecondaryText`, and `note` under it (how the
    /// account's own reaction is taken back, or that it cannot be here).
    case reaction(emoji: String, sentence: String, names: String?, note: String?)
    /// A control's tip, in `hoverCardText`.
    case tip(String)

    /// Everything the card says, in reading order, one line each: the tooltip's words.
    package var words: String {
        switch self {
        case .reaction(_, let text, _, .some(let second)): text + "\n" + second
        case .reaction(_, let text, _, .none): text
        case .tip(let text): text
        }
    }
}

/// The card's drawing: Slack's near-black rounded panel (`hoverCardFill`, a hairline `hoverCardEdge` in dark) with an arrow
/// towards its part; for a reaction a white tile with the emoji filling it, then the sentence centred under it with the
/// names bold and the note after it; for a tip its words in bold on one line.
package final class MessageHoverCardView: NSView {
    /// What it shows.
    package private(set) var content: MessageHoverCardContent

    /// Typography roles and their point sizes in the compact hover card.
    package enum TypeRole: Equatable {
        /// The pictured reaction.
        case emoji
        /// The ordinary reaction sentence.
        case body
        /// The reacting names and the Add Reaction tip.
        case emphasis
        /// A quieter instruction after the sentence.
        case note

        /// The authored point size passed to the typography adapter.
        package var pointSize: CGFloat {
            switch self {
            case .emoji: 56
            case .body, .emphasis: 13
            case .note: 12
            }
        }
    }

    /// The host's hover-card colour roles.
    package enum Ink {
        /// The panel's face.
        case fill
        /// Its hairline edge.
        case edge
        /// The tile behind the emoji.
        case tile
        /// Names and tips.
        case title
        /// Secondary words and instructions.
        case secondary
    }

    /// The type and paint used by the shared card.
    package struct Style {
        /// Resolves each text role, including its authored point size.
        let font: (TypeRole) -> NSFont
        /// Resolves each colour in the current appearance.
        let colour: (Ink) -> NSColor

        /// A theme and typography binding from the caller.
        package init(font: @escaping (TypeRole) -> NSFont, colour: @escaping (Ink) -> NSColor) {
            self.font = font
            self.colour = colour
        }
    }

    /// The layout and paint read the same style.
    private let style: Style

    /// The padding either side of a reaction card's content.
    static let padding: CGFloat = 12
    /// The padding above and below a reaction card's content.
    static let paddingDown: CGFloat = 8
    /// The emoji tile's side.
    static let tileSide: CGFloat = 64
    /// The emoji tile's corners.
    static let tileRadius: CGFloat = 4
    /// The gap between the tile and the sentence.
    static let gap: CGFloat = 4
    /// The widest the sentence wraps at, inside Slack's tip.
    static let textWidth: CGFloat = 176
    /// The sentence's and the note's line height.
    static let lineHeight: CGFloat = 16.25
    /// A tip's padding, across and down.
    static let tipPadding = CGSize(width: 8, height: 5)
    /// The card's corners.
    static let radius: CGFloat = 8
    /// How far Slack's arrow reaches out of the card towards its part.
    package static let arrowHeight: CGFloat = 4.5

    /// Which edge the arrow points out of, towards the part the card is for.
    package enum Arrow: Sendable {
        /// Out of the bottom edge: the card is above its part.
        case down
        /// Out of the top edge: the card is under its part.
        case up
    }

    /// The arrow, if the card shows one; set before `show(_:)`.
    package var arrow: Arrow? {
        didSet {
            if arrow != oldValue {
                setFrameSize(Self.size(of: content, style: style, arrow: arrow))
                needsDisplay = true
            }
        }
    }

    /// A card showing `content`, at its own size.
    package init(content: MessageHoverCardContent, style: Style) {
        self.content = content
        self.style = style
        super.init(frame: CGRect(origin: .zero, size: Self.size(of: content, style: style)))
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Drawn from the top.
    override package var isFlipped: Bool {
        true
    }

    /// Shows `content`, resized to it.
    package func show(_ content: MessageHoverCardContent) {
        self.content = content
        setFrameSize(Self.size(of: content, style: style, arrow: arrow))
        needsDisplay = true
    }

    /// The card's size for `content`, with the room its arrow takes.
    private static func size(of content: MessageHoverCardContent, style: Style, arrow: Arrow?) -> CGSize {
        let body = size(of: content, style: style)
        return CGSize(width: body.width, height: body.height + (arrow == nil ? 0 : arrowHeight))
    }

    /// The card's body size for `content`.
    private static func size(of content: MessageHoverCardContent, style: Style) -> CGSize {
        switch content {
        case .reaction(_, let words, let lead, let second):
            let text = measured(sentence(words, names: lead, style: style))
            // A sentence that wraps fills the tip's whole width, as Slack's inline-block tip does at its maximum.
            let wraps = ceil(text.height) > lineHeight + 1
            var width = max(tileSide, wraps ? textWidth : ceil(text.width))
            var height = paddingDown + tileSide + gap + ceil(text.height) + paddingDown
            if let second {
                let line = measured(note(second, style: style))
                width = max(width, ceil(line.width))
                height += ceil(line.height)
            }
            return CGSize(width: width + 2 * padding, height: height)
        case .tip(let words):
            let size = tip(words, style: style).size()
            return CGSize(width: ceil(size.width) + 2 * tipPadding.width, height: ceil(size.height) + 2 * tipPadding.height)
        }
    }

    /// The size `text` takes wrapped at `textWidth`.
    static func measured(_ text: NSAttributedString) -> CGRect {
        text.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    /// The card, the tile, the emoji and the words.
    override package func draw(_ dirtyRect: NSRect) {
        let inset = arrow == nil ? 0 : Self.arrowHeight
        let body = CGRect(x: 0, y: arrow == .up ? inset : 0, width: bounds.width, height: bounds.height - inset)
        drawShell(body)
        NSGraphicsContext.current?.cgContext.translateBy(x: 0, y: body.minY)
        switch content {
        case .reaction(let emoji, let words, let lead, let second):
            let tile = CGRect(x: (bounds.width - Self.tileSide) / 2, y: Self.paddingDown, width: Self.tileSide, height: Self.tileSide)
            style.colour(.tile).setFill()
            NSBezierPath(roundedRect: tile, xRadius: Self.tileRadius, yRadius: Self.tileRadius).fill()
            let glyph = NSAttributedString(string: emoji, attributes: [.font: style.font(.emoji)])
            let glyphSize = glyph.size()
            glyph.draw(at: CGPoint(x: tile.midX - glyphSize.width / 2, y: tile.midY - glyphSize.height / 2))
            let text = Self.sentence(words, names: lead, style: style)
            let textTop = tile.maxY + Self.gap
            let textHeight = ceil(Self.measured(text).height)
            let textRect = CGRect(x: Self.padding, y: textTop, width: bounds.width - 2 * Self.padding, height: textHeight)
            text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            if let second {
                let noteRect = CGRect(x: Self.padding, y: textRect.maxY, width: textRect.width, height: bounds.height - textRect.maxY)
                Self.note(second, style: style).draw(with: noteRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        case .tip(let words):
            Self.tip(words, style: style).draw(at: CGPoint(x: Self.tipPadding.width, y: Self.tipPadding.height))
        }
    }

    /// The panel, its edge and, where there is one, the arrow joined to it with no edge across its base.
    private func drawShell(_ body: CGRect) {
        let shape = NSBezierPath(roundedRect: body.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        style.colour(.fill).setFill()
        shape.fill()
        style.colour(.edge).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        guard let arrow else { return }
        let half = Self.arrowHeight
        let base = arrow == .down ? body.maxY - 0.5 : body.minY + 0.5
        let tip = arrow == .down ? body.maxY + half : body.minY - half
        let sides = NSBezierPath()
        sides.move(to: CGPoint(x: body.midX - half - 1, y: base))
        sides.line(to: CGPoint(x: body.midX, y: tip))
        sides.line(to: CGPoint(x: body.midX + half + 1, y: base))
        style.colour(.fill).setFill()
        sides.fill()
        sides.lineWidth = 1
        sides.stroke()
        // Covers the edge where the arrow meets the panel.
        CGRect(x: body.midX - half, y: arrow == .down ? base - 1 : base, width: half * 2, height: 1).fill()
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The sentence, centred, its leading `names` semibold in `hoverCardText` and the rest in `hoverCardSecondaryText`.
    private static func sentence(_ sentence: String, names: String?, style: Style) -> NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.minimumLineHeight = lineHeight
        centred.maximumLineHeight = lineHeight
        let text = NSMutableAttributedString(
            string: sentence,
            attributes: [
                .font: style.font(.body), .foregroundColor: style.colour(.secondary),
                .paragraphStyle: centred,
            ])
        if let names, let range = sentence.range(of: names) {
            text.addAttributes(
                [.font: style.font(.emphasis), .foregroundColor: style.colour(.title)],
                range: NSRange(range, in: sentence))
        }
        return text
    }

    /// The note under the sentence, centred, 12 pt.
    private static func note(_ note: String, style: Style) -> NSAttributedString {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.minimumLineHeight = lineHeight
        centred.maximumLineHeight = lineHeight
        return NSAttributedString(
            string: note,
            attributes: [
                .font: style.font(.note), .foregroundColor: style.colour(.secondary),
                .paragraphStyle: centred,
            ])
    }

    /// A tip's words, 13 pt semibold.
    private static func tip(_ tip: String, style: Style) -> NSAttributedString {
        NSAttributedString(
            string: tip, attributes: [.font: style.font(.emphasis), .foregroundColor: style.colour(.title)])
    }
}
