package import AppKit

/// Draws a transcript row's short texts and marks (ES 1.8.5; DESIGN C40, C45, C46, C48): the name row, a system row's
/// sentence, the date divider's hairline and pill, the New line, reaction pills, the replies bar and the status line,
/// each at the position the row computed, text truncated at the tail.
///
/// It is a plain drawing view: no text fields, no Auto Layout, and no accessibility element of its own, because the
/// row's single element already reads these texts in its label (ES 1.8.9). Colours are design roles resolved while
/// drawing, so a change of appearance redraws them in the new one. The row gives every frame from the left edge; in a
/// right-to-left language the view draws each line and mark at its mirror across the view (DESIGN.md 3.0, C40: the
/// row mirrors as a whole), a line's text aligned to the line's leading edge, its right one.
package final class RowTextView: NSView {
    /// The texts drawn, with their frames in this view.
    private var lines: [RowLine] = []
    /// The marks drawn under the texts.
    private var marks: [RowMark] = []
    /// Whether the states hover and keyboard selection reveal are drawn: a continuation's gutter time and the hover fill
    /// over an open thread's root. The row lays them out once, revealed; hover only switches whether they draw, so a
    /// pointer moving over the transcript lays nothing out and redraws only the rows whose hover changed.
    package var reveal = RowReveal.resting {
        didSet {
            if reveal != oldValue, lines.contains(where: Self.revealsOnly) || marks.contains(where: Self.revealsOnly) {
                needsDisplay = true
            }
        }
    }

    /// An empty view.
    package override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setAccessibilityElement(false)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Lines are placed from the top.
    package override var isFlipped: Bool {
        true
    }

    /// The texts drawn, at the frames they are drawn in (tests and the render sidecar read them back).
    package var shownLines: [RowLine] {
        let mirror = LayoutMirror(self)
        let drawn = reveal == .revealed ? lines : lines.filter { !Self.revealsOnly($0) }
        return mirror.rightToLeft ? drawn.map { $0.mirrored(mirror) } : drawn
    }

    /// The marks drawn, at the frames they are drawn in (tests read them back).
    package var shownMarks: [RowMark] {
        let mirror = LayoutMirror(self)
        let drawn = reveal == .revealed ? marks : marks.filter { !Self.revealsOnly($0) }
        return mirror.rightToLeft ? drawn.map { RowMark(frame: mirror($0.frame), shape: $0.shape) } : drawn
    }

    /// Whether `line` draws only while revealed: a continuation's gutter time.
    static func revealsOnly(_ line: RowLine) -> Bool {
        line.style == .gutterTime
    }

    /// Whether `mark` draws only while revealed: the hover fill over an open thread's root (`TimelineRowLines.tint`).
    static func revealsOnly(_ mark: RowMark) -> Bool {
        mark.shape == RowMark.hoverFill
    }

    /// The direction changed: the lines and marks are drawn at their mirrors.
    package override var userInterfaceLayoutDirection: NSUserInterfaceLayoutDirection {
        didSet {
            needsDisplay = true
        }
    }

    /// Replaces the texts and marks.
    package func show(_ lines: [RowLine], marks: [RowMark] = []) {
        guard lines != self.lines || marks != self.marks else {
            return
        }
        self.lines = lines
        self.marks = marks
        needsDisplay = true
    }

    /// Draws each mark, then each line in its frame, truncating at the tail.
    package override func draw(_ dirtyRect: NSRect) {
        let rightToLeft = userInterfaceLayoutDirection == .rightToLeft
        for mark in shownMarks where mark.bounds.intersects(dirtyRect) {
            mark.draw()
        }
        for line in shownLines where line.frame.intersects(dirtyRect) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = .byTruncatingTail
            paragraph.alignment = line.alignment.textAlignment(rightToLeft: rightToLeft)
            let attributes: [NSAttributedString.Key: Any] = [
                .font: line.style.font, .foregroundColor: line.style.color, .paragraphStyle: paragraph,
            ]
            if let baseline = line.baseline {
                draw(line, on: baseline, attributes: attributes, rightToLeft: rightToLeft)
            } else {
                (line.text as NSString).draw(with: line.frame, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attributes)
            }
        }
    }

    /// Draws a line of the history keys notice on its shared baseline, rounded to the nearest backing pixel.
    private func draw(_ line: RowLine, on baseline: CGFloat, attributes: [NSAttributedString.Key: Any], rightToLeft: Bool) {
        guard let context = NSGraphicsContext.current?.cgContext else {
            return
        }
        let text = CTLineCreateWithAttributedString(NSAttributedString(string: line.text, attributes: attributes))
        let drawn: CTLine
        if CTLineGetTypographicBounds(text, nil, nil, nil) > Double(line.frame.width) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            drawn = CTLineCreateTruncatedLine(text, Double(line.frame.width), .end, ellipsis) ?? ellipsis
        } else {
            drawn = text
        }
        let offset = CTLineGetPenOffsetForFlush(drawn, rightToLeft ? 1 : 0, Double(line.frame.width))
        var backing = convertToBacking(NSPoint(x: line.frame.minX, y: baseline))
        backing.y = backing.y.rounded()
        let y = convertFromBacking(backing).y
        context.saveGState()
        context.clip(to: line.frame)
        context.translateBy(x: line.frame.minX + CGFloat(offset), y: y)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = .zero
        CTLineDraw(drawn, context)
        context.restoreGState()
    }
}

/// One short text of a row and where it goes.
nonisolated package struct RowLine: Equatable {
    /// The text.
    package let text: String
    /// Its frame in the row.
    package let frame: NSRect
    /// How it looks.
    package let style: RowLineStyle
    /// How it aligns in its frame.
    package let alignment: RowLineAlignment
    /// The shared baseline from the row's top for the history keys notice.
    package let baseline: CGFloat?

    /// A line from its parts.
    package init(text: String, frame: NSRect, style: RowLineStyle, alignment: RowLineAlignment = .leading, baseline: CGFloat? = nil) {
        self.text = text
        self.frame = frame
        self.style = style
        self.alignment = alignment
        self.baseline = baseline
    }

    /// The line at its mirror: its frame reflected by `mirror`, its alignment still to its leading or trailing edge.
    func mirrored(_ mirror: LayoutMirror) -> RowLine {
        RowLine(text: text, frame: mirror(frame), style: style, alignment: alignment, baseline: baseline)
    }
}

/// The looks of a row's short texts, from the design's text and colour roles (DESIGN 2.2, 2.6).
nonisolated package enum RowLineStyle: Equatable {
    /// The sender's name in the name row: heavy, never coloured per person.
    case sender
    /// The time beside the name, and other secondary details.
    case secondary
    /// A continuation row's time in the gutter.
    case gutterTime
    /// A system row's sentence.
    case summary
    /// The date divider pill's label.
    case separator
    /// The New line's label.
    case marker
    /// A body the row draws itself in italic: a decryption state, an unsupported event.
    case placeholder
    /// A body the row draws itself in the body's style: a location, a poll's question.
    case notice
    /// A person named as Slack's mention pill names them, in the body's size and the link colour (the DM intro's
    /// "@The colleague", `owner/02`, `messages/052`).
    case mention
    /// A link-coloured control: the replies count, the gap row's pill.
    case link
    /// The history keys notice's inline fix in the link colour.
    case historyKeysLink
    /// A quiet one-line status in 12 pt `metaText`: the typing line.
    case status
    /// The file name line over media.
    case fileName
    /// A reaction pill's emoji and count.
    case reaction
    /// A reaction pill's count when the account reacted.
    case ownReaction
    /// The failure line's words.
    case failure
    /// The conversation intro's title.
    case introTitle
    /// A direct conversation intro's name (Slack's 18 pt Bold, `owner/02`).
    case introPersonTitle
    /// A direct conversation intro's sentence, in the body's size and `introSentenceText`.
    case introSentence
    /// The direct conversation intro's View Profile title.
    case introButton
    /// A file card's name.
    case fileTitle
    /// A removed message's sentence, in the body's size and `metaText` (Slack's tombstone, `messages/020`).
    case tombstone
    /// The highlight badge's "@", at the time's size in the body's colour on the yellow pill, as `@room`'s (`messages/024`).
    case highlightBadge
    /// A live call row's LIVE badge: 11 pt Bold white on `callLiveBadge` (`huddles/038`).
    case liveBadge
    /// A poll's question (`pollQuestion`, C44).
    case pollQuestion
    /// A poll's hint and footer ("Choose one", "7 votes") in `metaText` (`pollHint`).
    case pollHint
    /// A poll answer's words (`pollOption`).
    case pollOption
    /// The words of an answer the user chose: Semibold.
    case pollOptionChosen
    /// The words of an ended poll's winning answer: Bold.
    case pollOptionWinner
    /// An answer's count (`pollCount`).
    case pollCount
    /// The line that says the user's vote was not sent, in the failure colour at the hint's size.
    case pollFailure

    /// The font.
    package var font: NSFont {
        switch self {
        case .sender: FabricFont.font(.senderName)
        case .secondary: FabricFont.font(.messageTime)
        case .gutterTime: FabricFont.font(.gutterTime)
        case .summary: FabricFont.font(.systemEvent)
        case .separator: FabricFont.font(.datePill)
        case .marker: FabricFont.font(.newLabel)
        case .placeholder: FabricFont.font(.decryptionPlaceholder)
        case .notice, .mention: FabricFont.font(.messageBody)
        case .link: FabricFont.font(.replyCount)
        case .status: FabricFont.font(.receiptLine)
        case .fileName: FabricFont.font(.fileName)
        case .reaction, .ownReaction: FabricFont.font(.reactionCountLabel)
        case .failure, .historyKeysLink: FabricFont.font(.failureLine)
        case .introTitle: FabricFont.font(.introTitle)
        case .introPersonTitle: FabricFont.font(.introPersonTitle)
        case .introSentence: FabricFont.font(.messageBody)
        case .introButton: FabricFont.font(.introButton)
        case .fileTitle: FabricFont.font(.fileCardTitle)
        case .tombstone: FabricFont.font(.messageBody)
        case .highlightBadge: FabricFont.font(.messageTime)
        case .liveBadge: FabricFont.font(size: 11, weight: .bold, design: .standard)
        case .pollQuestion: FabricFont.font(.pollQuestion)
        case .pollHint, .pollFailure: FabricFont.font(.pollHint)
        case .pollOption: FabricFont.font(.pollOption)
        case .pollOptionChosen: FabricFont.font(size: FabricFont.font(.pollOption).pointSize, weight: .semibold, design: .standard)
        case .pollOptionWinner: FabricFont.font(size: FabricFont.font(.pollOption).pointSize, weight: .bold, design: .standard)
        case .pollCount: FabricFont.font(.pollCount)
        }
    }

    /// The colour, resolved at draw time for the current appearance.
    package var color: NSColor {
        switch self {
        case .sender: FabricColor.color(.nameText)
        case .notice, .introPersonTitle, .highlightBadge: FabricColor.color(.bodyText)
        case .introSentence: FabricColor.color(.introSentenceText)
        case .introButton: FabricColor.color(.nameText)
        case .separator: FabricColor.color(.bodyText)
        case .secondary, .gutterTime, .summary, .placeholder, .status, .fileName, .tombstone: FabricColor.color(.metaText)
        case .marker: FabricColor.color(.newLine)
        case .link, .mention, .historyKeysLink: FabricColor.color(.link)
        case .reaction: FabricColor.color(.reactionCountOther)
        case .ownReaction: FabricColor.color(.reactionCountOwn)
        case .failure: FabricColor.color(.failure)
        case .liveBadge: FabricColor.color(.onPrimary)
        case .introTitle, .fileTitle: FabricColor.color(.nameText)
        case .pollQuestion, .pollOption, .pollOptionChosen, .pollOptionWinner: FabricColor.color(.bodyText)
        case .pollHint, .pollCount: FabricColor.color(.metaText)
        case .pollFailure: FabricColor.color(.failure)
        }
    }
}

/// How a line aligns.
nonisolated package enum RowLineAlignment: Equatable {
    /// At the leading edge.
    case leading
    /// Centred.
    case center
    /// At the trailing edge.
    case trailing

    /// The paragraph alignment in a line laid out left to right, or right to left (leading and trailing swap).
    func textAlignment(rightToLeft: Bool) -> NSTextAlignment {
        switch self {
        case .leading: rightToLeft ? .right : .natural
        case .center: .center
        case .trailing: rightToLeft ? .left : .right
        }
    }
}

/// One mark a row draws under its texts: a filled or edged shape in a colour role, or a symbol.
nonisolated package struct RowMark: Equatable {
    /// The shape of the hover fill drawn over a row's tint while the row is hovered or selected.
    package static let hoverFill = Shape.rounded(radius: 0, fill: .rowHover, edge: nil)
    /// What the mark is.
    package enum Shape: Equatable {
        /// A rounded rectangle filled with `fill` and edged with `edge` (1 pt), either of which may be absent.
        case rounded(radius: CGFloat, fill: ColourRole?, edge: ColourRole?)
        /// A symbol drawn as a template in `colour`, centred in the frame.
        case symbol(SymbolName, size: CGFloat, weight: FontWeight, colour: ColourRole)
        /// One of Slack's glyphs `width` wide in `colour`, centred in the frame: a call row's outlined headphones.
        case slackGlyph(SlackGlyph, width: CGFloat, colour: ColourRole)
        /// A rounded rectangle like `rounded`, over a soft shadow 1 pt below it (Slack's date pill: 0 1 3 at 8 percent; the
        /// card shadow's tight layer draws it).
        case raised(radius: CGFloat, fill: ColourRole, edge: ColourRole?)
        /// A ring inside the frame, its stroke `width` wide in `colour` (an away presence mark, C29).
        case ring(width: CGFloat, colour: ColourRole)
    }

    /// The mark's frame in the row.
    package let frame: NSRect
    /// The mark.
    package let shape: Shape

    /// A mark from its parts.
    package init(frame: NSRect, shape: Shape) {
        self.frame = frame
        self.shape = shape
    }

    /// What the mark can touch when drawn: its frame grown by the edge's half width, or by its shadow.
    var bounds: NSRect {
        if case .raised = shape {
            return frame.insetBy(dx: -4, dy: -4).offsetBy(dx: 0, dy: 1)
        }
        return frame.insetBy(dx: -1, dy: -1)
    }

    /// Draws the mark in the current context.
    @MainActor
    func draw() {
        switch shape {
        case .rounded(let radius, let fill, let edge):
            if let fill {
                FabricColor.color(fill).setFill()
                NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius).fill()
            }
            if let edge {
                FabricColor.color(edge).setStroke()
                let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: max(radius - 0.5, 0), yRadius: max(radius - 0.5, 0))
                path.lineWidth = 1
                path.stroke()
            }
        case .raised(let radius, let fill, let edge):
            let shape = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
            // The card shadow's tight layer (0 1 2), the nearest token to Slack's pill shadow; none under Increase Contrast.
            if let context = NSGraphicsContext.current?.cgContext, let shadow = CardShadow.shadows(in: DesignAppearance(NSAppearance.currentDrawing())).first {
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -shadow.offsetY), blur: shadow.blur, color: shadow.colour.color.cgColor)
                FabricColor.color(fill).setFill()
                shape.fill()
                context.restoreGState()
            }
            FabricColor.color(fill).setFill()
            shape.fill()
            if let edge {
                FabricColor.color(edge).setStroke()
                let path = NSBezierPath(roundedRect: frame.insetBy(dx: 0.5, dy: 0.5), xRadius: max(radius - 0.5, 0), yRadius: max(radius - 0.5, 0))
                path.lineWidth = 1
                path.stroke()
            }
        case .slackGlyph(let glyph, let width, let colour):
            guard let context = NSGraphicsContext.current?.cgContext else {
                return
            }
            let height = glyph.size(width: width).height
            let target = CGRect(x: (frame.midX - width / 2).rounded(), y: (frame.midY - height / 2).rounded(), width: width, height: height)
            context.saveGState()
            FabricColor.color(colour).setStroke()
            FabricColor.color(colour).setFill()
            glyph.draw(in: context, rect: target)
            context.restoreGState()
        case .ring(let width, let colour):
            FabricColor.color(colour).setStroke()
            let ring = NSBezierPath(ovalIn: frame.insetBy(dx: width / 2, dy: width / 2))
            ring.lineWidth = width
            ring.stroke()
        case .symbol(let name, let size, let weight, let colour):
            guard let image = FabricSymbol.image(SymbolUse(name, size, weight)) else {
                return
            }
            let imageSize = image.size
            let target = NSRect(
                x: frame.midX - imageSize.width / 2, y: frame.midY - imageSize.height / 2, width: imageSize.width, height: imageSize.height)
            let tint = FabricColor.color(colour)
            let tinted = NSImage(size: imageSize, flipped: false) { rect in
                image.draw(in: rect)
                tint.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
    }
}
