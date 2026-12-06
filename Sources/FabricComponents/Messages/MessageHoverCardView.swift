package import AppKit

/// What Slack's dark tooltip card says (`c-tooltip__tip`): over a reaction pill, the emoji large on a white tile and who
/// reacted with it; over any other control, its name in bold, an optional quieter line under it and its keys as caps.
nonisolated package enum MessageHoverCardContent: Sendable, Equatable {
    /// A reaction: `emoji` on the tile, then `sentence` ("Ava Chen, Ben Ortiz and 3 others reacted with Party Popper"),
    /// its leading `names` in `hoverCardText` and the rest in `hoverCardSecondaryText`, and `note` under it (how the
    /// account's own reaction is taken back, or that it cannot be here).
    case reaction(emoji: String, sentence: String, names: String?, note: String?)
    /// A control's tip, its name alone.
    case tip(String)
    /// A control's tip: its name, a quieter line under it (Slack's `tooltip-subtitle`) and the keys of its shortcut, each
    /// on its own cap (Slack's keyboard-keys row).
    case control(title: String, subtitle: String?, keys: [String], dot: TooltipDot? = nil)

    /// Everything the card says, in reading order, one line each: the tooltip's words.
    package var words: String {
        switch self {
        case .reaction(_, let text, _, .some(let second)): text + "\n" + second
        case .reaction(_, let text, _, .none): text
        case .tip(let text): text
        case .control(let title, let subtitle, let keys, _):
            ([title] + [subtitle].compactMap { $0 } + (keys.isEmpty ? [] : [keys.joined(separator: " ")])).joined(separator: "\n")
        }
    }

    /// A control tip's parts, nil for a reaction.
    var control: (title: String, subtitle: String?, keys: [String], dot: TooltipDot?)? {
        switch self {
        case .reaction: nil
        case .tip(let title): (title, nil, [], nil)
        case .control(let title, let subtitle, let keys, let dot): (title, subtitle, keys, dot)
        }
    }
}

/// The presence dot Slack sets after a person's name in their tooltip (`c-presence`).
nonisolated package enum TooltipDot: Sendable, Equatable {
    /// Active: a filled green dot.
    case active
    /// Away: a hollow ring.
    case away
}

/// Slack's tooltip card (`c-tooltip__tip`): a near-black rounded panel with a 1 pt grey halo and a pointer towards its
/// control; for a reaction a white tile with the emoji filling it, then the sentence centred under it with the names
/// bold and the note after it; for a control its name in bold, centred, wrapping inside Slack's 200 pt, a quieter line
/// under it and its keys on black caps.
package final class MessageHoverCardView: NSView {
    /// What it shows.
    package private(set) var content: MessageHoverCardContent

    /// Typography roles and their point sizes in the card.
    package enum TypeRole: Equatable {
        /// The pictured reaction.
        case emoji
        /// The ordinary reaction sentence and a tip's quieter line.
        case body
        /// The reacting names and a tip's name.
        case emphasis
        /// A quieter instruction after the sentence.
        case note
        /// A shortcut key on its cap.
        case key

        /// The authored point size passed to the typography adapter.
        package var pointSize: CGFloat {
            switch self {
            case .emoji: 56
            case .body, .emphasis, .key: 13
            case .note: 12
            }
        }
    }

    /// The host's card colour roles.
    package enum Ink {
        /// The panel's face.
        case fill
        /// Its halo.
        case edge
        /// The tile behind the emoji.
        case tile
        /// Names and tips.
        case title
        /// Secondary words and instructions.
        case secondary
        /// A tip's quieter line.
        case subtitle
        /// A key's cap.
        case key
        /// An active presence dot.
        case presenceActive
        /// An away presence ring.
        case presenceAway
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

    /// The padding either side of the card's content.
    static let padding: CGFloat = 12
    /// The padding above and below the card's content.
    static let paddingDown: CGFloat = 8
    /// The emoji tile's side.
    static let tileSide: CGFloat = 64
    /// The emoji tile's corners.
    static let tileRadius: CGFloat = 4
    /// The gap between the tile and the sentence.
    static let gap: CGFloat = 4
    /// The widest the words wrap at, inside Slack's 200 pt tip.
    static let textWidth: CGFloat = 176
    /// The words' line height.
    static let lineHeight: CGFloat = 16.25
    /// The keys row's distance under the words.
    static let keysGap: CGFloat = 4
    /// The keys row's height, its caps' bottom margin included.
    static let keysRow: CGFloat = 24
    /// A cap's height and least width.
    static let capSide: CGFloat = 20
    /// A cap's padding either side of its key.
    static let capPadding: CGFloat = 4
    /// A cap's corners.
    static let capRadius: CGFloat = 4
    /// The space between two caps.
    static let capSpacing: CGFloat = 12
    /// The keys row's margin either side.
    static let capMargin: CGFloat = 4
    /// The card's corners.
    static let radius: CGFloat = 8
    /// How far the pointer reaches out of the card towards its control.
    package static let arrowHeight: CGFloat = 6
    /// The line a name with a presence dot sits on.
    static let dotLine: CGFloat = 22.5
    /// The box the presence dot is centred in, after the name.
    static let dotBox: CGFloat = 20
    /// The presence dot's diameter.
    static let dotSide: CGFloat = 9
    /// Room around the card for its halo.
    package static let margin: CGFloat = 2

    /// Which way the pointer points, towards the control the card is for.
    package enum Arrow: Sendable {
        /// Out of the bottom edge: the card is above its control.
        case down
        /// Out of the top edge: the card is under its control.
        case up
        /// Out of the leading edge: the card is after its control.
        case left
        /// Out of the trailing edge: the card is before its control.
        case right
    }

    /// The pointer, if the card shows one; set before `show(_:)`.
    package var arrow: Arrow? {
        didSet {
            if arrow != oldValue {
                setFrameSize(size)
                needsDisplay = true
            }
        }
    }

    /// Where along its edge the pointer's tip sits, from the body's leading or top edge; nil centres it.
    package var arrowOffset: CGFloat? {
        didSet {
            if arrowOffset != oldValue { needsDisplay = true }
        }
    }

    /// A card showing `content`, at its own size.
    package init(content: MessageHoverCardContent, style: Style) {
        self.content = content
        self.style = style
        super.init(frame: .zero)
        setFrameSize(size)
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
        setFrameSize(size)
        needsDisplay = true
    }

    /// The card's body size for its content, without the halo's room or the pointer.
    package var bodySize: CGSize {
        Self.size(of: content, style: style)
    }

    /// The view's size: the body, the pointer on its side and the halo's room all round.
    private var size: CGSize {
        let body = bodySize
        let across = arrow == .left || arrow == .right ? Self.arrowHeight : 0
        let down = arrow == .up || arrow == .down ? Self.arrowHeight : 0
        return CGSize(width: body.width + across + 2 * Self.margin, height: body.height + down + 2 * Self.margin)
    }

    /// The body's rectangle in the view.
    package var bodyRect: CGRect {
        let body = bodySize
        let x = Self.margin + (arrow == .left ? Self.arrowHeight : 0)
        let y = Self.margin + (arrow == .up ? Self.arrowHeight : 0)
        return CGRect(x: x, y: y, width: body.width, height: body.height)
    }

    /// The card's body size for `content`.
    private static func size(of content: MessageHoverCardContent, style: Style) -> CGSize {
        if let control = content.control, control.dot != nil {
            let name = tipText(control.title, nil, style: style).size().width
            return CGSize(width: ceil(name) + dotBox + 2 * padding, height: paddingDown + dotLine + paddingDown)
        }
        if let control = content.control {
            let words = lines(control.title, control.subtitle, style: style)
            var width = words.width
            var height = paddingDown + words.height + paddingDown
            if !control.keys.isEmpty {
                width = max(width, keysWidth(control.keys, style: style))
                height += keysGap + keysRow
            }
            return CGSize(width: ceil(width) + 2 * padding, height: height)
        }
        guard case .reaction(_, let words, let lead, let second) = content else { return .zero }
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
    }

    /// The size `text` takes wrapped at `textWidth`.
    static func measured(_ text: NSAttributedString) -> CGRect {
        text.boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
    }

    /// A tip's name and quieter line, measured: the widest line and their height.
    private static func lines(_ title: String, _ subtitle: String?, style: Style) -> CGSize {
        let words = tipText(title, subtitle, style: style)
        let box = measured(words)
        // A line that wraps fills the tip's whole width, as Slack's inline-block tip does at its maximum.
        let single = [title, subtitle].compactMap { $0 }.allSatisfy { line in
            measured(tipText(line, nil, style: style)).height <= lineHeight + 1
        }
        return CGSize(width: single ? ceil(box.width) : textWidth, height: ceil(box.height))
    }

    /// The keys row's width: its caps, the spaces between them and its margins.
    private static func keysWidth(_ keys: [String], style: Style) -> CGFloat {
        keys.map { capWidth($0, style: style) }.reduce(0, +) + capSpacing * CGFloat(keys.count - 1) + 2 * capMargin
    }

    /// A cap's width for `key`.
    private static func capWidth(_ key: String, style: Style) -> CGFloat {
        let width = NSAttributedString(string: key, attributes: [.font: style.font(.key)]).size().width
        return max(capSide, ceil(width + 2 * capPadding))
    }

    /// The card, the tile, the emoji and the words.
    override package func draw(_ dirtyRect: NSRect) {
        let body = bodyRect
        drawShell(body)
        NSGraphicsContext.current?.cgContext.translateBy(x: body.minX, y: body.minY)
        let width = body.width
        if let control = content.control, let dot = control.dot {
            let name = Self.tipText(control.title, nil, style: style)
            let size = name.size()
            name.draw(at: CGPoint(x: Self.padding, y: Self.paddingDown + (Self.dotLine - size.height) / 2))
            let box = CGRect(x: Self.padding + ceil(size.width), y: Self.paddingDown, width: Self.dotBox, height: Self.dotBox)
            let circle = CGRect(x: box.midX - Self.dotSide / 2, y: box.midY - Self.dotSide / 2, width: Self.dotSide, height: Self.dotSide)
            switch dot {
            case .active:
                style.colour(.presenceActive).setFill()
                NSBezierPath(ovalIn: circle).fill()
            case .away:
                let ring = NSBezierPath(ovalIn: circle.insetBy(dx: 0.75, dy: 0.75))
                ring.lineWidth = 1.5
                style.colour(.presenceAway).setStroke()
                ring.stroke()
            }
            return
        }
        if let control = content.control {
            let words = Self.tipText(control.title, control.subtitle, style: style)
            let height = ceil(Self.measured(words).height)
            words.draw(
                with: CGRect(x: Self.padding, y: Self.paddingDown, width: width - 2 * Self.padding, height: height),
                options: [.usesLineFragmentOrigin, .usesFontLeading])
            guard !control.keys.isEmpty else { return }
            let row = Self.keysWidth(control.keys, style: style) - 2 * Self.capMargin
            var x = (width - row) / 2
            let top = Self.paddingDown + height + Self.keysGap
            for key in control.keys {
                let cap = CGRect(x: x, y: top, width: Self.capWidth(key, style: style), height: Self.capSide)
                style.colour(.key).setFill()
                NSBezierPath(roundedRect: cap, xRadius: Self.capRadius, yRadius: Self.capRadius).fill()
                let label = NSAttributedString(string: key, attributes: [.font: style.font(.key), .foregroundColor: style.colour(.title)])
                let size = label.size()
                label.draw(at: CGPoint(x: cap.midX - size.width / 2, y: cap.midY - size.height / 2))
                x = cap.maxX + Self.capSpacing
            }
            return
        }
        guard case .reaction(let emoji, let words, let lead, let second) = content else { return }
        let tile = CGRect(x: (width - Self.tileSide) / 2, y: Self.paddingDown, width: Self.tileSide, height: Self.tileSide)
        style.colour(.tile).setFill()
        NSBezierPath(roundedRect: tile, xRadius: Self.tileRadius, yRadius: Self.tileRadius).fill()
        let glyph = NSAttributedString(string: emoji, attributes: [.font: style.font(.emoji)])
        let glyphSize = glyph.size()
        glyph.draw(at: CGPoint(x: tile.midX - glyphSize.width / 2, y: tile.midY - glyphSize.height / 2))
        let text = Self.sentence(words, names: lead, style: style)
        let textTop = tile.maxY + Self.gap
        let textHeight = ceil(Self.measured(text).height)
        let textRect = CGRect(x: Self.padding, y: textTop, width: width - 2 * Self.padding, height: textHeight)
        text.draw(with: textRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        if let second {
            let noteRect = CGRect(x: Self.padding, y: textRect.maxY, width: textRect.width, height: body.height - textRect.maxY)
            Self.note(second, style: style).draw(with: noteRect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }

    /// The panel and its pointer as one shape, filled over Slack's 1 pt halo.
    private func drawShell(_ body: CGRect) {
        let shape = NSBezierPath(roundedRect: body, xRadius: Self.radius, yRadius: Self.radius)
        let pointer = NSBezierPath()
        if let arrow {
            let half = Self.arrowHeight
            let along = arrowOffset
            switch arrow {
            case .down, .up:
                let x = min(max(body.minX + (along ?? body.width / 2), body.minX + Self.radius + half), body.maxX - Self.radius - half)
                let base = arrow == .down ? body.maxY - 1 : body.minY + 1
                let tip = arrow == .down ? body.maxY + half : body.minY - half
                pointer.move(to: CGPoint(x: x - half - 1, y: base))
                pointer.line(to: CGPoint(x: x, y: tip))
                pointer.line(to: CGPoint(x: x + half + 1, y: base))
            case .left, .right:
                let y = min(max(body.minY + (along ?? body.height / 2), body.minY + Self.radius + half), body.maxY - Self.radius - half)
                let base = arrow == .right ? body.maxX - 1 : body.minX + 1
                let tip = arrow == .right ? body.maxX + half : body.minX - half
                pointer.move(to: CGPoint(x: base, y: y - half - 1))
                pointer.line(to: CGPoint(x: tip, y: y))
                pointer.line(to: CGPoint(x: base, y: y + half + 1))
            }
            pointer.close()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.setShadow(offset: .zero, blur: 1, color: style.colour(.edge).cgColor)
        style.colour(.fill).setFill()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        // Filled apart, so their overlap never cancels and the halo rings the card and pointer as one shape.
        shape.fill()
        pointer.fill()
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// Redraws in the new appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// A centred paragraph on the card's 16.25 pt lines.
    private static var centred: NSParagraphStyle {
        let centred = NSMutableParagraphStyle()
        centred.alignment = .center
        centred.minimumLineHeight = lineHeight
        centred.maximumLineHeight = lineHeight
        return centred
    }

    /// The sentence, centred, its leading `names` bold in `hoverCardText` and the rest in `hoverCardSecondaryText`.
    private static func sentence(_ sentence: String, names: String?, style: Style) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: sentence,
            attributes: [.font: style.font(.body), .foregroundColor: style.colour(.secondary), .paragraphStyle: centred])
        if let names, let range = sentence.range(of: names) {
            text.addAttributes(
                [.font: style.font(.emphasis), .foregroundColor: style.colour(.title)],
                range: NSRange(range, in: sentence))
        }
        return text
    }

    /// The note under the sentence, centred, 12 pt.
    private static func note(_ note: String, style: Style) -> NSAttributedString {
        NSAttributedString(
            string: note,
            attributes: [.font: style.font(.note), .foregroundColor: style.colour(.secondary), .paragraphStyle: centred])
    }

    /// A tip's name in 13 pt bold and its quieter line under it in 13 pt regular, centred.
    private static func tipText(_ title: String, _ subtitle: String?, style: Style) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: title,
            attributes: [.font: style.font(.emphasis), .foregroundColor: style.colour(.title), .paragraphStyle: centred])
        if let subtitle {
            text.append(NSAttributedString(
                string: "\n" + subtitle,
                attributes: [.font: style.font(.body), .foregroundColor: style.colour(.subtitle), .paragraphStyle: centred]))
        }
        return text
    }
}
