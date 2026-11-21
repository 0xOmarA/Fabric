package import AppKit
internal import FabricStrings

/// Slack's edit in place (DESIGN.md C61, `message-actions/033`, `messages/049`): a message box in the edited row, its
/// edge on the text column, running to Slack's 24 pt trailing margin. Top to bottom inside the box: the message box's own
/// formatting bar (Slack's band and cells, shown while Aa is on), the message's text, and a 44 pt row with Aa and Emoji
/// at its leading end and Cancel and Save at its trailing end, as Slack's current editor lays them out. The conversation's
/// box stays live under the list.
///
/// The box is Slack's: `composerEditFill` at the message box's 8 pt radius, with an opaque 1 pt `composerEditEdge` that
/// darkens to `composerEdgeFocused` while its text has the focus, so all four sides always read one colour. The text sits
/// the message box's 13 pt in, 8 pt under the bar (9 pt from the top without it) and 4 pt above the row. The bar's glyphs
/// are dark while the text has the focus and grey without it, as the message box's bar is. A save that fails shows its
/// reason under the box, as the message box's notice row would.
///
/// The view draws an edit composer (`ComposerController.makeEditor(for:)`) and asks `InlineEditor` to save or cancel; it
/// sizes itself with `height(cardHeight:width:)`, growing a line at a time up to 40 percent of the card and then
/// scrolling, its lines measured by the text view's own layout at the width it is about to take.
///
/// ```swift
/// let view = InlineEditorView(composer: editor)
/// view.frame.size = CGSize(width: column, height: view.height(cardHeight: card.height, width: column))
/// ```
package final class InlineEditorView: ComposerFlippedView {
    /// The text from the box's top edge while the formatting bar is hidden, the message box's.
    package static let textTop: CGFloat = ComposerLayout.textTop
    /// The text under the formatting bar, the message box's.
    package static let textUnderBar: CGFloat = ComposerLayout.textUnderBand
    /// The last line above the tool row, Slack's (`message-actions/033`).
    package static let textBottom: CGFloat = 4
    /// The text from the box's leading and trailing edges, the message box's.
    package static let textInset: CGFloat = ComposerLayout.textInset
    /// The box's trailing edge from the pane's trailing edge, Slack's.
    package static let trailingMargin: CGFloat = 24
    /// The box's corner radius, the message box's 8 pt (`message-actions/033`).
    package static let radius: CGFloat = ComposerLayout.radius
    /// The formatting bar along the box's top, the message box's.
    package static let barHeight: CGFloat = ComposerLayout.formattingBarHeight
    /// The row along the box's bottom: Aa and Emoji leading, Cancel and Save trailing, each 8 pt from the box's edges.
    package static let toolRowHeight: CGFloat = 44
    /// Aa's and Emoji's cells, the message box's.
    package static let cell = CGSize(width: ComposerLayout.cell, height: ComposerLayout.cell)
    /// Aa's leading edge in the row.
    package static let toolsLeading: CGFloat = 8
    /// Between Aa and Emoji, the message box's.
    package static let toolGap: CGFloat = ComposerLayout.cellGap
    /// Save's trailing and bottom edges from the box's.
    package static let buttonsInset: CGFloat = 8
    /// The box's bottom to a failed save's reason.
    package static let noticeGap: CGFloat = 8
    /// One line of a failed save's reason.
    package static let noticeLine: CGFloat = 18
    /// The buttons' height, Slack's small button.
    package static let buttonHeight: CGFloat = 28
    /// Between Cancel and Save.
    package static let buttonSpacing: CGFloat = 8

    /// The edit composer shown.
    package let composer: ComposerController
    /// The box's fill.
    package let box = ComposerFillView(fill: .composerEditFill, radius: InlineEditorView.radius)
    /// The box's edge: light at rest, Slack's darker edge while the text has the focus.
    package let edge = ComposerEdgeView()
    /// The text area.
    private let textScroll = NSScrollView()
    /// The formatting bar along the box's top: the message box's own bar, its band and its cells.
    package private(set) lazy var formattingRow = ComposerFormattingRow(target: self, action: #selector(formatCell(_:)))
    /// Aa: shows or hides the formatting bar, as the conversation's Aa does; underlined while the bar shows.
    package let formattingButton = ComposerSymbolButton(
        symbol: SymbolUse(.textformat, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerFormatting(),
        tooltip: L10n.composerHideFormatting())
    /// Emoji: opens the emoji picker from its cell.
    package let emojiButton = ComposerSymbolButton(
        symbol: SymbolUse(.fabricFaceSmiling, ComposerSurfaceView.toolSymbol), tint: .composerGlyph, label: L10n.composerEmoji())
    /// Cancel: leaves the message as it was.
    package let cancelButton = InlineEditorButton(title: L10n.composerEditCancel(), style: .outlined)
    /// Save: sends the edit, as Return does.
    package let saveButton = InlineEditorButton(title: L10n.composerEditSave(), style: .primary)
    /// Why the last save failed, under the box: `exclamationmark.triangle.fill` in `warningGlyph` and the sentence in
    /// `composerText`, as the message box's notice row says it.
    package let noticeGlyph = NSImageView()
    /// The failed save's sentence.
    package let notice = NSTextField(wrappingLabelWithString: "")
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
    private var cardHeight: CGFloat = 700
    /// Whether the field has the keyboard focus.
    package private(set) var textFocused = false

    /// A view drawing `composer`, following `formatting`.
    package init(composer: ComposerController, formatting: ComposerFormattingPreference = ComposerFormattingPreference()) {
        self.composer = composer
        self.formatting = formatting
        super.init(frame: CGRect(x: 0, y: 0, width: 400, height: 120))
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
        edge.radius = Self.radius
        edge.roles = (.composerEditEdge, .composerEdgeFocused)
        textScroll.drawsBackground = false
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.scrollerStyle = .overlay
        textScroll.borderType = .noBorder
        let view = composer.textView
        view.drawsBackground = false
        view.textContainerInset = .zero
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
        noticeGlyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 13))
        noticeGlyph.contentTintColor = FabricColor.color(.warningGlyph)
        notice.font = FabricFont.font(.composerFillQuote)
        notice.textColor = FabricColor.color(.composerText)
        notice.maximumNumberOfLines = 2
        notice.lineBreakMode = .byTruncatingTail
        notice.setVoiceOverRole(.staticText)
        noticeGlyph.isHidden = true
        notice.isHidden = true
        addSubview(noticeGlyph)
        addSubview(notice)
        view.focusChanged = { [weak self] focused in
            self?.textFocused = focused
            self?.refresh()
        }
        view.contentChanged = { [weak self] in
            self?.refresh()
        }
    }

    /// The text's lines in a box `width` wide, at least one, as the text view lays them out at that width.
    private func lines(width: CGFloat) -> Int {
        guard composer.textView.string.isEmpty == false else {
            return 1
        }
        let height = composer.textView.laidOutHeight(width: max(width - 2 * Self.textInset, 1))
        return max(Int((height / ComposerLayout.lineHeight - 0.01).rounded(.up)), 1)
    }

    /// The space above the text: the bar and the gap under it while the bar shows, the plain top inset otherwise.
    private var textTopInBox: CGFloat {
        formatting.shown ? Self.barHeight + Self.textUnderBar : Self.textTop
    }

    /// The text lines a box `width` wide shows before its text scrolls, for a card `cardHeight` tall: every line, up to
    /// 40 percent of the card for the whole box, never fewer than one.
    private func visibleLines(cardHeight: CGFloat, width: CGFloat) -> Int {
        let fixed = textTopInBox + Self.textBottom + Self.toolRowHeight
        let fitting = Int(((cardHeight * ComposerLayout.capShare - fixed) / ComposerLayout.lineHeight).rounded(.down))
        return min(lines(width: width), max(fitting, 1))
    }

    /// The box's height for a card `cardHeight` tall, at the view's width.
    package func boxHeight(cardHeight: CGFloat) -> CGFloat {
        boxHeight(cardHeight: cardHeight, width: bounds.width)
    }

    /// The box's height for a card `cardHeight` tall in a view `width` wide.
    package func boxHeight(cardHeight: CGFloat, width: CGFloat) -> CGFloat {
        textTopInBox + CGFloat(visibleLines(cardHeight: cardHeight, width: width)) * ComposerLayout.lineHeight + Self.textBottom + Self.toolRowHeight
    }

    /// The height of a failed save's reason with its gap above, in a view `width` wide; zero with none.
    private func noticeHeight(width: CGFloat) -> CGFloat {
        guard let text = composer.notice?.text else {
            return 0
        }
        let textWidth = max(width - Self.noticeTextLeading - Self.textInset, 1)
        let measured = NSAttributedString(string: text, attributes: [.font: notice.font as Any])
            .boundingRect(with: CGSize(width: textWidth, height: 1_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let lines = measured > Self.noticeLine + 2 ? 2 : 1
        return Self.noticeGap + CGFloat(lines) * Self.noticeLine
    }

    /// The reason's text after the triangle.
    private static let noticeTextLeading: CGFloat = textInset + 16 + 6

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
        let boxHeight = boxHeight(cardHeight: cardHeight)
        box.frame = CGRect(x: 0, y: 0, width: width, height: boxHeight)
        edge.frame = box.frame
        formattingRow.isHidden = !formatting.shown
        formattingRow.frame = CGRect(x: 0, y: 0, width: width, height: Self.barHeight)
        let top = textTopInBox
        let textHeight = boxHeight - top - Self.textBottom - Self.toolRowHeight
        textScroll.frame = CGRect(x: Self.textInset, y: top, width: max(width - 2 * Self.textInset, 0), height: textHeight)
        let view = composer.textView
        if view.frame.width != textScroll.contentSize.width {
            view.frame.size.width = textScroll.contentSize.width
        }
        view.minSize = CGSize(width: 0, height: textHeight)
        if view.frame.height < textHeight {
            view.frame.size.height = textHeight
        }
        let buttonsTop = boxHeight - Self.buttonsInset - Self.buttonHeight
        let centre = buttonsTop + Self.buttonHeight / 2
        let cell = Self.cell
        formattingButton.frame = CGRect(x: Self.toolsLeading, y: centre - cell.height / 2, width: cell.width, height: cell.height)
        emojiButton.frame = CGRect(x: formattingButton.frame.maxX + Self.toolGap, y: centre - cell.height / 2, width: cell.width, height: cell.height)
        let save = saveButton.fittingWidth
        saveButton.frame = CGRect(x: width - Self.buttonsInset - save, y: buttonsTop, width: save, height: Self.buttonHeight)
        let cancel = cancelButton.fittingWidth
        cancelButton.frame = CGRect(x: saveButton.frame.minX - Self.buttonSpacing - cancel, y: buttonsTop, width: cancel, height: Self.buttonHeight)
        let noticeHeight = noticeHeight(width: width)
        notice.isHidden = noticeHeight == 0
        noticeGlyph.isHidden = notice.isHidden
        if noticeHeight > 0 {
            let noticeTop = boxHeight + Self.noticeGap
            noticeGlyph.frame = CGRect(x: Self.textInset, y: noticeTop + 1, width: 16, height: 16)
            notice.frame = CGRect(
                x: Self.noticeTextLeading, y: noticeTop, width: max(width - Self.noticeTextLeading - Self.textInset, 0), height: noticeHeight - Self.noticeGap)
        }
    }

    /// Redraws the bar for the focus and the selection, the edge for the focus, Aa's underline, Save's state and a failed
    /// save's reason.
    package func refresh() {
        edge.focused = textFocused
        let reason = composer.notice?.text ?? ""
        if notice.stringValue != reason {
            notice.stringValue = reason
            notice.setVoiceOverLabel(reason)
            if !reason.isEmpty {
                SystemAccessibilityPoster().announce(reason, priority: .medium, from: notice)
            }
        }
        formattingButton.isUnderlined = formatting.shown
        formattingButton.toolTip = formatting.shown ? L10n.composerHideFormatting() : L10n.composerShowFormatting()
        formattingButton.setVoiceOverLabel(formattingButton.toolTip)
        if formatting.shown {
            formattingRow.show(active: composer.textView.formatsCoveringSelection(), focused: textFocused)
        }
        saveButton.isEnabled = !composer.textView.string.isEmpty
        saveButton.needsDisplay = true
        needsLayout = true
        let height = height(cardHeight: cardHeight)
        if reportedHeight != nil, height != reportedHeight {
            heightChanged()
        }
        reportedHeight = height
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
        formatting.shown.toggle()
    }

    /// Emoji opens the emoji picker from its cell, inserting at the edit's caret.
    @objc private func openEmoji(_ sender: Any?) {
        composer.openEmojiPicker(from: emojiButton, preferences: formatting)
    }

    /// Cancel.
    @objc private func cancelClicked(_ sender: Any?) {
        onCancel()
    }

    /// Save.
    @objc private func saveClicked(_ sender: Any?) {
        onSave()
    }
}

/// One of the edit's two buttons, Slack's small buttons (`message-actions/033`): 28 pt tall, radius 4, a 13 pt bold
/// title 12 pt in from each side and at least 56 pt wide; Cancel outlined on the card, Save filled `primaryGreen`.
package final class InlineEditorButton: KeyStopButton {
    /// The two looks.
    package enum Style: Sendable {
        /// The card's fill with a 1 pt edge, the title in the message text's colour.
        case outlined
        /// `primaryGreen` with the title in `onPrimary`.
        case primary
    }

    /// The look.
    package let style: Style
    /// The outline's colour role: Slack's lighter grey round Cancel, none round Save.
    package var outline: ColourRole? {
        style == .outlined ? .composerEditButtonEdge : nil
    }
    /// The title's font.
    private static let font = FabricFont.font(size: 13, weight: .bold, design: .standard)
    /// The title's inset from each side.
    private static let padding: CGFloat = 12
    /// The narrowest a button is, Slack's.
    package static let minimumWidth: CGFloat = 56

    /// A button titled `title` in `style`.
    package init(title: String, style: Style) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryPushIn)
        setVoiceOverLabel(title)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The width that fits the title and the padding, never under Slack's minimum.
    package var fittingWidth: CGFloat {
        let text = (title as NSString).size(withAttributes: [.font: Self.font]).width.rounded(.up)
        return max(text + 2 * Self.padding, Self.minimumWidth)
    }

    /// The fill or edge, then the title centred.
    override package func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        let ink: NSColor
        switch style {
        case .outlined:
            FabricColor.color(.composerEditFill).setFill()
            shape.fill()
            FabricColor.color(outline ?? .composerEditButtonEdge).setStroke()
            shape.lineWidth = 1
            shape.stroke()
            ink = FabricColor.color(.composerText)
        case .primary:
            FabricColor.color(.primaryGreen).withAlphaComponent(isEnabled ? 1 : 0.5).setFill()
            shape.fill()
            ink = FabricColor.color(.onPrimary)
        }
        let title = NSAttributedString(string: self.title, attributes: [.font: Self.font, .foregroundColor: ink])
        let size = title.size()
        title.draw(at: CGPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
    }
}
