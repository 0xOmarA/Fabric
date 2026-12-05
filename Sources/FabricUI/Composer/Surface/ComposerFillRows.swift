package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricStrings

/// The reply row (DESIGN.md 3.11.8): a context band at the top of the message box with `arrowshape.turn.up.left`,
/// "Replying to Ava Chen" (the name bold) over a one-line quote, and a 24 pt ✕ cell labelled "Cancel Reply". Slack has no
/// rich replies; the row takes the place and look of the context rows Slack attaches to its box.
package final class ComposerReplyRow: ComposerBandView {
    /// The app-local cancel action registered with the window's key loop.
    package let close = IconButton(symbol: SymbolUse(.xmark, 12), tint: .iconButtonGlyph, label: L10n.composerCancelReply(), shape: .composer)
    /// The shared C56 content, including the media preview.
    package let content: ComposerReplyContent
    /// The preview shown, if any.
    package private(set) var preview: ComposerReplyPreview?
    /// Whether the row names a thread the message goes into (Reply in Thread) rather than a message replied to.
    package private(set) var inThread = false

    /// An empty reply row.
    package init() {
        content = ComposerReplyContent(
            close: close, quoteFont: FabricFont.font(.composerReplyQuote), quoteInk: FabricColor.color(.bodyText),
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
        let glyphName: SymbolName
        if preview.isRemoved {
            glyphName = .trash
        } else {
            glyphName = inThread ? .bubbleLeftAndTextBubbleRight : .arrowshapeTurnUpLeft
        }
        let glyph = FabricSymbol.image(SymbolUse(glyphName, ComposerReplyMetrics.glyphSide))
        if let sender = preview.sender {
            let sentence = inThread ? L10n.composerReplyingInThread(name: sender) : L10n.composerReplyingTo(name: sender)
            // The lead is the quieter context and the quote below it the message's words (A19).
            text = NSMutableAttributedString(string: sentence, attributes: [.font: font, .foregroundColor: FabricColor.color(.metaText)])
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
/// grouped as Slack groups them by `composerRule` rules 1 x 20 pt: Bold, Italic, Underline, Strikethrough | Add Link,
/// Numbered List, Bulleted List | Quote, Inline Code, Code Block. While the field has the keyboard focus the glyphs are
/// `composerFormatGlyph` and a format covering the selection shows its cell pressed in `composerText`; without the
/// focus every glyph greys to `composerFormatQuietGlyph`, as Slack dims its bar, and the rules stay as they are. Cells that don't fit the box's width go into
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
    package private(set) var cells: [IconButton] = []
    /// The formats shown pressed.
    package private(set) var active: Set<ComposerFormat> = []
    /// Whether the text field has the keyboard focus.
    package private(set) var focused = true
    /// The rules between groups.
    private var separators: [ComposerFillView] = []
    /// The rule before the "More Formatting" cell in a row with rules, which Slack keeps when it cuts its bar
    /// (`B I U S | link ol ul | ⋯`).
    package let moreRule = ComposerFillView(fill: .composerRule, radius: 0)
    /// The cell holding the items that don't fit.
    package let more: IconButton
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
        more = IconButton(symbol: SymbolUse(.ellipsis, (15 * style.glyphScale).rounded()), tint: .composerFormatGlyph, label: L10n.composerMoreFormatting(), shape: .composer)
        super.init(ruled: false)
        fill = style.band
        for (index, item) in style.formats.enumerated() {
            if style.groupStarts.contains(index) {
                let line = ComposerFillView(fill: .composerRule, radius: 0)
                separators.append(line)
                addSubview(line)
            }
            let symbol = SymbolUse(item.symbol, (item.cellSize * style.glyphScale).rounded())
            let cell = IconButton(symbol: symbol, tint: .composerFormatGlyph, label: item.label, shape: .composer)
            if let drawn = item.templateGlyph {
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
        ShortcutBindings.shared.observe(self) { [weak self] in self?.refreshShortcutLabels() }
    }

    /// Replaces tooltip keys in place, leaving the accessible names as the action names.
    private func refreshShortcutLabels() {
        for (cell, format) in zip(cells, style.formats) {
            cell.toolTip = format.label
            cell.setVoiceOverLabel(format.commandName)
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `active` pressed, and quieter ink while the text field is unfocused.
    package func show(active: Set<ComposerFormat>, focused: Bool) {
        self.active = active
        self.focused = focused
        for (index, cell) in cells.enumerated() {
            let on = active.contains(style.formats[index])
            cell.isOn = on
            cell.tint = focused ? (on ? .composerText : .composerFormatGlyph) : .composerFormatQuietGlyph
            cell.setVoiceOverValue(on ? "on" : "off")
        }
        more.tint = focused ? .composerFormatGlyph : .composerFormatQuietGlyph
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
            item.image = format.templateGlyph ?? FabricSymbol.image(SymbolUse(format.symbol, 15))
            menu.addItem(item)
        }
        return menu
    }

    /// Whether the row currently shows its formatting overflow.
    var canOpenMore: Bool { !more.isHiddenOrHasHiddenAncestor }

    /// Opens the menu under the "More Formatting" cell.
    @objc func openMore(_ sender: Any?) {
        moreMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: more.bounds.height + 4), in: more)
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

    /// The cell's symbol size: Slack's letters (B, I, U, S) stand 14 pt tall, a size larger than its other glyphs, and its
    /// "</>" is 16 pt wide.
    package var cellSize: CGFloat {
        switch self {
        case .bold, .italic, .underline, .strikethrough: 19
        case .inlineCode: 11
        default: 15
        }
    }

    /// The kit's template when the format supplies its own symbol.
    @MainActor fileprivate var templateGlyph: NSImage? {
        switch self {
        case .quote: ComposerFormattingSymbols.image(.quote)
        case .codeBlock: ComposerFormattingSymbols.image(.codeBlock)
        default: nil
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
    @MainActor
    package var label: String {
        ShortcutCatalog.hint(for: ComposerShortcuts.command(for: self), title: commandName)
    }

    /// The format's localized name, with the old built-in key suffix removed.
    package var commandName: String {
        VoiceOverText.withoutKeys(legacyLabel)
    }

    /// The translated style label, whose historical key suffix is still present in some locales.
    private var legacyLabel: String {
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
