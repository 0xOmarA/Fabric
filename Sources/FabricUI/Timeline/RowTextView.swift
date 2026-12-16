package import AppKit
package import FabricComponents
package import FabricTextLayout

/// The transcript canvas with the app's text and symbol roles.
package typealias RowTextView = TranscriptInkView<RowLine, RowMark>

/// One short text of a row and where it goes.
nonisolated package struct RowLine: TranscriptInkLine {
    /// The text.
    package let text: String
    /// Its frame in the row.
    package let frame: NSRect
    /// How it looks.
    package let style: RowLineStyle
    /// How it aligns in its frame.
    package let alignment: RowLineAlignment
    /// The baseline from the row's top, drawn on the nearest backing pixel: the history keys notice's shared one, a room
    /// intro's on Slack's.
    package let baseline: CGFloat?

    /// An optional font resolved at the current transcript scale.
    private let scaledFont: NSFont?

    /// The same font used for measurement and painting.
    package var font: NSFont { scaledFont ?? style.font }

    /// The ink width, before padding, when fitting the line already measured it.
    let measuredWidth: CGFloat?

    /// A line from its parts.
    package init(
        text: String, frame: NSRect, style: RowLineStyle, alignment: RowLineAlignment = .leading,
        baseline: CGFloat? = nil, font: NSFont? = nil, measuredWidth: CGFloat? = nil
    ) {
        self.text = text
        self.frame = frame
        self.style = style
        self.alignment = alignment
        self.baseline = baseline
        self.measuredWidth = measuredWidth
        scaledFont = font.flatMap { $0 == style.font ? nil : $0 }
    }

    /// The ink currently resolved for the row's text role.
    package var ink: NSColor { style.color }
    /// A continuation's gutter time is visible only while the row is revealed.
    package var showsOnReveal: Bool { style == .gutterTime }
    /// Keep the end of a filename visible when the card cannot fit its whole title.
    package var truncatesInMiddle: Bool { style == .fileTitle }
    /// Retains the resolved font when the canvas reflects the frame.
    package func placed(at frame: CGRect) -> RowLine {
        RowLine(text: text, frame: frame, style: style, alignment: alignment, baseline: baseline, font: scaledFont)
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
    /// A room intro's name after its glyph, in 28 pt Black `bodyText` (Slack's channel foreword title).
    case roomIntroTitle
    /// A room intro's sentence (Slack's foreword description).
    case roomIntroSentence
    /// The room's name in that sentence, in Bold.
    case roomIntroName
    /// The person who created the room, named in that sentence as Slack's member mention: the sentence's size and
    /// weight in the link colour, on the mention pill.
    case roomIntroMention
    /// A file card's name.
    case fileTitle
    /// A removed message's sentence, in the body's size and `metaText` (Slack's tombstone, `messages/020`).
    case tombstone
    /// A live call row's LIVE badge: 11 pt Bold white on `callLiveBadge` (`huddles/038`).
    case liveBadge
    /// A poll's question (`pollQuestion`, C44).
    case pollQuestion
    /// A poll's hint and footer ("Choose one", "7 votes") in `metaText` (`pollHint`).
    case pollHint
    /// The "Pinned by …" line over a pinned message (`pinnedLabel`).
    case pinnedLabel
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
        case .reaction: FabricFont.font(.reactionCountLabel)
        case .ownReaction: FabricFont.font(.ownReactionCountLabel)
        case .failure: FabricFont.font(.failureLine)
        case .introTitle: FabricFont.font(.introTitle)
        case .introPersonTitle: FabricFont.font(.introPersonTitle)
        case .introSentence: FabricFont.font(.messageBody)
        case .introButton: FabricFont.font(.introButton)
        case .roomIntroTitle: FabricFont.font(.roomIntroTitle)
        case .roomIntroSentence, .roomIntroMention: FabricFont.font(.roomIntroSentence)
        case .roomIntroName: FabricFont.font(.roomIntroName)
        case .fileTitle: FabricFont.font(.fileCardTitle)
        case .tombstone: FabricFont.font(.messageBody)
        case .liveBadge: FabricFont.font(size: 11, weight: .bold, design: .standard)
        case .pollQuestion: FabricFont.font(.pollQuestion)
        case .pollHint, .pollFailure: FabricFont.font(.pollHint)
        case .pollOption: FabricFont.font(.pollOption)
        case .pollOptionChosen: FabricFont.font(size: FabricFont.font(.pollOption).pointSize, weight: .semibold, design: .standard)
        case .pollOptionWinner: FabricFont.font(size: FabricFont.font(.pollOption).pointSize, weight: .bold, design: .standard)
        case .pollCount: FabricFont.font(.pollCount)
        case .pinnedLabel: FabricFont.font(.pinnedLabel)
        }
    }

    /// The colour, resolved at draw time for the current appearance.
    package var color: NSColor {
        switch self {
        case .sender: FabricColor.color(.nameText)
        case .notice, .introPersonTitle: FabricColor.color(.bodyText)
        case .introSentence: FabricColor.color(.introSentenceText)
        case .introButton: FabricColor.color(.nameText)
        case .roomIntroTitle: FabricColor.color(.bodyText)
        case .roomIntroSentence, .roomIntroName: FabricColor.color(.roomIntroText)
        case .separator: FabricColor.color(.bodyText)
        case .secondary, .gutterTime, .summary, .placeholder, .status, .fileName, .tombstone: FabricColor.color(.metaText)
        case .marker: FabricColor.color(.newLine)
        case .link, .mention, .roomIntroMention: FabricColor.color(.link)
        case .reaction: FabricColor.color(.reactionCountOther)
        case .ownReaction: FabricColor.color(.reactionCountOwn)
        case .failure: FabricColor.color(.failure)
        case .liveBadge: FabricColor.color(.onPrimary)
        case .introTitle: FabricColor.color(.nameText)
        case .fileTitle: FabricColor.color(.bodyText)
        case .pollQuestion, .pollOption, .pollOptionChosen, .pollOptionWinner: FabricColor.color(.bodyText)
        case .pollHint, .pollCount: FabricColor.color(.metaText)
        case .pinnedLabel: FabricColor.color(.pinnedLabel)
        case .pollFailure: FabricColor.color(.failure)
        }
    }
}

/// One mark a row draws under its texts: a filled or edged shape in a colour role, or a symbol.
nonisolated package struct RowMark: TranscriptInkMark {
    /// The shape of the hover fill drawn over a row's tint while the row is hovered or selected.
    package static let hoverFill = Shape.rounded(radius: 0, fill: .messageRowHover, edge: nil)
    /// What the mark is.
    package enum Shape: Equatable {
        /// A rounded rectangle filled with `fill` and edged with `edge` (1 pt), either of which may be absent.
        case rounded(radius: CGFloat, fill: ColourRole?, edge: ColourRole?)
        /// The local photo shown while its upload is in progress.
        case upload(CGImage, radius: CGFloat)
        /// A symbol drawn as a template in `colour`, centred in the frame.
        case symbol(SymbolName, size: CGFloat, weight: LatoWeight, colour: ColourRole)
        /// One of Slack's glyphs `width` wide in `colour`, centred in the frame: a call row's outlined headphones.
        case slackGlyph(SlackGlyph, width: CGFloat, colour: ColourRole)
        /// A ring inside the frame, its stroke `width` wide in `colour` (an away presence mark, C29).
        case ring(width: CGFloat, colour: ColourRole)
        /// Slack's filled collapse caret on a `side` point canvas in `colour`, centred in the frame.
        case collapseCaret(side: CGFloat, colour: ColourRole)
        /// Slack's filled tack on a `side` point canvas in `colour`, centred in the frame: a pinned label's.
        case pinTack(side: CGFloat, colour: ColourRole)
        /// Slack's Acrobat mark on a `side` point canvas in `colour`, filling the frame: a PDF card's tile.
        case pdfMark(side: CGFloat, colour: ColourRole)
        /// Slack's trash on a `side` point canvas in `colour`, centred in the frame: a deleted message's tile.
        case trash(side: CGFloat, colour: ColourRole)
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

    /// The hover fill drawn only while a thread root is hovered or selected.
    package var showsOnReveal: Bool { shape == Self.hoverFill }

    /// Retains the artwork when the canvas reflects the frame.
    package func placed(at frame: CGRect) -> RowMark { RowMark(frame: frame, shape: shape) }

    /// Resolves the app's symbol and color roles for the component's drawing pass.
    @MainActor
    package var paint: TranscriptMarkPaint {
        switch shape {
        case .rounded(let radius, let fill, let edge):
            .rounded(radius: radius, fill: fill.map(FabricColor.color), edge: edge.map(FabricColor.color))
        case .upload(let picture, let radius):
            .picture(picture, radius: radius)
        case .slackGlyph(let glyph, let width, let colour):
            .glyph(size: glyph.size(width: width), ink: FabricColor.color(colour)) { context, rect in
                glyph.draw(in: context, rect: rect)
            }
        case .ring(let width, let colour):
            .ring(width: width, ink: FabricColor.color(colour))
        case .symbol(let name, let size, let weight, let colour):
            .symbol(FabricSymbol.image(SymbolUse(name, size, weight)), ink: FabricColor.color(colour))
        case .collapseCaret(let side, let colour):
            .symbol(IconOutline.caretDownFilled.image(side: side), ink: FabricColor.color(colour))
        case .pinTack(let side, let colour):
            .symbol(IconOutline.pinTack.image(side: side), ink: FabricColor.color(colour))
        case .trash(let side, let colour):
            .symbol(IconOutline.trash.image(side: side), ink: FabricColor.color(colour))
        case .pdfMark(let side, let colour):
            .symbol(IconOutline.pdfMark.image(side: side), ink: FabricColor.color(colour))
        }
    }
}
