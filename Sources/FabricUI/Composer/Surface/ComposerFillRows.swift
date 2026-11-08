package import AppKit
internal import FabricCore
internal import FabricStrings

/// The notice row (DESIGN.md 3.11.8): `exclamationmark.triangle.fill` 12 pt in `warningGlyph`, then one or two
/// sentences in 12.5 pt `glassLabel`, on `glassFill`. Never red, never a banner outside the composer.
package final class ComposerNoticeRow: ComposerFillView {
    /// The triangle.
    private let glyph = NSImageView()
    /// The sentence.
    package let sentence = NSTextField(wrappingLabelWithString: "")

    /// An empty notice row.
    package init() {
        super.init(fill: .glassFill, radius: ComposerLayout.radius - ComposerLayout.fillInset)
        glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 12))
        glyph.contentTintColor = FabricColor.color(.warningGlyph)
        sentence.font = FabricFont.font(.composerFillRow)
        sentence.textColor = FabricColor.color(.glassLabel)
        sentence.maximumNumberOfLines = 2
        sentence.lineBreakMode = .byTruncatingTail
        sentence.setAccessibilityRole(.staticText)
        addSubview(glyph)
        addSubview(sentence)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text`.
    package func show(_ text: String) {
        sentence.stringValue = text
        sentence.setAccessibilityLabel(text)
        needsLayout = true
    }

    /// How many lines the sentence takes at the row's `width`: one or two.
    package func lines(forWidth width: CGFloat) -> Int {
        let textWidth = max(width - Self.textLeading - 10, 1)
        let height = sentence.attributedStringValue.boundingRect(with: CGSize(width: textWidth, height: 1_000), options: [.usesLineFragmentOrigin]).height
        return height > 20 ? 2 : 1
    }

    /// The text's leading edge.
    private static let textLeading: CGFloat = 28

    /// The triangle 10 pt in, the sentence after it, centred in the row.
    override package func layout() {
        super.layout()
        glyph.frame = CGRect(x: 10, y: (bounds.height - 14) / 2, width: 14, height: 14)
        let textWidth = max(bounds.width - Self.textLeading - 10, 0)
        let height = sentence.attributedStringValue.boundingRect(with: CGSize(width: textWidth, height: 1_000), options: [.usesLineFragmentOrigin]).height.rounded(.up)
        sentence.frame = CGRect(x: Self.textLeading, y: (bounds.height - height) / 2, width: textWidth, height: height)
    }
}

/// The reply row (DESIGN.md 3.11.8): `arrowshape.turn.up.left` 13 pt, "Replying to Ava Chen" over a one-line quote, and
/// a 24 pt ✕ cell labelled "Cancel Reply", on `glassFill`.
package final class ComposerReplyRow: ComposerFillView {
    /// The arrow.
    private let glyph = NSImageView()
    /// "Replying to Ava Chen".
    private let title = NSTextField(labelWithString: "")
    /// The quote.
    private let quote = NSTextField(labelWithString: "")
    /// The ✕.
    package let close = ComposerSymbolButton(symbol: SymbolUse(.xmark, 12), tint: .glassSecondary, label: L10n.composerCancelReply())
    /// The preview shown, if any.
    package private(set) var preview: ComposerReplyPreview?
    /// Whether the row names a thread the message goes into (Reply in Thread) rather than a message replied to.
    package private(set) var inThread = false

    /// An empty reply row.
    package init() {
        super.init(fill: .glassFill, radius: ComposerLayout.radius - ComposerLayout.fillInset)
        glyph.image = FabricSymbol.image(SymbolUse(.arrowshapeTurnUpLeft, 13))
        glyph.contentTintColor = FabricColor.color(.glassSecondary)
        title.lineBreakMode = .byTruncatingTail
        quote.font = FabricFont.font(.composerFillQuote)
        quote.textColor = FabricColor.color(.glassSecondary)
        quote.lineBreakMode = .byTruncatingTail
        quote.maximumNumberOfLines = 1
        for view in [glyph, title, quote, close] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `preview`: "Replying to Ava Chen" over its quote, or "Replying in thread to Ava Chen" over the thread's
    /// first message when `inThread`.
    package func show(_ preview: ComposerReplyPreview, inThread: Bool = false) {
        guard preview != self.preview || inThread != self.inThread else {
            return
        }
        self.preview = preview
        self.inThread = inThread
        let font = FabricFont.font(.composerFillRow)
        let bold = FabricFont.font(size: font.pointSize, weight: .semibold, design: .standard)
        let text: NSMutableAttributedString
        glyph.image = FabricSymbol.image(SymbolUse(inThread ? .bubbleLeftAndTextBubbleRight : .arrowshapeTurnUpLeft, 13))
        if let sender = preview.sender {
            let sentence = inThread ? L10n.composerReplyingInThread(name: sender) : L10n.composerReplyingTo(name: sender)
            text = NSMutableAttributedString(string: sentence, attributes: [.font: font, .foregroundColor: FabricColor.color(.glassSecondary)])
            let name = (sentence as NSString).range(of: sender.revealForDisplay())
            if name.location != NSNotFound {
                text.addAttributes([.font: bold, .foregroundColor: FabricColor.color(.glassLabel)], range: name)
            }
        } else {
            text = NSMutableAttributedString(string: "")
        }
        title.attributedStringValue = text
        quote.stringValue = preview.quote
        setAccessibilityLabel([text.string, preview.quote].filter { !$0.isEmpty }.joined(separator: ": "))
        needsLayout = true
    }

    /// The arrow 10 pt in; the title and quote 8 pt after it; the ✕ 6 pt from the trailing edge.
    override package func layout() {
        super.layout()
        glyph.frame = CGRect(x: 10, y: (bounds.height - 16) / 2, width: 16, height: 16)
        close.frame = CGRect(x: bounds.width - 6 - 24, y: (bounds.height - 24) / 2, width: 24, height: 24)
        let leading = glyph.frame.maxX + 8
        let width = max(close.frame.minX - 8 - leading, 0)
        let hasTitle = !title.stringValue.isEmpty
        title.isHidden = !hasTitle
        if hasTitle {
            title.frame = CGRect(x: leading, y: 5, width: width, height: 16)
            quote.frame = CGRect(x: leading, y: 22, width: width, height: 17)
        } else {
            quote.frame = CGRect(x: leading, y: (bounds.height - 17) / 2, width: width, height: 17)
        }
    }
}

/// The formatting row (DESIGN.md 3.11.8, `composer/016`): the Format menu's items as 26 x 24 pt cells with 15 pt
/// symbols, grouped by 1 x 16 pt hairlines, on `glassFill`. A format covering the selection shows its cell pressed with
/// its symbol in `glassLabel`; while the text field doesn't have the keyboard focus every symbol dims to
/// `disabledGlyph`.
package final class ComposerFormattingRow: ComposerFillView {
    /// The cells, in order.
    package private(set) var cells: [ComposerSymbolButton] = []
    /// The formats shown pressed.
    package private(set) var active: Set<ComposerFormat> = []
    /// Whether the text field has the keyboard focus.
    package private(set) var focused = true
    /// The hairlines between groups.
    private var separators: [ComposerFillView] = []
    /// Where each group starts in `cells`.
    private static let groupStarts: Set<Int> = [4, 5, 7, 8]

    /// The row's cells and what each does.
    package static let items: [ComposerFormat] = [.bold, .italic, .underline, .strikethrough, .link, .bulletedList, .numberedList, .quote, .inlineCode, .codeBlock]

    /// A row whose cells send their actions to `target`.
    package init(target: AnyObject?, action: Selector) {
        super.init(fill: .glassFill, radius: ComposerLayout.radius - ComposerLayout.fillInset)
        for (index, item) in Self.items.enumerated() {
            if Self.groupStarts.contains(index) {
                let line = ComposerFillView(fill: .hairline, radius: 0)
                separators.append(line)
                addSubview(line)
            }
            let cell = ComposerSymbolButton(symbol: SymbolUse(item.symbol, 15), tint: .glassSecondary, label: item.label)
            cell.tag = index
            cell.target = target
            cell.action = action
            cells.append(cell)
            addSubview(cell)
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `active` pressed, and every cell dimmed unless the text field is `focused`.
    package func show(active: Set<ComposerFormat>, focused: Bool) {
        self.active = active
        self.focused = focused
        for (index, cell) in cells.enumerated() {
            let on = active.contains(Self.items[index])
            cell.isOn = on
            cell.tint = focused ? (on ? .glassLabel : .glassSecondary) : .disabledGlyph
            cell.setAccessibilityValue(on ? "on" : "off")
        }
    }

    /// The cells from 6 pt in, a hairline with 4 pt either side between groups.
    override package func layout() {
        super.layout()
        var x: CGFloat = 6
        var separator = 0
        for (index, cell) in cells.enumerated() {
            if Self.groupStarts.contains(index), separators.indices.contains(separator) {
                x += 4
                separators[separator].frame = CGRect(x: x, y: (bounds.height - 16) / 2, width: 1, height: 16)
                separator += 1
                x += 5
            }
            cell.frame = CGRect(x: x, y: (bounds.height - 24) / 2, width: 26, height: 24)
            x += 26 + 2
        }
    }
}

/// One cell of the formatting row: a Format menu item.
nonisolated package enum ComposerFormat: Sendable, Equatable, CaseIterable {
    /// Bold, ⌘B.
    case bold
    /// Italic, ⌘I.
    case italic
    /// Underline, ⌘U.
    case underline
    /// Strikethrough, ⇧⌘X.
    case strikethrough
    /// Add Link…, ⌘K.
    case link
    /// Bulleted List.
    case bulletedList
    /// Numbered List.
    case numberedList
    /// Quote.
    case quote
    /// Inline Code, ⌥⌘K.
    case inlineCode
    /// Code Block.
    case codeBlock

    /// The cell's symbol.
    package var symbol: SymbolName {
        switch self {
        case .bold: .bold
        case .italic: .italic
        case .underline: .underline
        case .strikethrough: .strikethrough
        case .link: .link
        case .bulletedList: .listBullet
        case .numberedList: .listNumber
        case .quote: .textQuote
        case .inlineCode: .chevronLeftForwardslashChevronRight
        case .codeBlock: .curlybracesSquare
        }
    }

    /// The cell's name and key, its tooltip and VoiceOver label.
    package var label: String {
        switch self {
        case .bold: L10n.composerFormatBold()
        case .italic: L10n.composerFormatItalic()
        case .underline: L10n.composerFormatUnderline()
        case .strikethrough: L10n.composerFormatStrikethrough()
        case .link: L10n.composerFormatLink()
        case .bulletedList: L10n.composerFormatBulleted()
        case .numberedList: L10n.composerFormatNumbered()
        case .quote: L10n.composerFormatQuote()
        case .inlineCode: L10n.composerFormatInlineCode()
        case .codeBlock: L10n.composerFormatCodeBlock()
        }
    }
}
