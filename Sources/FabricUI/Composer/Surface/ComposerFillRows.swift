package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricStrings
internal import FabricTextLayout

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
/// grouped as Slack groups them by `composerRule` rules 1 x 20 pt: Bold, Italic, Underline, Strikethrough, Paragraph |
/// Add Link, Numbered List, Bulleted List | Quote, Inline Code, Code Block. Paragraph is Slack's 44 pt pilcrow and
/// chevron, whose menu (`paragraphMenu()`) gives the selected paragraphs a heading or makes them plain. While the field
/// has the keyboard focus the glyphs are `composerFormatGlyph` and a format covering the selection shows its cell pressed
/// in Slack's bright ink; without the focus the other glyphs grey to `composerFormatQuietGlyph`, as
/// Slack dims its bar, an applied format stays bright, and the rules stay as they are. Cells that don't fit the box's
/// width go into a "More Formatting" menu at the bar's end, Paragraph as a submenu. The edit box (C61, `message-actions/033`) shows the same bar along its top.
/// The pointer never lights a cell, focused or not, as Slack's bar draws no hover.
package final class ComposerFormattingRow: ComposerBandView, TooltipStrip {
    /// How a row draws and orders its cells.
    package struct Style: Sendable {
        /// The cells' formats, in order.
        package let formats: [ComposerFormat]
        /// Where each group starts in `formats`; a rule stands before each.
        package let groupStarts: Set<Int>
        /// The first cell's leading edge.
        package let leading: CGFloat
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
        /// Where the Paragraph cell stands: before the format at this index of `formats`; nil for a row without it.
        package let paragraphAt: Int?

        /// Formats alongside the other message actions, on the editor's own background.
        package static let inline = Style(
            formats: ComposerFormattingRow.items, groupStarts: ComposerFormattingRow.groupStarts, leading: 0,
            cell: CGSize(width: 28, height: 28), gap: 4, ruleGap: 6,
            band: nil, pressed: .composerAddFill, glyphScale: 1, paragraphAt: ComposerFormattingRow.paragraphAt)

        /// The message box's bar.
        package static let bar = Style(
            formats: ComposerFormattingRow.items, groupStarts: ComposerFormattingRow.groupStarts, leading: ComposerLayout.formattingLeading,
            cell: CGSize(width: ComposerLayout.cell, height: ComposerLayout.cell), gap: ComposerLayout.cellGap, ruleGap: ComposerLayout.formattingRuleGap,
            band: .composerBand, pressed: .glassFill, glyphScale: 1, paragraphAt: ComposerFormattingRow.paragraphAt)
    }

    /// Where the message box's bar's Paragraph cell stands among its formats: after Strikethrough, before the rule.
    package static let paragraphAt = 4

    package let style: Style
    /// The cells, in order.
    package private(set) var cells: [IconButton] = []
    /// The formats shown pressed.
    package private(set) var active: Set<ComposerFormat> = []
    /// Whether the text field has the keyboard focus.
    var menuOpen = false {
        didSet { show(active: active, focused: focused, paragraph: paragraphStyle) }
    }
    package private(set) var focused = true
    /// The rules between groups.
    private var separators: [ComposerFillView] = []
    /// The rule before the "More Formatting" cell in a row with rules, which Slack keeps when it cuts its bar
    /// (`B I U S | link ol ul | ⋯`).
    package let moreRule = ComposerFillView(fill: .composerRule, radius: 0)
    /// The cell holding the items that don't fit.
    package let more: IconButton
    /// The Paragraph cell, which opens `paragraphMenu()`; nil where the style has none.
    package let paragraph: IconButton?
    /// How much further than the usual gap the row's tooltips stand above it.
    static let tooltipDistance: CGFloat = 8
    /// The paragraph style of the selection, which the Paragraph menu shows chosen.
    package private(set) var paragraphStyle = ComposerParagraphStyle.paragraph
    /// Whether the Paragraph cell shows in the row, not in the "More Formatting" menu.
    package private(set) var paragraphShown = false
    /// The cells' action and target, which the overflow menu's items share.
    private weak var target: AnyObject?
    private let action: Selector
    /// The Paragraph menu items' action, sent to `target` with the chosen style's raw value as the item's tag.
    private let paragraphAction: Selector?
    /// Where each group starts in the message box's bar.
    package static let groupStarts: Set<Int> = [4, 7]

    /// The message box's bar's cells and what each does, in Slack's order.
    package static let items: [ComposerFormat] = [.bold, .italic, .underline, .strikethrough, .link, .numberedList, .bulletedList, .quote, .inlineCode, .codeBlock, .divider]

    /// The formats of the row's cells, in order; a cell's tag is its index here.
    package var formats: [ComposerFormat] {
        style.formats
    }


    /// A row in `style` whose cells send their actions to `target`, and whose Paragraph menu's items send
    /// `paragraphAction`.
    package init(target: AnyObject?, action: Selector, paragraphAction: Selector? = nil, style: Style = .bar) {
        self.target = target
        self.action = action
        self.paragraphAction = paragraphAction
        self.style = style
        shownCount = style.formats.count
        more = IconButton(symbol: SymbolUse(.ellipsis, (15 * style.glyphScale).rounded()), tint: .composerFormatGlyph, label: L10n.composerMoreFormatting(), shape: .composer)
        paragraph = style.paragraphAt.map { _ in
            IconButton(image: ComposerParagraphSymbols.image(.cell), tint: .composerFormatGlyph, label: L10n.composerParagraphMenu(), shape: .composer)
        }
        super.init(ruled: false)
        fill = style.band
        if let paragraph {
            paragraph.slackTooltip = SlackTooltip(L10n.composerParagraphMenu(), delay: style.band == nil ? ComposerToolMotion.tooltipDelay : nil)
            if style.band == nil { paragraph.hoverFill = .listButtonHover }
            paragraph.pressedFill = style.pressed
            paragraph.target = self
            paragraph.action = #selector(openParagraphMenu(_:))
        }
        for (index, item) in style.formats.enumerated() {
            // The Paragraph cell joins the views where it stands, so VoiceOver reaches it after Strikethrough.
            if index == style.paragraphAt, let paragraph {
                addSubview(paragraph)
            }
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
            if style.band == nil { cell.hoverFill = .listButtonHover }
            cell.pressedFill = style.pressed
            cell.tag = index
            cell.target = target
            cell.action = action
            cells.append(cell)
            addSubview(cell)
        }
        if let paragraph, let at = style.paragraphAt, at >= style.formats.count {
            addSubview(paragraph)
        }
        more.target = self
        more.action = #selector(openMore(_:))
        // Slack's formatting row holds its tooltips further above the row than the composer's other tooltips.
        tooltipPlacement = TooltipPlacement(.above, distance: Self.tooltipDistance)
        more.slackTooltip = SlackTooltip(L10n.tooltipMoreFormatting(), delay: style.band == nil ? ComposerToolMotion.tooltipDelay : nil)
        more.isHidden = true
        moreRule.isHidden = true
        addSubview(moreRule)
        addSubview(more)
        refreshShortcutLabels()
        ShortcutBindings.shared.observe(self) { [weak self] in self?.refreshShortcutLabels() }
    }

    /// Replaces tooltip keys in place, leaving the accessible names as the action names.
    private func refreshShortcutLabels() {
        for (cell, format) in zip(cells, style.formats) {
            refreshLabel(cell, format: format)
        }
    }

    private func refreshLabel(_ cell: IconButton, format: ComposerFormat) {
        let editing = format == .link && active.contains(.link)
        let tooltip = editing ? L10n.composerLinkEditTitle() : format.tooltipName
        cell.slackTooltip = ShortcutCatalog.tooltip(for: ComposerShortcuts.command(for: format), title: tooltip)
        if style.band == nil { cell.slackTooltip?.delay = ComposerToolMotion.tooltipDelay }
        cell.setVoiceOverLabel(editing ? L10n.composerFormatEditLink() : format.commandName)
    }

    /// Shows `active` pressed, `paragraph` chosen in the Paragraph menu, and quieter ink while the text field is
    /// unfocused.
    package func show(active: Set<ComposerFormat>, focused: Bool, paragraph: ComposerParagraphStyle = .paragraph) {
        let linkChanged = self.active.contains(.link) != active.contains(.link)
        self.active = active
        self.focused = focused
        let focused = focused && !menuOpen
        paragraphStyle = paragraph
        for (index, cell) in cells.enumerated() {
            if linkChanged, style.formats[index] == .link { refreshLabel(cell, format: .link) }
            let on = active.contains(style.formats[index])
            let unavailable = !style.formats[index].isAvailable(active: active, paragraph: paragraph)
            cell.isEnabled = !unavailable
            // Slack keeps an applied format's glyph bright, its plate only while the editor has the focus.
            cell.isOn = on && focused && !unavailable
            cell.tint = unavailable ? .composerFormatQuietGlyph : on ? .iconButtonGlyphHover : focused ? .composerFormatGlyph : .composerFormatQuietGlyph
            cell.ignoresHover = menuOpen || style.band != nil
            cell.setVoiceOverValue(on ? "on" : "off")
        }
        more.tint = focused ? .composerFormatGlyph : .composerFormatQuietGlyph
        more.ignoresHover = style.band != nil
        self.paragraph?.tint = focused ? .composerFormatGlyph : .composerFormatQuietGlyph
        self.paragraph?.ignoresHover = style.band != nil
        self.paragraph?.setVoiceOverValue(paragraph.title)
        self.paragraph?.image = ComposerParagraphSymbols.image(paragraph.cell)
    }

    /// The format cells shown in the row; the rest wait in the "More Formatting" menu.
    package private(set) var shownCount: Int

    /// The shared strip lays out native formatting actions, the Paragraph cell among them, separators and the overflow
    /// menu.
    override package func layout() {
        super.layout()
        var strip: [NSButton] = cells
        var groups = style.groupStarts
        var widths: [ObjectIdentifier: CGFloat] = [:]
        let at = paragraph == nil ? nil : style.paragraphAt.map { min($0, cells.count) }
        if let paragraph, let at {
            strip.insert(paragraph, at: at)
            groups = Set(style.groupStarts.map { $0 >= at ? $0 + 1 : $0 })
            widths[ObjectIdentifier(paragraph)] = (ComposerLayout.paragraphCell * style.glyphScale).rounded()
        }
        let shown = ComposerActionStrip.placeFormatting(
            in: bounds, buttons: strip, separators: separators, more: more, moreRule: moreRule, groups: groups,
            leading: style.leading, cell: style.cell, gap: style.gap, ruleGap: style.ruleGap, band: style.band != nil,
            direction: userInterfaceLayoutDirection, widths: widths)
        paragraphShown = at.map { shown > $0 } ?? false
        shownCount = shown - (paragraphShown ? 1 : 0)
    }

    /// The Paragraph menu, as Slack's: Paragraph, Big heading, Medium heading and Small heading, each with its glyph,
    /// the selection's style chosen; each item sends the row's paragraph action with its style's raw value as its tag.
    package func paragraphMenu() -> NSMenu {
        let menu = NSMenu()
        for style in ComposerParagraphStyle.allCases {
            let item = NSMenuItem(title: style.title, action: paragraphAction, keyEquivalent: "")
            item.target = target
            item.tag = style.rawValue
            item.image = style.glyph
            item.identifier = MenuCard.option
            item.state = style == paragraphStyle ? .on : .off
            menu.addItem(item)
        }
        return menu
    }

    /// Opens the Paragraph menu over its cell, as Slack opens it over its button.
    @objc func openParagraphMenu(_ sender: Any?) {
        guard let paragraph else { return }
        menuOpen = true
        let card = MenuCard.show(
            paragraphMenu(), from: paragraph, placement: .aboveLeading(ComposerLayout.paragraphMenuLead), least: ComposerLayout.paragraphMenuWidth
        ) { [weak self] _ in
            self?.menuOpen = false
        }
        if card == nil { menuOpen = false }
    }

    /// The menu of the items that don't fit, each doing what its cell does and showing the glyph its cell draws; a
    /// Paragraph cell that doesn't fit comes first, its menu a submenu.
    package func moreMenu(all: Bool = false) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        if paragraph != nil, all || !paragraphShown {
            let item = NSMenuItem(title: L10n.composerParagraphMenu(), action: nil, keyEquivalent: "")
            item.image = ComposerParagraphSymbols.image(.paragraph)
            item.submenu = paragraphMenu()
            menu.addItem(item)
        }
        for index in (all ? 0 : shownCount)..<cells.count {
            let format = style.formats[index]
            let label = format == .link && active.contains(.link)
                ? ShortcutCatalog.hint(for: ComposerShortcuts.command(for: .link), title: L10n.composerFormatEditLink()) : format.label
            let item = NSMenuItem(title: label, action: action, keyEquivalent: "")
            item.target = target
            item.tag = index
            item.isEnabled = cells[index].isEnabled
            item.state = active.contains(format) ? .on : .off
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
    /// Divider, a horizontal line; no key, as in Slack.
    case divider

    /// Inline styles cannot be sent inside a code block. A heading is already bold.
    func isAvailable(active: Set<ComposerFormat>, paragraph: ComposerParagraphStyle) -> Bool {
        if self == .bold && paragraph != .paragraph { return false }
        if active.contains(.inlineCode), self == .bold || self == .italic { return false }
        switch self {
        case .bold, .italic, .underline, .strikethrough, .inlineCode, .link: return !active.contains(.codeBlock)
        case .numberedList, .bulletedList, .quote, .codeBlock, .divider: return true
        }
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

    /// Slack's own glyph for the format.
    @MainActor fileprivate var templateGlyph: NSImage? {
        switch self {
        case .bold: IconOutline.bold.image()
        case .italic: IconOutline.italic.image()
        case .underline: IconOutline.underline.image()
        case .strikethrough: IconOutline.strikethrough.image()
        case .link: IconOutline.link.image()
        case .bulletedList: IconOutline.bulletedList.image()
        case .numberedList: IconOutline.numberedList.image()
        case .quote: IconOutline.quote.image()
        case .inlineCode: IconOutline.inlineCode.image()
        case .codeBlock: IconOutline.codeBlock.image()
        case .divider: IconOutline.divider.image()
        }
    }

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
        case .divider: .minus
        }
    }

    /// The cell's name and key, its tooltip and VoiceOver label.
    @MainActor
    package var label: String {
        ShortcutCatalog.hint(for: ComposerShortcuts.command(for: self), title: commandName)
    }

    /// The name Slack's tooltip gives the format's button.
    package var tooltipName: String {
        switch self {
        case .link: L10n.tooltipFormatLink()
        case .bulletedList: L10n.tooltipFormatBulleted()
        case .numberedList: L10n.tooltipFormatOrdered()
        case .quote: L10n.tooltipFormatBlockquote()
        case .inlineCode: L10n.tooltipFormatCode()
        case .codeBlock: L10n.tooltipFormatCodeBlock()
        case .bold, .italic, .underline, .strikethrough, .divider: commandName
        }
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
        case .divider: L10n.composerFormatDivider()
        }
    }
}
