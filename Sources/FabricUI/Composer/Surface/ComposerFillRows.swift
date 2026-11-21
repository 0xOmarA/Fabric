package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricStrings

/// The notice row (DESIGN.md 3.11.8): a context band at the top of the message box, as Slack attaches its context rows,
/// with `exclamationmark.triangle.fill` in `warningGlyph`, then one or two sentences in 13 pt `composerText`. Never red,
/// never a banner outside the composer.
package final class ComposerNoticeRow: ComposerBandView {
    /// The triangle.
    private let glyph = NSImageView()
    /// The sentence.
    package let sentence = NSTextField(wrappingLabelWithString: "")

    /// An empty notice row.
    package init() {
        super.init(ruled: true)
        glyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 13))
        glyph.contentTintColor = FabricColor.color(.warningGlyph)
        sentence.font = FabricFont.font(.composerFillQuote)
        sentence.textColor = FabricColor.color(.composerText)
        sentence.maximumNumberOfLines = 2
        sentence.lineBreakMode = .byTruncatingTail
        sentence.setVoiceOverRole(.staticText)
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
        sentence.setVoiceOverLabel(text)
        needsLayout = true
    }

    /// How many lines the sentence takes at the row's `width`: one or two.
    package func lines(forWidth width: CGFloat) -> Int {
        let textWidth = max(width - Self.textLeading - ComposerLayout.textInset, 1)
        let height = sentence.attributedStringValue.boundingRect(with: CGSize(width: textWidth, height: 1_000), options: [.usesLineFragmentOrigin]).height
        return height > 20 ? 2 : 1
    }

    /// The text's leading edge: after the triangle, which sits at the text's inset.
    private static let textLeading: CGFloat = ComposerLayout.textInset + 16 + 8

    /// The triangle at the text's inset, the sentence after it, centred above the rule; measured from the leading edge.
    override package func layout() {
        super.layout()
        let inner = bounds.height - 1
        glyph.frame = CGRect(x: ComposerLayout.textInset, y: (inner - 16) / 2, width: 16, height: 16)
        let textWidth = max(bounds.width - Self.textLeading - ComposerLayout.textInset, 0)
        let height = sentence.attributedStringValue.boundingRect(with: CGSize(width: textWidth, height: 1_000), options: [.usesLineFragmentOrigin]).height.rounded(.up)
        sentence.frame = CGRect(x: Self.textLeading, y: ((inner - height) / 2).rounded(), width: textWidth, height: height)
        LayoutMirror(self).apply(to: [glyph, sentence])
    }
}

/// The reply row (DESIGN.md 3.11.8): a context band at the top of the message box with `arrowshape.turn.up.left`,
/// "Replying to Ava Chen" (the name bold) over a one-line quote, and a 24 pt ✕ cell labelled "Cancel Reply". Slack has no
/// rich replies; the row takes the place and look of the context rows Slack attaches to its box.
package final class ComposerReplyRow: ComposerBandView {
    /// The app-local cancel action registered with the window's key loop.
    package let close = ComposerSymbolButton(symbol: SymbolUse(.xmark, 12), tint: .composerGlyph, label: L10n.composerCancelReply())
    /// The shared C56 content, including the media preview.
    package let content: ComposerReplyContent
    /// The preview shown, if any.
    package private(set) var preview: ComposerReplyPreview?
    /// Whether the row names a thread the message goes into (Reply in Thread) rather than a message replied to.
    package private(set) var inThread = false

    /// An empty reply row.
    package init() {
        content = ComposerReplyContent(
            close: close, quoteFont: FabricFont.font(.composerFillQuote), quoteInk: FabricColor.color(.glassSecondary),
            glyphInk: FabricColor.color(.composerGlyph))
        super.init(ruled: true)
        addSubview(content)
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
        let font = FabricFont.font(size: ComposerReplyMetrics.titleSize, weight: .regular, design: .standard)
        let nameFont = FabricFont.font(size: ComposerReplyMetrics.titleSize, weight: .semibold, design: .standard)
        let text: NSMutableAttributedString
        let glyph = FabricSymbol.image(SymbolUse(
            inThread ? .bubbleLeftAndTextBubbleRight : .arrowshapeTurnUpLeft, ComposerReplyMetrics.glyphSide))
        if let sender = preview.sender {
            let sentence = inThread ? L10n.composerReplyingInThread(name: sender) : L10n.composerReplyingTo(name: sender)
            text = NSMutableAttributedString(string: sentence, attributes: [.font: font, .foregroundColor: FabricColor.color(.glassLabel)])
            let name = (sentence as NSString).range(of: sender.revealForDisplay())
            if name.location != NSNotFound {
                text.addAttribute(.font, value: nameFont, range: name)
            }
        } else {
            text = NSMutableAttributedString(string: "")
        }
        content.show(glyph: glyph, title: text, quote: preview.quote, thumbnail: preview.thumbnail)
    }

    /// Fits the shared content inside the context band.
    override package func layout() {
        super.layout()
        content.frame = bounds
    }
}

/// The formatting bar (DESIGN.md 3.11.8, Slack's toolbar: `composer/016`, `composer/018`, the owner's
/// `02-dm-composer-dark`): Slack's band across the top of the box with the Format menu's items as 28 pt cells 4 pt apart,
/// grouped as Slack groups them by 1 x 20 pt rules: Bold, Italic, Underline, Strikethrough | Add Link, Numbered List,
/// Bulleted List | Quote, Inline Code, Code Block. While the field has the keyboard focus the glyphs are
/// `composerFormatGlyph` and a format covering the selection shows its cell pressed in `composerText`; without the
/// focus every glyph greys to `composerGlyphIdle`, as Slack greys its bar. Cells that don't fit the box's width go into
/// a "More Formatting" menu at the bar's end. The edit box (C61, `message-actions/033`) shows the same bar along its top.
package final class ComposerFormattingRow: ComposerBandView {
    /// How a row draws and orders its cells.
    package struct Style: Sendable {
        /// The cells' formats, in order.
        package let formats: [ComposerFormat]
        /// Where each group starts in `formats`; a rule stands before each.
        package let groupStarts: Set<Int>
        /// The first cell's leading edge.
        package let leading: CGFloat
        /// A cell's size.
        package let cell: CGSize
        /// Between cells of one group.
        package let gap: CGFloat
        /// The space either side of a rule.
        package let ruleGap: CGFloat
        /// The row's band, or `nil` where the row lies on a band of its host's.
        package let band: ColourRole?
        /// A pressed cell's fill.
        package let pressed: ColourRole
        /// The glyphs' size as a share of the message box's bar's.
        package let glyphScale: CGFloat

        /// The message box's bar.
        package static let bar = Style(
            formats: ComposerFormattingRow.items, groupStarts: ComposerFormattingRow.groupStarts, leading: ComposerLayout.formattingLeading,
            cell: CGSize(width: ComposerLayout.cell, height: ComposerLayout.cell), gap: ComposerLayout.cellGap, ruleGap: ComposerLayout.formattingRuleGap,
            band: .composerBand, pressed: .glassFill, glyphScale: 1)
    }

    /// The row's style.
    package let style: Style
    /// The cells, in order.
    package private(set) var cells: [ComposerSymbolButton] = []
    /// The formats shown pressed.
    package private(set) var active: Set<ComposerFormat> = []
    /// Whether the text field has the keyboard focus.
    package private(set) var focused = true
    /// The rules between groups.
    private var separators: [ComposerFillView] = []
    /// The rule before the "More Formatting" cell in a row with rules, which Slack keeps when it cuts its bar
    /// (`B I U S | link ol ul | ⋯`).
    package let moreRule = ComposerFillView(fill: .composerEdge, radius: 0)
    /// The cell holding the items that don't fit.
    package let more: ComposerSymbolButton
    /// The cells' action and target, which the overflow menu's items share.
    private weak var target: AnyObject?
    /// The cells' action.
    private let action: Selector
    /// Where each group starts in the message box's bar.
    package static let groupStarts: Set<Int> = [4, 7]

    /// The message box's bar's cells and what each does, in Slack's order.
    package static let items: [ComposerFormat] = [.bold, .italic, .underline, .strikethrough, .link, .numberedList, .bulletedList, .quote, .inlineCode, .codeBlock]

    /// The formats of the row's cells, in order; a cell's tag is its index here.
    package var formats: [ComposerFormat] {
        style.formats
    }

    /// A row in `style` whose cells send their actions to `target`.
    package init(target: AnyObject?, action: Selector, style: Style = .bar) {
        self.target = target
        self.action = action
        self.style = style
        shownCount = style.formats.count
        more = ComposerSymbolButton(symbol: SymbolUse(.ellipsis, (15 * style.glyphScale).rounded()), tint: .composerFormatGlyph, label: L10n.composerMoreFormatting())
        super.init(ruled: false)
        fill = style.band
        for (index, item) in style.formats.enumerated() {
            if style.groupStarts.contains(index) {
                let line = ComposerFillView(fill: .composerEdge, radius: 0)
                separators.append(line)
                addSubview(line)
            }
            let symbol = SymbolUse(item.symbol, (item.cellSize * style.glyphScale).rounded())
            let cell = ComposerSymbolButton(symbol: symbol, tint: .composerFormatGlyph, label: item.label)
            if let drawn = ComposerFormatGlyph.image(for: item) {
                if style.glyphScale != 1, let scaled = drawn.copy() as? NSImage {
                    scaled.size = CGSize(width: drawn.size.width * style.glyphScale, height: drawn.size.height * style.glyphScale)
                    cell.image = scaled
                } else {
                    cell.image = drawn
                }
            }
            cell.pressedFill = style.pressed
            cell.tag = index
            cell.target = target
            cell.action = action
            cells.append(cell)
            addSubview(cell)
        }
        more.target = self
        more.action = #selector(openMore(_:))
        more.isHidden = true
        moreRule.isHidden = true
        addSubview(moreRule)
        addSubview(more)
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `active` pressed, and every cell greyed unless the text field is `focused`.
    package func show(active: Set<ComposerFormat>, focused: Bool) {
        self.active = active
        self.focused = focused
        for (index, cell) in cells.enumerated() {
            let on = active.contains(style.formats[index])
            cell.isOn = on
            cell.tint = focused ? (on ? .composerText : .composerFormatGlyph) : .composerGlyphIdle
            cell.setVoiceOverValue(on ? "on" : "off")
        }
        more.tint = focused ? .composerFormatGlyph : .composerGlyphIdle
    }

    /// The cells shown in the row; the rest wait in the "More Formatting" menu.
    package private(set) var shownCount: Int

    /// The shared strip lays out native formatting actions, separators and the overflow menu.
    override package func layout() {
        super.layout()
        shownCount = ComposerActionStrip.placeFormatting(
            in: bounds, buttons: cells, separators: separators, more: more, moreRule: moreRule, groups: style.groupStarts,
            leading: style.leading, cell: style.cell, gap: style.gap, ruleGap: style.ruleGap, band: style.band != nil,
            direction: userInterfaceLayoutDirection)
    }

    /// The menu of the items that don't fit, each doing what its cell does and showing the glyph its cell draws.
    package func moreMenu() -> NSMenu {
        let menu = NSMenu()
        for index in shownCount..<cells.count {
            let format = style.formats[index]
            let item = NSMenuItem(title: format.label, action: action, keyEquivalent: "")
            item.target = target
            item.tag = index
            item.image = ComposerFormatGlyph.image(for: format) ?? FabricSymbol.image(SymbolUse(format.symbol, 15))
            menu.addItem(item)
        }
        return menu
    }

    /// Opens the menu under the "More Formatting" cell.
    @objc private func openMore(_ sender: Any?) {
        moreMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.height + 4), in: more)
    }
}

/// Slack's own glyphs for the two formats SF Symbols has no match for, drawn as templates the cell tints: Quote, a bar
/// beside three lines (the middle one longer), and Code Block, "</>" breaking the top left corner of a rounded frame.
@MainActor
enum ComposerFormatGlyph {
    /// The glyph's canvas, Slack's 16 pt icon box.
    static let side: CGFloat = 16
    /// The stroke, Slack's at 1x.
    static let stroke: CGFloat = 1.3

    /// The drawn glyph for `format`, or `nil` where the cell keeps its SF Symbol.
    static func image(for format: ComposerFormat) -> NSImage? {
        switch format {
        case .quote: template(drawQuote)
        case .codeBlock: template(drawCodeBlock)
        default: nil
        }
    }

    /// A template image drawn by `draw` in a flipped 16 pt canvas.
    private static func template(_ draw: @escaping () -> Void) -> NSImage {
        let image = NSImage(size: CGSize(width: side, height: side), flipped: true) { _ in
            FabricColor.color(.composerGlyph).setStroke()
            draw()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The bar from top to bottom and three lines beside it: short, long, short.
    private static func drawQuote() {
        let path = NSBezierPath()
        path.lineWidth = stroke
        path.lineCapStyle = .butt
        path.move(to: CGPoint(x: 2.5, y: 1))
        path.line(to: CGPoint(x: 2.5, y: 15))
        for (y, length) in [(2.75, 8.5), (8, 11.0), (13.25, 8.5)] as [(CGFloat, CGFloat)] {
            path.move(to: CGPoint(x: 5.5, y: y))
            path.line(to: CGPoint(x: 5.5 + length, y: y))
        }
        path.stroke()
    }

    /// "</>" at the top left, and the frame round the rest: from after the "</>" along the top, down the right side,
    /// along the bottom and up the left side to under the "</>".
    private static func drawCodeBlock() {
        let code = NSBezierPath()
        code.lineWidth = stroke
        code.lineJoinStyle = .round
        code.move(to: CGPoint(x: 3.5, y: 1.5))
        code.line(to: CGPoint(x: 1, y: 4))
        code.line(to: CGPoint(x: 3.5, y: 6.5))
        code.move(to: CGPoint(x: 6.75, y: 0.5))
        code.line(to: CGPoint(x: 5, y: 7.5))
        code.move(to: CGPoint(x: 8.25, y: 1.5))
        code.line(to: CGPoint(x: 10.75, y: 4))
        code.line(to: CGPoint(x: 8.25, y: 6.5))
        code.stroke()
        let frame = NSBezierPath()
        frame.lineWidth = stroke
        frame.lineJoinStyle = .round
        let radius: CGFloat = 1.5
        frame.move(to: CGPoint(x: 12.5, y: 2.5))
        frame.line(to: CGPoint(x: 15 - radius, y: 2.5))
        frame.appendArc(from: CGPoint(x: 15, y: 2.5), to: CGPoint(x: 15, y: 2.5 + radius), radius: radius)
        frame.line(to: CGPoint(x: 15, y: 14.5 - radius))
        frame.appendArc(from: CGPoint(x: 15, y: 14.5), to: CGPoint(x: 15 - radius, y: 14.5), radius: radius)
        frame.line(to: CGPoint(x: 1.5 + radius, y: 14.5))
        frame.appendArc(from: CGPoint(x: 1.5, y: 14.5), to: CGPoint(x: 1.5, y: 14.5 - radius), radius: radius)
        frame.line(to: CGPoint(x: 1.5, y: 9.5))
        frame.stroke()
    }
}

/// One cell of the formatting row: a Format menu item, with Slack's key for it (DESIGN.md 3.11.12).
nonisolated package enum ComposerFormat: Sendable, Equatable, CaseIterable {
    /// Bold, ⌘B.
    case bold
    /// Italic, ⌘I.
    case italic
    /// Underline, ⌘U.
    case underline
    /// Strikethrough, ⇧⌘X.
    case strikethrough
    /// Add Link…, ⇧⌘U.
    case link
    /// Bulleted List, ⇧⌘8.
    case bulletedList
    /// Numbered List, ⇧⌘7.
    case numberedList
    /// Quote, ⇧⌘9.
    case quote
    /// Inline Code, ⇧⌘C.
    case inlineCode
    /// Code Block, ⌥⇧⌘C.
    case codeBlock

    /// Slack's key for the format: its Format menu item's key equivalent, which reaches the box with the keyboard through
    /// the responder chain. ⇧⌘U is also Conversation › Mark as Read and Mark as Unread: while a box has the keyboard it
    /// adds a link, as in Slack (the box takes that one key before the menu bar does), and anywhere else it marks the
    /// conversation.
    package var keyEquivalent: MenuKeyEquivalent {
        switch self {
        case .bold: MenuKeyEquivalent("b", [.command])
        case .italic: MenuKeyEquivalent("i", [.command])
        case .underline: MenuKeyEquivalent("u", [.command])
        case .strikethrough: MenuKeyEquivalent("x", [.command, .shift])
        case .link: ReservedShortcuts.sharedWithTheMessageBox
        case .bulletedList: MenuKeyEquivalent("8", [.command, .shift])
        case .numberedList: MenuKeyEquivalent("7", [.command, .shift])
        case .quote: MenuKeyEquivalent("9", [.command, .shift])
        case .inlineCode: MenuKeyEquivalent("c", [.command, .shift])
        case .codeBlock: MenuKeyEquivalent("c", [.command, .option, .shift])
        }
    }

    /// The format whose key `event` is: its modifiers exactly, and its key by the character the layout gives it without
    /// modifiers or the event's own character, or for a digit by its key's place (Shift turns a digit into a symbol on
    /// most layouts).
    package init?(keyEvent event: NSEvent) {
        let held = MenuModifiers(event.modifierFlags.intersection([.command, .option, .shift, .control]))
        let typed = event.characters(byApplyingModifiers: [])?.lowercased()
        let ignoring = event.charactersIgnoringModifiers?.lowercased()
        let digits: [UInt16: String] = [26: "7", 28: "8", 25: "9"]
        let found = Self.allCases.first { format in
            let key = format.keyEquivalent
            return key.modifiers == held && (typed == key.key || ignoring == key.key || digits[event.keyCode] == key.key)
        }
        guard let found else {
            return nil
        }
        self = found
    }

    /// The cell's symbol size: Slack's letters (B, I, U, S) stand 14 pt tall, a size larger than its other glyphs, and its
    /// "</>" is 16 pt wide.
    package var cellSize: CGFloat {
        switch self {
        case .bold, .italic, .underline, .strikethrough: 19
        case .inlineCode: 11
        default: 15
        }
    }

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
