package import AppKit
internal import FabricStrings

/// Slack's edit in place (DESIGN.md C61, `composer/047`): a small message box in the edited row whose edge stands just
/// left of the message's text column, so the edited text stays on the column, running to Slack's 24 pt trailing margin,
/// holding the message's text, with its formatting cells, Aa and Emoji in a band along the box's bottom; under the box,
/// on the text column, Cancel and Save Changes. The conversation's box stays live under the list.
///
/// The box is Slack's: `composerEditFill` with a light `composerEditEdge` that stays light while the box has the focus,
/// a 6 pt radius, the text 8 pt in with 16.5 pt under its last line, and a 33 pt `composerEditBand` holding the cells in
/// Slack's order there (no rules, code before the lists) with Aa pressed while they show. The cells' glyphs are dark
/// while the text has the focus and grey without it, as the message box's bar is. A save that fails shows its reason
/// between the box and the buttons, as the message box's notice row would.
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
    /// The text from the box's top edge.
    package static let textTop: CGFloat = 9
    /// The last line above the band, Slack's.
    package static let textBottom: CGFloat = 16.5
    /// The text from the box's leading and trailing edges: the box's edge stands this far left of the text column.
    package static let textInset: CGFloat = 8
    /// The box's trailing edge from the pane's trailing edge, Slack's.
    package static let trailingMargin: CGFloat = 24
    /// The box's corner radius, Slack's 6 pt.
    package static let radius: CGFloat = 6
    /// The band along the box's bottom: formatting cells, Aa and Emoji (Slack's 33 pt).
    package static let bandHeight: CGFloat = 33
    /// Aa's and Emoji's cells, as the formatting cells.
    package static let cell = ComposerFormattingRow.Style.edit.cell
    /// Between Aa and Emoji, and between the formatting cells and Aa.
    package static let toolGap: CGFloat = 8
    /// The box's bottom to the buttons' top.
    package static let buttonsGap: CGFloat = 12
    /// The buttons' leading edge, on the text column, as Slack places Cancel.
    package static let buttonsLeading: CGFloat = textInset
    /// The box's bottom to a failed save's reason.
    package static let noticeGap: CGFloat = 8
    /// One line of a failed save's reason.
    package static let noticeLine: CGFloat = 18
    /// The buttons' height, Slack's small button.
    package static let buttonHeight: CGFloat = 28
    /// Between Cancel and Save Changes.
    package static let buttonSpacing: CGFloat = 10
    /// Emoji's trailing inset in the band.
    package static let bandTrailing: CGFloat = 8
    /// Aa's and Emoji's symbol size: Slack's smaller glyphs in the edit box (Emoji's ink 12 pt across, Aa's 8.5 pt tall).
    package static let toolSymbol: CGFloat = 12

    /// The edit composer shown.
    package let composer: ComposerController
    /// The box's fill.
    package let box = ComposerFillView(fill: .composerEditFill, radius: InlineEditorView.radius)
    /// The box's edge, which Slack keeps light whether or not the box has the focus.
    package let edge = ComposerEdgeView()
    /// The text area.
    private let textScroll = NSScrollView()
    /// The band along the box's bottom, the one fill under its cells.
    package let band = ComposerFillView(fill: .composerEditBand, radius: 0)
    /// The formatting cells, from the band's leading edge, drawn on the band without a fill of their own.
    package private(set) lazy var formattingRow = ComposerFormattingRow(target: self, action: #selector(formatCell(_:)), style: .edit)
    /// Aa: shows or hides the formatting cells, as the conversation's Aa does; pressed while they show.
    package let formattingButton = ComposerSymbolButton(
        symbol: SymbolUse(.textformat, InlineEditorView.toolSymbol), tint: .composerGlyph, label: L10n.composerFormatting(), tooltip: L10n.composerHideFormatting())
    /// Emoji.
    package let emojiButton = ComposerSymbolButton(
        symbol: SymbolUse(.fabricFaceSmiling, InlineEditorView.toolSymbol), tint: .composerGlyph, label: L10n.composerEmoji())
    /// Cancel: leaves the message as it was.
    package let cancelButton = InlineEditorButton(title: L10n.composerEditCancel(), style: .outlined)
    /// Save Changes: sends the edit, as Return does.
    package let saveButton = InlineEditorButton(title: L10n.composerEditSave(), style: .primary)
    /// Why the last save failed, between the box and the buttons: `exclamationmark.triangle.fill` in `warningGlyph` and
    /// the sentence in `composerText`, as the message box's notice row says it.
    package let noticeGlyph = NSImageView()
    /// The failed save's sentence.
    package let notice = NSTextField(wrappingLabelWithString: "")
    /// The app's formatting choice, which shows or hides the cells in every box.
    package let formatting: ComposerFormattingPreference
    /// Called when Save Changes is pressed.
    package var onSave: () -> Void = {}
    /// Called when Cancel is pressed.
    package var onCancel: () -> Void = {}
    /// Called when the view's height changed: the text took or gave back a line.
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
        formatting.observe(self) { [weak self] in
            self?.refresh()
        }
        refresh()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The box, its text, its band and the two buttons.
    private func build() {
        box.layer?.masksToBounds = true
        addSubview(box)
        edge.radius = Self.radius
        edge.roles = (.composerEditEdge, .composerEditEdge)
        formattingButton.pressedFill = .composerCellPressed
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
        box.addSubview(textScroll)
        box.addSubview(band)
        band.addSubview(formattingRow)
        for (button, action) in [(formattingButton, #selector(toggleFormatting(_:))), (emojiButton, #selector(openEmoji(_:)))] {
            button.target = self
            button.action = action
            band.addSubview(button)
        }
        addSubview(edge)
        cancelButton.target = self
        cancelButton.action = #selector(cancelClicked(_:))
        saveButton.target = self
        saveButton.action = #selector(saveClicked(_:))
        addSubview(cancelButton)
        addSubview(saveButton)
        noticeGlyph.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangleFill, 13))
        noticeGlyph.contentTintColor = FabricColor.color(.warningGlyph)
        notice.font = FabricFont.font(.composerFillQuote)
        notice.textColor = FabricColor.color(.composerText)
        notice.maximumNumberOfLines = 2
        notice.lineBreakMode = .byTruncatingTail
        notice.setAccessibilityRole(.staticText)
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

    /// The text lines a box `width` wide shows before its text scrolls, for a card `cardHeight` tall: every line, up to
    /// 40 percent of the card for the whole box, never fewer than one.
    private func visibleLines(cardHeight: CGFloat, width: CGFloat) -> Int {
        let fixed = Self.textTop + Self.textBottom + Self.bandHeight
        let fitting = Int(((cardHeight * ComposerLayout.capShare - fixed) / ComposerLayout.lineHeight).rounded(.down))
        return min(lines(width: width), max(fitting, 1))
    }

    /// The box's height for a card `cardHeight` tall, at the view's width.
    package func boxHeight(cardHeight: CGFloat) -> CGFloat {
        boxHeight(cardHeight: cardHeight, width: bounds.width)
    }

    /// The box's height for a card `cardHeight` tall in a view `width` wide.
    package func boxHeight(cardHeight: CGFloat, width: CGFloat) -> CGFloat {
        Self.textTop + CGFloat(visibleLines(cardHeight: cardHeight, width: width)) * ComposerLayout.lineHeight + Self.textBottom + Self.bandHeight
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

    /// The view's height, the box, a failed save's reason and the buttons under them, for a card `cardHeight` tall, at
    /// the view's width.
    package func height(cardHeight: CGFloat) -> CGFloat {
        height(cardHeight: cardHeight, width: bounds.width)
    }

    /// The view's height in a view `width` wide (the width the host is about to give it), for a card `cardHeight` tall.
    package func height(cardHeight: CGFloat, width: CGFloat) -> CGFloat {
        self.cardHeight = cardHeight
        return boxHeight(cardHeight: cardHeight, width: width) + noticeHeight(width: width) + Self.buttonsGap + Self.buttonHeight
    }

    /// Places the box, the text, the band's cells, a failed save's reason and the buttons.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let boxHeight = boxHeight(cardHeight: cardHeight)
        box.frame = CGRect(x: 0, y: 0, width: width, height: boxHeight)
        edge.frame = box.frame
        let textHeight = boxHeight - Self.textTop - Self.textBottom - Self.bandHeight
        textScroll.frame = CGRect(x: Self.textInset, y: Self.textTop, width: max(width - 2 * Self.textInset, 0), height: textHeight)
        let view = composer.textView
        if view.frame.width != textScroll.contentSize.width {
            view.frame.size.width = textScroll.contentSize.width
        }
        view.minSize = CGSize(width: 0, height: textHeight)
        if view.frame.height < textHeight {
            view.frame.size.height = textHeight
        }
        band.frame = CGRect(x: 0, y: boxHeight - Self.bandHeight, width: width, height: Self.bandHeight)
        let cell = Self.cell
        let centre = ((Self.bandHeight - cell.height) / 2).rounded(.down)
        emojiButton.frame = CGRect(x: width - Self.bandTrailing - cell.width, y: centre, width: cell.width, height: cell.height)
        formattingButton.frame = CGRect(x: emojiButton.frame.minX - Self.toolGap - cell.width, y: centre, width: cell.width, height: cell.height)
        formattingRow.frame = CGRect(x: 0, y: 0, width: max(formattingButton.frame.minX - Self.toolGap, 0), height: Self.bandHeight)
        formattingRow.isHidden = !formatting.shown
        let noticeHeight = noticeHeight(width: width)
        notice.isHidden = noticeHeight == 0
        noticeGlyph.isHidden = notice.isHidden
        if noticeHeight > 0 {
            let top = boxHeight + Self.noticeGap
            noticeGlyph.frame = CGRect(x: Self.textInset, y: top + 1, width: 16, height: 16)
            notice.frame = CGRect(x: Self.noticeTextLeading, y: top, width: max(width - Self.noticeTextLeading - Self.textInset, 0), height: noticeHeight - Self.noticeGap)
        }
        let buttonsTop = boxHeight + noticeHeight + Self.buttonsGap
        let cancel = cancelButton.fittingWidth
        cancelButton.frame = CGRect(x: Self.buttonsLeading, y: buttonsTop, width: cancel, height: Self.buttonHeight)
        saveButton.frame = CGRect(x: cancelButton.frame.maxX + Self.buttonSpacing, y: buttonsTop, width: saveButton.fittingWidth, height: Self.buttonHeight)
    }

    /// Redraws the cells for the focus and the selection, Aa's pressed fill, Save Changes' state and a failed save's reason.
    package func refresh() {
        edge.focused = textFocused
        let reason = composer.notice?.text ?? ""
        if notice.stringValue != reason {
            notice.stringValue = reason
            notice.setAccessibilityLabel(reason)
            if !reason.isEmpty {
                SystemAccessibilityPoster().announce(reason, from: notice)
            }
        }
        formattingButton.isOn = formatting.shown
        formattingButton.setAccessibilityValue(formatting.shown ? "shown" : "hidden")
        formattingButton.toolTip = formatting.shown ? L10n.composerHideFormatting() : L10n.composerShowFormatting()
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

    /// Aa shows or hides the formatting cells.
    @objc private func toggleFormatting(_ sender: Any?) {
        formatting.shown.toggle()
    }

    /// Emoji opens the Character Viewer at the caret.
    @objc private func openEmoji(_ sender: Any?) {
        composer.window?.makeFirstResponder(composer.textView)
        NSApp.orderFrontCharacterPalette(composer.textView)
    }

    /// Cancel.
    @objc private func cancelClicked(_ sender: Any?) {
        onCancel()
    }

    /// Save Changes.
    @objc private func saveClicked(_ sender: Any?) {
        onSave()
    }
}

/// One of the edit's two buttons, Slack's small buttons (`composer/047`): 28 pt tall, radius 4, a 13 pt bold title 10 pt
/// in from each side; Cancel outlined on the card, Save Changes filled `primaryGreen` with Slack's return glyph before its
/// title.
package final class InlineEditorButton: NSButton {
    /// The two looks.
    package enum Style: Sendable {
        /// The card's fill with a 1 pt edge, the title in the message text's colour.
        case outlined
        /// `primaryGreen` with the title and the return glyph in `onPrimary`.
        case primary
    }

    /// The look.
    package let style: Style
    /// The outline's colour role: Slack's lighter grey round Cancel (`composer/047`), none round Save Changes.
    package var outline: ColourRole? {
        style == .outlined ? .composerEditButtonEdge : nil
    }
    /// The title's font.
    private static let font = FabricFont.font(size: 13, weight: .bold, design: .standard)
    /// The title's inset from each side.
    private static let padding: CGFloat = 10
    /// The return glyph and the gap after it.
    private static let glyph = FabricSymbol.image(SymbolUse(.arrowTurnDownLeft, 12))

    /// A button titled `title` in `style`.
    package init(title: String, style: Style) {
        self.style = style
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryPushIn)
        setAccessibilityLabel(title)
    }

    /// Buttons are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The width that fits the title, the glyph and the padding.
    package var fittingWidth: CGFloat {
        let text = (title as NSString).size(withAttributes: [.font: Self.font]).width.rounded(.up)
        let glyph = style == .primary ? (Self.glyph?.size.width ?? 0) + 6 : 0
        return text + glyph + 2 * Self.padding
    }

    /// The fill or edge, then the glyph and the title centred.
    override package func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 4, yRadius: 4)
        let ink: NSColor
        switch style {
        case .outlined:
            FabricColor.color(.cardBackground).setFill()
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
        let glyphWidth = style == .primary ? (Self.glyph?.size.width ?? 0) + 6 : 0
        var x = ((bounds.width - size.width - glyphWidth) / 2).rounded()
        if style == .primary, let glyph = Self.glyph {
            let tinted = NSImage(size: glyph.size, flipped: false) { rect in
                glyph.draw(in: rect)
                ink.set()
                rect.fill(using: .sourceAtop)
                return true
            }
            let y = ((bounds.height - glyph.size.height) / 2).rounded()
            tinted.draw(in: CGRect(x: x, y: y, width: glyph.size.width, height: glyph.size.height))
            x += glyphWidth
        }
        title.draw(at: CGPoint(x: x, y: ((bounds.height - size.height) / 2).rounded()))
    }
}
