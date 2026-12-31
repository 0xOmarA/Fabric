internal import FabricPresentation
package import AppKit
package import FabricComponents
internal import FabricStrings
internal import FabricSync
internal import FabricTextLayout

/// The message being edited stays in its row. As in the draft below the list, the
/// formatting tools sit under the text. Cancel and Save keep their places when
/// moving between the two fields or toggling the formatting tools.
///
/// The box is Slack's: `composerEditFill` at its 4 pt radius, tighter than the message box's, with an opaque 1 pt
/// `composerEditEdge` that darkens to `composerEdgeFocused` while its text has the focus, so all four sides always read
/// one colour. A save that fails shows its
/// reason under the box, as the message box's notice row would.
///
/// The view draws an edit composer (`ComposerController.makeEditor(for:)`) and asks `InlineEditor` to save or cancel; it
/// sizes itself with `height(cardHeight:width:)`, growing a line at a time up to Slack's share of the window and then
/// scrolling, its lines measured by the text view's own layout at the width it is about to take.
///
/// ```swift
/// let view = InlineEditorView(composer: editor)
/// view.frame.size = CGSize(width: column, height: view.height(cardHeight: card.height, width: column))
/// ```
package final class InlineEditorView: ComposerFlippedView {
    /// The text from the box's top edge.
    package static let textTop: CGFloat = ComposerLayout.textTop
    /// The last line above the tool row, Slack's (`message-actions/033`).
    package static let textBottom = ComposerInlineMetrics.textBottom
    /// The text from the box's leading and trailing edges, the message box's.
    package static let textInset: CGFloat = ComposerLayout.textInset
    /// The box's trailing edge from the pane's trailing edge, Slack's.
    package static let trailingMargin = ComposerInlineMetrics.trailingMargin
    /// The box's corner radius, tighter than the message box's, as Slack's edit box (`original-064`).
    package static let radius: CGFloat = 4
    /// The row along the box's bottom: Aa and Emoji leading, Cancel and Save trailing, inset as Slack's.
    package static let toolRowHeight = ComposerInlineMetrics.toolRowHeight
    /// Aa's and Emoji's cells, the message box's.
    package static let cell = CGSize(width: ComposerLayout.cell, height: ComposerLayout.cell)
    /// Aa's leading edge in the row.
    package static let toolsLeading = ComposerInlineMetrics.toolsLeading
    /// Between Aa and Emoji, the message box's.
    package static let toolGap: CGFloat = ComposerLayout.cellGap
    /// Save's trailing and bottom edges from the box's.
    package static let buttonsInset = ComposerInlineMetrics.buttonsInset
    /// The box's bottom to a failed save's reason.
    package static let noticeGap = ComposerInlineNotice.gap
    /// The buttons' height, Slack's small button.
    package static let buttonHeight = ComposerTextActionMetrics.height
    /// Between Cancel and Save.
    package static let buttonSpacing = ComposerInlineMetrics.buttonSpacing

    /// The edit composer shown.
    package let composer: ComposerController
    package let box = ComposerFillView(fill: .composerEditFill, radius: InlineEditorView.radius)
    /// The box's edge: light at rest, Slack's darker edge while the text has the focus.
    package let edge = ComposerFieldEdge(colour: ComposerFieldPalette.inlineOutline)
    private let textScroll = NSScrollView()
    /// Slack's track beside text that runs past the editor's limit.
    private lazy var textTrack = ComposerTextTrack(following: textScroll)
    /// Whether the track showed at the last measure.
    private var trackShown = false
    private var compactFormatting = false
    var wasWriting: Bool { formatting.lastWriter(in: composer.window) === composer }
    private var showsFormats: Bool {
        formatting.shown && (composer.window == nil || wasWriting)
    }

    package private(set) lazy var formattingRow = ComposerFormattingRow(
        target: self, action: #selector(formatCell(_:)), paragraphAction: #selector(paragraphStyleChosen(_:)), style: .inline)
    /// Aa: shows or hides the formatting bar, as the conversation's Aa does; underlined while the bar shows.
    package let formattingButton = IconButton(
        image: IconOutline.formatting.image(), tint: .iconButtonGlyph, label: L10n.composerFormatting(),
        tooltip: L10n.composerHideFormatting(), shape: .composer)
    /// Emoji: opens the emoji picker from its cell.
    package let emojiButton = IconButton(
        image: IconOutline.emoji.image(), tint: .iconButtonGlyph, label: L10n.composerEmoji(), shape: .composer)
    /// Cancel: leaves the message as it was.
    package let cancelButton = InlineEditorButton(title: L10n.composerEditCancel(), style: .outlined)
    /// Save: sends the edit, as Return does.
    package let saveButton = InlineEditorButton(title: L10n.composerEditSave(), style: .primary)
    /// Why the last save failed, under the box: `exclamationmark.triangle.fill` in `warningGlyph` and the sentence in
    /// `composerText`, as the message box's notice row says it.
    private let feedback = ComposerInlineNotice(
        image: FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, ComposerNoticeBand.glyphSize)), glyphInk: FabricColor.color(.warningGlyph),
        font: FabricFont.font(.composerFillQuote), ink: FabricColor.color(.composerText))
    /// The warning's decorative symbol.
    package var noticeGlyph: NSImageView { feedback.glyph }
    /// The failed save's sentence.
    package var notice: NSTextField { feedback.sentence }
    /// The app's formatting choice, which shows or hides the bar in every box.
    package let formatting: ComposerFormattingPreference
    /// Called when Save is pressed.
    package var onSave: () -> Void = {}
    /// Called when Cancel is pressed.
    package var onCancel: () -> Void = {}
    /// Called when the view's height changed: the text took or gave back a line, or the bar came or went.
    package var heightChanged: () -> Void = {}
    /// The height last reported.
    private var reportedHeight: CGFloat?
    /// The card's height the view was last sized for, which caps its growth.
    private var cardHeight = ComposerFieldMetrics.defaultCardHeight
    /// Whether the field has the keyboard focus.
    package private(set) var textFocused = false
    /// Whether the view keeps its look whatever changes (the focus leaving, the composer back at rest): a saved edit's
    /// editor stays over its row exactly as it was until the row shows the save.
    package var holdsLook = false

    /// A view drawing `composer`, following `formatting`.
    package init(composer: ComposerController, formatting: ComposerFormattingPreference = ComposerFormattingPreference()) {
        self.composer = composer
        self.formatting = formatting
        super.init(frame: CGRect(origin: .zero, size: ComposerInlineMetrics.initialSize))
        identifier = NSUserInterfaceItemIdentifier("fabric.part.inline-editor")
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.composerEditLabel())
        build()
        composer.textView.spelling = formatting.spelling
        composer.textView.formatsChanged = { [weak self] in self?.refresh() }
        formatting.observe(self) { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The box, its bar, its text, its tools and its two buttons.
    private func build() {
        box.layer?.masksToBounds = true
        addSubview(box)
        textScroll.drawsBackground = false
        // The text's scroll shows on Slack's track (`ComposerTextTrack`), not on a scroller of its own.
        textScroll.hasVerticalScroller = false
        textScroll.borderType = .noBorder
        let view = composer.textView
        view.drawsBackground = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = CGSize(width: 0, height: ComposerLayout.lineHeight)
        view.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.insertionPointColor = FabricColor.color(.composerText)
        view.setAccessibilityLabel(L10n.composerEditLabel())
        textScroll.documentView = view
        box.addSubview(formattingRow)
        box.addSubview(textScroll)
        for (button, action) in [(formattingButton, #selector(toggleFormatting(_:))), (emojiButton, #selector(openEmoji(_:)))] {
            button.target = self
            button.action = action
            box.addSubview(button)
        }
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))
        saveButton.target = self
        saveButton.action = #selector(saveClicked(_:))
        box.addSubview(cancelButton)
        box.addSubview(saveButton)
        addSubview(edge)
        feedback.install(in: self)
        view.focusChanged = { [weak self] focused in
            if focused, let composer = self?.composer { self?.formatting.setWriter(composer, in: composer.window) }
            self?.textFocused = focused
            self?.refresh()
        }
        view.contentChanged = { [weak self] in
            self?.measuredLines = nil
            self?.refresh()
        }
    }

    /// Wrapping and real line heights come from the native editor, including headings, lists and enlarged text.
    private var measuredLines: (width: CGFloat, bottoms: [CGFloat])?

    /// The last pixel of each native line at the proposed box width, reused until the width or text changes.
    private func lineBottoms(width: CGFloat) -> [CGFloat] {
        let fieldWidth = max(1, width - 2 * Self.textInset + 2 * ComposerNativeEditor.caretInset)
        if let measuredLines, measuredLines.width == fieldWidth { return measuredLines.bottoms }
        let bottoms = composer.textView.lineBottoms(width: fieldWidth)
        measuredLines = (fieldWidth, bottoms)
        return bottoms
    }

    /// The text's first line from the view's top.
    package var textTopInView: CGFloat {
        box.frame.minY + Self.textTop
    }

    /// The box's height for a card `cardHeight` tall, at the view's width.
    package func boxHeight(cardHeight: CGFloat) -> CGFloat {
        boxHeight(cardHeight: cardHeight, width: bounds.width)
    }

    /// The box's height for a card `cardHeight` tall in a view `width` wide.
    package func boxHeight(cardHeight: CGFloat, width: CGFloat) -> CGFloat {
        let fixed = Self.textTop + Self.textBottom + Self.toolRowHeight
        let windowHeight = unsafe window?.contentView?.bounds.height
        let available = windowHeight.map(ComposerLayout.textRoom(windowHeight:)) ?? cardHeight * ComposerLayout.capShare - fixed
        let bottoms = fittedLines(width: width).bottoms
        let bodyLine = composer.textView.typography.lineHeight(of: nil)
        let visible = ComposerLayout.visibleTextLines(bottoms, room: available, bodyLineHeight: bodyLine)
        let bottom = max(bodyLine, TextScaling.roundedUpToHalf(visible == 0 ? bodyLine : bottoms[visible - 1]))
        // Slack's editor stops at its limit, not at a line, once the text runs past it.
        let overflowing = windowHeight != nil && (bottoms.last ?? 0) > available
        return fixed + (overflowing ? max(available, bottom) : bottom)
    }

    /// The text's line bottoms in a view `width` wide, at the width it lays out at, and whether the track shows beside it.
    private func fittedLines(width: CGFloat) -> (bottoms: [CGFloat], tracked: Bool) {
        let windowHeight = unsafe window?.contentView?.bounds.height
        return ComposerTextTrack.fit(width: width, room: windowHeight.map(ComposerLayout.textRoom(windowHeight:)), shown: &trackShown) { lineBottoms(width: $0) }
    }

    /// The height of a failed save's reason with its gap above, in a view `width` wide; zero with none.
    private var feedbackText: String {
        if let notice = composer.notice { return notice.text }
        if case .edit(let target, _) = composer.model.mode, case .pending = target { return L10n.composerPendingEdit() }
        return ""
    }

    private func noticeHeight(width: CGFloat) -> CGFloat {
        feedback.height(for: feedbackText, width: width)
    }

    /// The view's height, the box and a failed save's reason under it, for a card `cardHeight` tall, at the view's width.
    package func height(cardHeight: CGFloat) -> CGFloat {
        height(cardHeight: cardHeight, width: bounds.width)
    }

    /// The view's height in a view `width` wide (the width the host is about to give it), for a card `cardHeight` tall.
    package func height(cardHeight: CGFloat, width: CGFloat) -> CGFloat {
        self.cardHeight = cardHeight
        return boxHeight(cardHeight: cardHeight, width: width) + noticeHeight(width: width)
    }

    /// Places the box, its bar, the text, the tool row and a failed save's reason.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let boxHeight = max(0, bounds.height - noticeHeight(width: width))
        box.frame = CGRect(x: 0, y: 0, width: width, height: boxHeight)
        edge.frame = box.frame
        let top = Self.textTop
        let textHeight = max(0, boxHeight - top - Self.textBottom - Self.toolRowHeight)
        let fitted = fittedLines(width: width)
        let track = fitted.tracked ? ComposerTextTrack.width : 0
        let textFrame = CGRect(x: Self.textInset, y: top, width: max(width - 2 * Self.textInset - track, 0), height: textHeight)
        textTrack.place(track > 0 ? CGRect(
            x: width - ComposerLayout.edgeWidth - track, y: top - ComposerTextTrack.padding, width: track,
            height: textHeight + 2 * ComposerTextTrack.padding) : nil)
        composer.textView.placeViewport(in: textScroll, textFrame: textFrame, documentHeight: TextScaling.roundedUpToHalf(fitted.bottoms.last ?? 0))
        let buttonsTop = boxHeight - Self.buttonsInset - Self.buttonHeight
        let centre = buttonsTop + Self.buttonHeight / 2
        let cell = Self.cell
        let save = saveButton.fittingWidth
        saveButton.frame = CGRect(x: width - Self.buttonsInset - save, y: buttonsTop, width: save, height: Self.buttonHeight)
        let cancel = cancelButton.fittingWidth
        cancelButton.frame = CGRect(x: saveButton.frame.minX - Self.buttonSpacing - cancel, y: buttonsTop, width: cancel, height: Self.buttonHeight)
        let y = centre - cell.height / 2
        let space = cancelButton.frame.minX - Self.toolsLeading - Self.toolGap
        emojiButton.isHidden = space < 2 * cell.width + Self.toolGap
        emojiButton.frame = CGRect(x: Self.toolsLeading, y: y, width: cell.width, height: cell.height)
        let start = emojiButton.isHidden ? Self.toolsLeading : emojiButton.frame.maxX + Self.toolGap
        formattingButton.frame = CGRect(x: start, y: y, width: cell.width, height: cell.height)
        let x = formattingButton.frame.maxX + Self.toolGap
        let room = max(0, cancelButton.frame.minX - Self.buttonSpacing - x)
        compactFormatting = room < formattingRow.style.cell.width
        formattingRow.frame = CGRect(x: x, y: y, width: room, height: cell.height)
        formattingRow.isHidden = !showsFormats || compactFormatting
        formattingButton.isUnderlined = !formattingRow.isHidden
        let label = compactFormatting ? L10n.composerFormatting() : showsFormats ? L10n.composerHideFormatting() : L10n.composerShowFormatting()
        if formattingButton.toolTip != label {
            formattingButton.toolTip = label
            formattingButton.setVoiceOverLabel(label)
        }
        LayoutMirror(width: width, direction: userInterfaceLayoutDirection)
            .apply(to: [emojiButton, formattingButton, formattingRow, cancelButton, saveButton])
        feedback.place(below: box.frame.maxY, width: width, height: noticeHeight(width: width))
    }

    /// Redraws the bar for the focus and the selection, the edge for the focus, Aa's underline, Save's state and a failed
    /// save's reason; nothing while the view holds its look.
    package func refresh() {
        guard !holdsLook else {
            return
        }
        edge.focus = textFocused ? .editing : .resting
        let reason = feedbackText
        if notice.stringValue != reason {
            let info = composer.notice == nil
            noticeGlyph.image = FabricSymbol.image(SymbolUse(info ? .infoCircle : .exclamationmarkTriangleFill, ComposerNoticeBand.glyphSize))
            noticeGlyph.contentTintColor = FabricColor.color(info ? .metaText : .warningGlyph)
            notice.stringValue = reason
            notice.setVoiceOverLabel(reason)
            if !reason.isEmpty {
                SystemAccessibilityPoster().announce(reason, priority: .medium, from: notice)
            }
        }
        if showsFormats || compactFormatting {
            formattingRow.show(
                active: composer.textView.formatsCoveringSelection(), focused: textFocused, paragraph: composer.textView.paragraphStyleCoveringSelection())
        }
        saveButton.isEnabled = !composer.model.mode.awaitsRecording && !composer.textView.string.isEmpty
        saveButton.needsDisplay = true
        needsLayout = true
        let height = height(cardHeight: cardHeight)
        let previous = reportedHeight
        reportedHeight = height
        if let previous, height != previous {
            heightChanged()
            composer.textView.viewportHeightChanged()
        }
    }

    /// A fresh long edit opens at the beginning. Appending to a short message still starts at its end.
    /// Returning to an already open edit uses the native selection and never runs this positioning again.
    package func focusNewEdit(in window: NSWindow?) {
        guard let window else { return }
        layoutSubtreeIfNeeded()
        let field = composer.textView
        let fits = field.frame.height <= textScroll.contentView.bounds.height
        field.setSelectedRange(NSRange(location: fits ? field.string.utf16.count : 0, length: 0))
        window.makeFirstResponder(field)
    }

    /// A formatting cell does what its Format menu item does.
    @objc private func formatCell(_ sender: NSButton) {
        guard formattingRow.formats.indices.contains(sender.tag) else {
            return
        }
        composer.window?.makeFirstResponder(composer.textView)
        composer.textView.applyFormat(formattingRow.formats[sender.tag], sender: sender)
        refresh()
    }

    /// A Paragraph menu item gives the selected paragraphs its style.
    @objc private func paragraphStyleChosen(_ sender: NSMenuItem) {
        guard let style = ComposerParagraphStyle(rawValue: sender.tag) else {
            return
        }
        composer.window?.makeFirstResponder(composer.textView)
        composer.textView.setParagraphStyle(style)
        refresh()
    }

    /// The format and emoji actions this edit shares with the full composer.
    package func action(for command: ComposerControlCommand) -> (() -> Void)? {
        guard !composer.textView.hasMarkedText() else { return nil }
        switch command {
        case .toggleFormatting: return { [weak self] in self?.toggleFormatting(nil) }
        case .moreFormatting: return formattingRow.canOpenMore ? { [weak self] in self?.formattingRow.openMore(nil) } : nil
        case .emoji: return { [weak self] in self?.openEmoji(nil) }
        default: return nil
        }
    }

    /// Aa shows or hides the formatting bar.
    @objc private func toggleFormatting(_ sender: Any?) {
        let wasShown = showsFormats
        composer.window?.makeFirstResponder(composer.textView)
        if compactFormatting {
            formattingRow.moreMenu(all: true).popUp(positioning: nil, at: CGPoint(x: 0, y: formattingButton.bounds.height), in: formattingButton)
        } else {
            formatting.shown = !wasShown
        }
    }

    /// Emoji opens the emoji picker from its cell, inserting at the edit's caret.
    @objc private func openEmoji(_ sender: Any?) {
        composer.openEmojiPicker(from: emojiButton, preferences: formatting)
    }

    @objc private func cancelClicked(_ sender: Any?) {
        onCancel()
    }

    @objc private func saveClicked(_ sender: Any?) {
        onSave()
    }
}

/// Save and Cancel retain their measured C61 faces on the kit's native text button.
package final class InlineEditorButton: ContentButtonView {
    /// Draws a disabled Save's title in `primaryDisabledText` as given (ledger A53), not dimmed again by AppKit.
    override package class var cellClass: AnyClass? {
        get { ContentButtonCell.self }
        set {}
    }

    /// The two C61 roles.
    package enum Style: Sendable {
        /// Cancel leaves the message as it was.
        case outlined
        /// Save submits the edit.
        case primary
    }

    /// The role controls the palette and first-click policy.
    package let style: Style
    /// The inside outline is present only on Cancel.
    package var outline: ColourRole? { style == .outlined ? .composerEditButtonEdge : nil }
    /// The minimum target width.
    package static let minimumWidth = ComposerTextActionMetrics.editMinimumWidth
    /// The hand where the button can be pressed.
    private let pointerHand = PointerHand()

    /// Builds the native button with either the quiet edge or the primary fill.
    package init(title: String, style: Style) {
        self.style = style
        let edge = InsideEdgeLayer()
        let font = FabricFont.font(size: ComposerTextActionMetrics.titleSize, weight: .bold, design: .standard)
        let titleWidth = (title as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        let outlined = style == .outlined
        // Cancel's edge sits outside its padding, as Slack's border does.
        let edgeWidth = outlined ? ComposerFieldMetrics.edge : 0
        let width = max(titleWidth + 2 * (ComposerTextActionMetrics.editPadding + edgeWidth), Self.minimumWidth)
        let metrics = ContentButtonMetrics(
            height: ComposerTextActionMetrics.height, radius: ComposerTextActionMetrics.editRadius, padding: ComposerTextActionMetrics.editPadding,
            outlineWidth: edgeWidth, fixedWidth: width)
        let palette = ContentButtonPalette { appearance, _, enabled in
            let design = DesignAppearance(appearance)
            let fill: ColourRole = outlined ? .composerEditCancelFill : enabled ? .primaryGreen : .primaryDisabledFill
            let ink: ColourRole = outlined ? .composerEditCancelInk : enabled ? .onPrimary : .primaryDisabledText
            return ContentButtonColours(
                fill: FabricColor.resolved(fill, in: design).color,
                ink: FabricColor.resolved(ink, in: design).color,
                edge: outlined ? FabricColor.resolved(.composerEditButtonEdge, in: design).color : nil,
                keepsInkWhenDisabled: true)
        }
        super.init(
            .title(title, font), metrics: metrics, edgeLayer: edge,
            placeEdge: { bounds, metrics, colour in
                edge.place(in: bounds, radius: metrics.radius, width: metrics.outlineWidth, colour: colour)
            },
            palette: palette
        )
        setButtonType(.momentaryPushIn)
        setVoiceOverLabel(title)
        keyboardNavigation = { [weak self] in
            guard let self else { return false }
            return ShellWindow.keyboardNavigation(for: self)
        }
        pointerHand.install(on: self)
    }

    /// The inline editor builds its buttons in code.
    package required init?(coder: NSCoder) { nil }

    /// The measured width at the current title.
    package var fittingWidth: CGFloat { intrinsicContentSize.width }
}
