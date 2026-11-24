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

/// The card's drawing: Slack's near-black rounded panel (`hoverCardFill`, 8 pt corners, a 1 pt `hoverCardEdge` in dark),
/// for a reaction a 64 pt white tile (radius 10) with the emoji at 40 pt, then the sentence centred under it, at most
/// 200 pt wide, 13 pt with the names semibold, and the note in 12 pt; for a tip its words in 13 pt semibold on one line.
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
            case .emoji: 40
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

    /// The padding round a reaction card's content.
    static let padding: CGFloat = 12
    /// The emoji tile's side.
    static let tileSide: CGFloat = 64
    /// The gap between the tile and the sentence, and between the sentence and the note.
    static let gap: CGFloat = 8
    /// The widest the sentence wraps at.
    static let textWidth: CGFloat = 200
    /// A tip's padding, across and down.
    static let tipPadding = CGSize(width: 8, height: 5)
    /// The card's corners.
    static let radius: CGFloat = 8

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
        setFrameSize(Self.size(of: content, style: style))
        needsDisplay = true
    }

    /// The card's size for `content`.
    private static func size(of content: MessageHoverCardContent, style: Style) -> CGSize {
        switch content {
        case .reaction(_, let words, let lead, let second):
            let text = measured(sentence(words, names: lead, style: style))
            var width = max(tileSide, ceil(text.width))
            var height = padding + tileSide + gap + ceil(text.height) + padding
            if let second {
                let line = measured(note(second, style: style))
                width = max(width, ceil(line.width))
                height += gap / 2 + ceil(line.height)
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
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        style.colour(.fill).setFill()
        shape.fill()
        style.colour(.edge).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        switch content {
        case .reaction(let emoji, let words, let lead, let second):
            let tile = CGRect(x: (bounds.width - Self.tileSide) / 2, y: Self.padding, width: Self.tileSide, height: Self.tileSide)
            style.colour(.tile).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 10, yRadius: 10).fill()
            let glyph = NSAttributedString(string: emoji, attributes: [.font: style.font(.emoji)])
            let glyphSize = glyph.size()
            glyph.draw(at: CGPoint(x: tile.midX - glyphSize.width / 2, y: tile.midY - glyphSize.height / 2))
            let text = Self.sentence(words, names: lead, style: style)
            let textTop = tile.maxY + Self.gap
            let textHeight = ceil(Self.measured(text).height)
            let textRect = CGRect(x: Self.padding, y: textTop, width: bounds.width - 2 * Self.padding, height: textHeight)
            text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            if let second {
                let noteRect = CGRect(x: Self.padding, y: textRect.maxY + Self.gap / 2, width: textRect.width, height: bounds.height - textRect.maxY)
                Self.note(second, style: style).draw(with: noteRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
            }
        case .tip(let words):
            Self.tip(words, style: style).draw(at: CGPoint(x: Self.tipPadding.width, y: Self.tipPadding.height))
        }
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
