package import AppKit
internal import AVFoundation
package import FabricCore
internal import FabricPresentation
internal import FabricStrings

/// The composer at the foot of a card (DESIGN.md 3.11, [C55], [C56]): one rounded glass shape 16 pt from the card's
/// sides and 28 pt above its bottom, with the 18 pt strip under it (the typing line and the Return hint).
///
/// One `NSGlassEffectContainerView` holds one regular `NSGlassEffectView` (radius 14). Everything inside the glass is
/// plain: the + circle, the tools (Aa, Emoji, Mention, Commands), the hairline and Send; in two rows the fill rows
/// (notice, reply, formatting), the text and the chip band above the 40 pt tool row. Send is drawn inside the glass, so
/// it reads as part of the composer's one surface. A bar that replaces the composer ([C60]) takes the same glass.
///
/// The view is the card's bottom accessory: the host sizes it with `accessoryHeight(cardHeight:)`, places it at the
/// card's bottom across the card's width, and ends the list 10 pt above the glass.
///
/// ```swift
/// let surface = ComposerSurfaceView()
/// surface.bind(composer)
/// surface.show(subject: ComposerSubject(name: "design-review", glyph: .lock, notEncrypted: false))
/// surface.frame.size.height = surface.accessoryHeight(cardHeight: card.bounds.height)
/// ```
package final class ComposerSurfaceView: ComposerFlippedView {
    /// The composer shown, if any.
    package private(set) weak var composer: ComposerController?
    /// The conversation the placeholder names.
    package private(set) var subject = ComposerSubject(name: "", glyph: nil, notEncrypted: false)
    /// The layout shown.
    package private(set) var rows = ComposerRows.one
    /// Whether the formatting row shows (Aa on).
    package private(set) var formattingShown = false
    /// The placeholder as drawn, cut to its width.
    package private(set) var placeholder = ComposerPlaceholder(lead: "", glyph: nil, name: nil, suffix: nil)
    /// Whether the window is key, which Send's tint and the caret follow; a window that never reports becoming key
    /// or resigning keeps the composer as a key window draws it.
    package var keyState = WindowKeyState.key {
        didSet { refresh() }
    }
    /// The message replied to, as the host finds it in the card's transcript; the host calls
    /// `replyPreviewMayHaveChanged()` whenever the transcript changes.
    package var replyPreview: (EventId) -> ComposerReplyPreview = { _ in .waiting }
    /// The image of a visual chip, as the host reads it at once: pasted data or a photo file; a video has none.
    package var chipImage: @MainActor (ComposerAttachment) -> NSImage? = ComposerSurfaceView.defaultImage
    /// A video chip's first frame, read off the main actor while the chip shows the video glyph.
    package var videoFrame: @Sendable (URL) async -> CGImage? = ComposerSurfaceView.firstFrame
    /// The byte count of a file chip, as the host reads it.
    package var fileSize: @MainActor (URL) -> Int64? = ComposerSurfaceView.defaultSize
    /// Opens the panel that chooses files for Photos… and Files…; tests answer it.
    package var choose: @MainActor (_ visual: Bool, _ window: NSWindow?, _ chosen: @escaping @MainActor ([URL]) -> Void) -> Void = ComposerSurfaceView.openPanel
    /// The surface's height changed: the host lays the card out again.
    package var heightChanged: @MainActor () -> Void = {}

    /// The glass's container.
    package let glassContainer = NSGlassEffectContainerView()
    /// The composer's one glass shape.
    package let glass = NSGlassEffectView()
    /// The glass's content.
    private let content = ComposerFlippedView()
    /// The text area.
    private let textScroll = NSScrollView()
    /// The placeholder.
    package let placeholderField = NSTextField(labelWithString: "")
    /// The + circle's disc.
    private let plusDisc = ComposerFillView(fill: .glassFill, radius: ComposerLayout.plusSide / 2)
    /// The + button.
    package let plusButton = ComposerSymbolButton(symbol: SymbolUse(.plus, 14, .medium), tint: .glassSecondary, label: L10n.composerAdd())
    /// Aa.
    package let formattingButton = ComposerSymbolButton(
        symbol: SymbolUse(.textformat, 15), tint: .glassSecondary, label: L10n.composerFormatting(), tooltip: L10n.composerShowFormatting())
    /// Emoji.
    package let emojiButton = ComposerSymbolButton(symbol: SymbolUse(.fabricFaceSmiling, 15), tint: .glassSecondary, label: L10n.composerEmoji())
    /// Mention.
    package let mentionButton = ComposerSymbolButton(symbol: SymbolUse(.at, 15), tint: .glassSecondary, label: L10n.composerMention())
    /// Commands.
    package let commandsButton = ComposerSymbolButton(symbol: SymbolUse(.fabricSlashSquare, 15), tint: .glassSecondary, label: L10n.composerCommands())
    /// The hairline between the tools and Send.
    private let hairline = ComposerFillView(fill: .hairline, radius: 0)
    /// Send.
    package let sendButton = ComposerSendButton()
    /// The notice row.
    package let noticeRow = ComposerNoticeRow()
    /// The upload row.
    package let uploadRow = ComposerUploadRow()
    /// The reply row.
    package let replyRow = ComposerReplyRow()
    /// The formatting row.
    package private(set) lazy var formattingRow = ComposerFormattingRow(target: self, action: #selector(formatCell(_:)))
    /// The chip band.
    private let chipScroll = NSScrollView()
    /// The chips' document view.
    private let chipDocument = ComposerFlippedView()
    /// The chips shown, in order.
    package private(set) var chips: [ComposerChipView] = []
    /// The strip under the glass.
    package let strip = ComposerFlippedView()
    /// The typing line, on the strip's leading side ([C59] fills it).
    package let typingLine = NSTextField(labelWithString: "")
    /// The Return hint, on the strip's trailing side.
    package let returnHint = NSTextField(labelWithString: "")
    /// The card's own uploads running, which the upload row shows.
    package var uploads: ComposerUploads? {
        didSet {
            guard uploads != oldValue else {
                return
            }
            refresh()
        }
    }
    /// The bar in the composer's place, if any.
    package private(set) var replacement: (any ComposerReplacementBar)?
    /// The card's height the composer was last sized for, which caps its growth.
    private var cardHeight: CGFloat = 700
    /// The window's key notifications.
    private var keyObservers: [NotificationObservation] = []
    /// The reads of video chips' first frames.
    private let thumbnailTasks = ModelTasks()
    /// The text view's change and selection notifications.
    private var textObservers: [NotificationObservation] = []
    /// Whether the text view has the keyboard focus.
    private var textFocused = false

    /// An empty composer surface.
    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 800, height: 72))
        identifier = NSUserInterfaceItemIdentifier("fabric.design.bottom-accessory")
        glassContainer.spacing = 10
        let containerContent = ComposerFlippedView()
        containerContent.addSubview(glass)
        glassContainer.contentView = containerContent
        glass.cornerRadius = ComposerLayout.radius
        glass.style = .regular
        if #available(macOS 27.0, *) {
            glass.effectIsInteractive = true
        }
        glass.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer")
        glass.contentView = content
        addSubview(glassContainer)
        buildContent()
        buildStrip()
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The text area, the placeholder, the tools, Send, the fill rows and the chip band inside the glass.
    private func buildContent() {
        textScroll.drawsBackground = false
        textScroll.borderType = .noBorder
        textScroll.hasVerticalScroller = true
        textScroll.autohidesScrollers = true
        textScroll.scrollerStyle = .overlay
        chipScroll.drawsBackground = false
        chipScroll.borderType = .noBorder
        chipScroll.hasVerticalScroller = true
        chipScroll.autohidesScrollers = true
        chipScroll.documentView = chipDocument
        placeholderField.lineBreakMode = .byClipping
        placeholderField.maximumNumberOfLines = 1
        placeholderField.setAccessibilityElement(false)
        plusButton.target = self
        plusButton.action = #selector(openAddMenu(_:))
        plusButton.pressedRadius = ComposerLayout.plusSide / 2
        formattingButton.target = self
        formattingButton.action = #selector(toggleFormatting(_:))
        emojiButton.target = self
        emojiButton.action = #selector(openEmoji(_:))
        mentionButton.target = self
        mentionButton.action = #selector(insertMention(_:))
        commandsButton.target = self
        commandsButton.action = #selector(insertCommand(_:))
        sendButton.target = self
        sendButton.action = #selector(sendClicked(_:))
        sendButton.identifier = NSUserInterfaceItemIdentifier("fabric.part.composer-send")
        sendButton.setAccessibilityLabel(L10n.composerSend())
        replyRow.close.target = self
        replyRow.close.action = #selector(cancelReply(_:))
        for view in [noticeRow, uploadRow, replyRow, formattingRow, textScroll, placeholderField, chipScroll, plusDisc, plusButton, formattingButton, emojiButton,
            mentionButton, commandsButton, hairline, sendButton] as [NSView]
        {
            content.addSubview(view)
        }
    }

    /// The strip's two labels.
    private func buildStrip() {
        strip.identifier = NSUserInterfaceItemIdentifier("fabric.part.typing-strip")
        typingLine.lineBreakMode = .byTruncatingTail
        typingLine.font = FabricFont.font(.returnHint)
        typingLine.textColor = FabricColor.color(.metaText)
        returnHint.lineBreakMode = .byClipping
        returnHint.alignment = .right
        strip.addSubview(typingLine)
        strip.addSubview(returnHint)
        addSubview(strip)
    }

    // MARK: Binding

    /// Shows `composer`: its text view goes into the glass and its changes redraw the surface.
    package func bind(_ composer: ComposerController?) {
        if let previous = self.composer, previous !== composer {
            if previous.observer === self {
                previous.observer = nil
            }
            if previous.textView.enclosingScrollView === textScroll {
                textScroll.documentView = nil
            }
            previous.textView.focusChanged = { _ in }
            previous.textView.contentChanged = {}
        }
        self.composer = composer
        textObservers.forEach { $0.cancel() }
        textObservers = []
        guard let composer else {
            textScroll.documentView = nil
            refresh()
            return
        }
        composer.observer = self
        let view = composer.textView
        view.drawsBackground = false
        view.textContainerInset = .zero
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = CGSize(width: 0, height: ComposerLayout.lineHeight)
        view.maxSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.insertionPointColor = FabricColor.color(.glassLabel)
        textScroll.documentView = view
        observeKeyState(of: composer.window)
        observeText(of: view)
        refresh()
    }

    /// Names `subject`'s conversation in the placeholder.
    package func show(subject: ComposerSubject) {
        guard subject != self.subject else {
            return
        }
        self.subject = subject
        refresh()
    }

    /// Puts `bar` in the composer's place, size and glass, or brings the composer back with `nil`.
    package func showReplacement(_ bar: (any ComposerReplacementBar)?) {
        if let replacement, replacement !== bar {
            replacement.removeFromSuperview()
        }
        replacement = bar
        if let bar, !content.subviews.contains(where: { $0 === bar }) {
            content.addSubview(bar)
        }
        refresh()
    }

    /// The typing line's text ([C59]), or none.
    package func showTyping(_ text: NSAttributedString?) {
        typingLine.attributedStringValue = text ?? NSAttributedString()
        needsLayout = true
    }

    /// The card's transcript changed: a reply row waiting for its original, or showing one that changed (deleted,
    /// decrypted), reads it again.
    package func replyPreviewMayHaveChanged() {
        guard let composer, case .reply(let event, _) = composer.model.mode else {
            return
        }
        let preview = replyPreview(event)
        guard preview != replyRow.preview else {
            return
        }
        replyRow.show(preview)
    }

    /// Shows or hides the formatting row (Aa).
    package func setFormattingShown(_ shown: Bool) {
        formattingShown = shown
        refresh()
    }

    /// The accessory's height in a card `cardHeight` tall: the glass and the 28 pt under it.
    package func accessoryHeight(cardHeight: CGFloat) -> CGFloat {
        self.cardHeight = cardHeight
        return measure(width: bounds.width).height.glass + ComposerLayout.bottomInset
    }

    // MARK: State

    /// The fill rows the composer's state shows, top to bottom.
    package var fillRows: [ComposerFillRow] {
        guard let composer, replacement == nil else {
            return []
        }
        var rows: [ComposerFillRow] = []
        if composer.notice != nil {
            rows.append(.notice(lines: noticeRow.lines(forWidth: max(bounds.width - 2 * ComposerLayout.sideInset - 2 * ComposerLayout.fillInset, 1))))
        }
        if uploads != nil {
            rows.append(.upload)
        }
        if case .reply = composer.model.mode {
            rows.append(.reply)
        }
        if formattingShown {
            rows.append(.formatting)
        }
        return rows
    }

    /// What Send and the Return hint follow.
    package var sendability: ComposerSendability {
        guard let composer else {
            return ComposerSendability(text: "", chips: 0, tooLargeChips: 0, editing: false, windowIsKey: keyState == .key)
        }
        let editing: Bool
        if case .edit = composer.model.mode { editing = true } else { editing = false }
        return ComposerSendability(text: composer.textView.string, chips: composer.attachments.count, tooLargeChips: 0, editing: editing, windowIsKey: keyState == .key)
    }

    /// What the placeholder says for the composer's state.
    private var purpose: ComposerPurpose {
        guard let composer else {
            return .message
        }
        if case .reply = composer.model.mode {
            return .reply
        }
        if case .thread = composer.model.timeline {
            return .reply
        }
        return .message
    }

    /// The composer changed: redraws everything it shows.
    private func refresh() {
        guard let composer else {
            needsLayout = true
            return
        }
        if let notice = composer.notice {
            noticeRow.show(notice.text)
        }
        if let uploads {
            uploadRow.show(uploads)
        }
        if case .reply(let event, _) = composer.model.mode {
            replyRow.show(replyPreview(event))
        }
        rebuildChips(composer.attachments)
        let sends = sendability.sends
        sendButton.isTinted = sends
        sendButton.toolTip = L10n.composerSendTooltip(key: ReturnHint(setting: composer.textView.returnSetting).sendKey)
        if !composer.textView.isHiddenOrHasHiddenAncestor {
            textFocused = composer.window?.firstResponder === composer.textView
        }
        refreshFormatting()
        formattingButton.isOn = formattingShown
        formattingButton.toolTip = formattingShown ? L10n.composerHideFormatting() : L10n.composerShowFormatting()
        formattingButton.setAccessibilityValue(formattingShown ? "shown" : "hidden")
        let editing: Bool
        if case .edit = composer.model.mode { editing = true } else { editing = false }
        for control in [plusButton, formattingButton, emojiButton, mentionButton, commandsButton, sendButton] as [NSButton] {
            control.isEnabled = !editing
        }
        let hint = ReturnHint(setting: composer.textView.returnSetting)
        returnHint.attributedStringValue = Self.hintText(hint)
        composer.textView.setAccessibilityHelp(hint.text)
        needsLayout = true
        heightChanged()
    }

    /// The formatting row's pressed cells for the selection, dimmed while the text field lacks the focus.
    private func refreshFormatting() {
        guard formattingShown, let view = composer?.textView else {
            return
        }
        formattingRow.show(active: view.formatsCoveringSelection(), focused: textFocused)
    }

    /// The placeholder hides as soon as the storage holds anything, a composition's marked text included.
    private func refreshPlaceholderVisibility() {
        placeholderField.isHidden = !(composer?.textView.string.isEmpty ?? true)
    }

    /// Rebuilds the chips when the attachments changed.
    private func rebuildChips(_ attachments: [ComposerAttachment]) {
        let contents = attachments.map { ComposerChipContent(attachment: $0, size: fileSize) }
        guard contents != chips.map(\.content) else {
            return
        }
        chips.forEach { $0.removeFromSuperview() }
        chips = zip(contents, attachments).enumerated().map { index, pair in
            let image = pair.0.isVisual ? chipImage(pair.1) : nil
            let chip = ComposerChipView(content: pair.0, image: image)
            if image == nil, pair.0.isVideo, case .file(let url) = pair.1 {
                let read = videoFrame
                thumbnailTasks.spawn { [weak chip] in
                    let frame = await read(url)
                    chip?.showImage(frame.map { NSImage(cgImage: $0, size: .zero) })
                }
            }
            chip.remove.tag = index
            chip.remove.target = self
            chip.remove.action = #selector(removeChip(_:))
            return chip
        }
        chips.forEach(chipDocument.addSubview)
    }

    /// The Return hint with its key names Semibold in `bodyText`.
    private static func hintText(_ hint: ReturnHint) -> NSAttributedString {
        let font = FabricFont.font(.returnHint)
        let text = NSMutableAttributedString(string: hint.text, attributes: [.font: font, .foregroundColor: FabricColor.color(.metaText)])
        let bold = FabricFont.font(size: font.pointSize, weight: .semibold, design: .standard)
        for range in hint.keyRanges {
            text.addAttributes([.font: bold, .foregroundColor: FabricColor.color(.bodyText)], range: range)
        }
        return text
    }

    // MARK: Layout

    /// The glass's height and layout at `width` for the composer's state.
    private func measure(width: CGFloat) -> ComposerMeasure {
        let glassWidth = max(width - 2 * ComposerLayout.sideInset, 0)
        if let replacement {
            return ComposerMeasure(rows: .one, height: ComposerHeight(glass: replacement.barHeight(forWidth: glassWidth), visibleLines: 1), chipRows: 0)
        }
        let text = composer?.textView.attributedString() ?? NSAttributedString()
        let string = text.string
        let singleLineWidth = text.size().width
        let input = ComposerLayoutInput(
            cardWidth: width, isEmpty: string.isEmpty,
            outgrowsOneRow: string.contains(where: \.isNewline) || singleLineWidth > ComposerLayout.oneRowTextWidth(glassWidth: glassWidth), fillRows: fillRows,
            chips: composer?.attachments.count ?? 0, formattingShown: formattingShown)
        let rows = ComposerLayout.rows(for: input, after: self.rows)
        let textWidth = ComposerLayout.twoRowTextWidth(glassWidth: glassWidth)
        let lines = Self.lines(of: text, width: textWidth)
        let chipRows = ComposerChipContent.rows(of: chips.map(\.content), width: max(glassWidth - 2 * ComposerLayout.textInset, 1))
        let height = ComposerLayout.glassHeight(rows: rows, lines: lines, fillRows: input.fillRows, chipRows: chipRows, cardHeight: cardHeight)
        return ComposerMeasure(rows: rows, height: height, chipRows: chipRows)
    }

    /// The 21 pt lines `text` takes at `width`.
    private static func lines(of text: NSAttributedString, width: CGFloat) -> Int {
        guard text.length > 0, width > 0 else {
            return 1
        }
        let height = text.boundingRect(with: CGSize(width: width, height: 100_000), options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let trailingBreak = text.string.last?.isNewline == true ? 1 : 0
        return max(Int((height / ComposerLayout.lineHeight).rounded(.up)) + trailingBreak, 1)
    }

    /// Places the glass, its content and the strip.
    override package func layout() {
        super.layout()
        let width = bounds.width
        let measured = measure(width: width)
        rows = measured.rows
        let glassWidth = max(width - 2 * ComposerLayout.sideInset, 0)
        let glassHeight = measured.height.glass
        let glassFrame = CGRect(x: ComposerLayout.sideInset, y: bounds.height - ComposerLayout.bottomInset - glassHeight, width: glassWidth, height: glassHeight)
        glassContainer.frame = glassFrame
        glass.frame = CGRect(origin: .zero, size: glassFrame.size)
        strip.frame = CGRect(
            x: 0, y: bounds.height - ComposerLayout.stripBottom - ComposerLayout.stripHeight, width: width, height: ComposerLayout.stripHeight)
        let composerParts: [NSView] = [
            noticeRow, uploadRow, replyRow, formattingRow, textScroll, placeholderField, chipScroll, plusDisc, plusButton, formattingButton, emojiButton, mentionButton,
            commandsButton, hairline, sendButton,
        ]
        if let replacement {
            composerParts.forEach { $0.isHidden = true }
            replacement.isHidden = false
            replacement.frame = CGRect(origin: .zero, size: glassFrame.size)
            strip.isHidden = true
            return
        }
        strip.isHidden = false
        composerParts.forEach { $0.isHidden = false }
        layoutTools(glassWidth: glassWidth, glassHeight: glassHeight)
        layoutText(measured, glassWidth: glassWidth, glassHeight: glassHeight)
        layoutStrip(width: width)
    }

    /// +, the tools, the hairline and Send at their one-row places, in the 44 pt row or the 40 pt tool row.
    private func layoutTools(glassWidth: CGFloat, glassHeight: CGFloat) {
        let rowTop = rows == .one ? 0 : glassHeight - ComposerLayout.toolRowHeight
        let rowHeight = rows == .one ? ComposerLayout.oneRowHeight : ComposerLayout.toolRowHeight
        let centre = rowTop + rowHeight / 2
        let plus = CGRect(x: ComposerLayout.edgeInset, y: centre - ComposerLayout.plusSide / 2, width: ComposerLayout.plusSide, height: ComposerLayout.plusSide)
        plusDisc.frame = plus
        plusButton.frame = plus
        let toolsLeading = ComposerLayout.toolsLeading(glassWidth: glassWidth)
        for (index, tool) in [formattingButton, emojiButton, mentionButton, commandsButton].enumerated() {
            tool.frame = CGRect(
                x: toolsLeading + CGFloat(index) * ComposerLayout.toolCell, y: centre - ComposerLayout.toolCell / 2, width: ComposerLayout.toolCell,
                height: ComposerLayout.toolCell)
        }
        hairline.frame = CGRect(
            x: ComposerLayout.hairlineLeading(glassWidth: glassWidth), y: centre - ComposerLayout.hairline.height / 2, width: ComposerLayout.hairline.width,
            height: ComposerLayout.hairline.height)
        sendButton.frame = CGRect(
            x: ComposerLayout.sendLeading(glassWidth: glassWidth), y: centre - ComposerLayout.sendSize.height / 2, width: ComposerLayout.sendSize.width,
            height: ComposerLayout.sendSize.height)
    }

    /// The fill rows, the text area, the placeholder and the chip band.
    private func layoutText(_ measured: ComposerMeasure, glassWidth: CGFloat, glassHeight: CGFloat) {
        let fills = fillRows
        var y = ComposerLayout.fillInset
        let rowWidth = max(glassWidth - 2 * ComposerLayout.fillInset, 0)
        for (row, view) in [(ComposerFillRow.notice(lines: 1), noticeRow as NSView), (.upload, uploadRow), (.reply, replyRow), (.formatting, formattingRow)] {
            guard let present = fills.first(where: { Self.sameKind($0, row) }) else {
                view.isHidden = true
                continue
            }
            view.frame = CGRect(x: ComposerLayout.fillInset, y: y, width: rowWidth, height: present.height)
            y += present.height + ComposerLayout.fillInset
        }
        let textFrame: CGRect
        if rows == .one {
            textFrame = CGRect(
                x: ComposerLayout.edgeInset + ComposerLayout.plusSide + ComposerLayout.textAfterPlus, y: (ComposerLayout.oneRowHeight - ComposerLayout.lineHeight) / 2,
                width: ComposerLayout.oneRowTextWidth(glassWidth: glassWidth), height: ComposerLayout.lineHeight)
        } else {
            let top = fills.isEmpty ? ComposerLayout.textInset : ComposerLayout.fillBlockHeight(fills) + ComposerLayout.textUnderFillRow
            textFrame = CGRect(
                x: ComposerLayout.textInset, y: top, width: ComposerLayout.twoRowTextWidth(glassWidth: glassWidth),
                height: CGFloat(measured.height.visibleLines) * ComposerLayout.lineHeight)
        }
        textScroll.frame = textFrame
        if let view = composer?.textView {
            let width = textScroll.contentSize.width
            if view.frame.width != width {
                view.frame.size.width = width
            }
            view.minSize = CGSize(width: 0, height: textFrame.height)
            if view.frame.height < textFrame.height {
                view.frame.size.height = textFrame.height
            }
        }
        layoutPlaceholder(in: textFrame)
        let chipBand = ComposerLayout.chipBandHeight(chipRows: measured.chipRows)
        chipScroll.isHidden = chips.isEmpty || rows == .one
        if !chipScroll.isHidden {
            let bandWidth = max(glassWidth - 2 * ComposerLayout.textInset, 0)
            chipScroll.frame = CGRect(x: ComposerLayout.textInset - 6, y: textFrame.maxY + ComposerLayout.textAboveChips - 6, width: bandWidth + 12, height: chipBand + 6)
            var x: CGFloat = 6
            var rowTop: CGFloat = 6
            for chip in chips {
                let size = chip.content.size
                if x > 6, x + size.width > bandWidth + 6 {
                    x = 6
                    rowTop += ComposerLayout.chipHeight + ComposerLayout.chipGap
                }
                chip.frame = CGRect(origin: CGPoint(x: x, y: rowTop), size: size)
                x += size.width + ComposerLayout.chipGap
            }
            chipDocument.frame = CGRect(x: 0, y: 0, width: bandWidth + 12, height: rowTop + ComposerLayout.chipHeight)
        }
    }

    /// Whether two fill rows are the same row.
    private static func sameKind(_ lhs: ComposerFillRow, _ rhs: ComposerFillRow) -> Bool {
        switch (lhs, rhs) {
        case (.notice, .notice), (.upload, .upload), (.reply, .reply), (.formatting, .formatting): true
        default: false
        }
    }

    /// The placeholder over the empty text area's first line, cut to its width.
    private func layoutPlaceholder(in textFrame: CGRect) {
        let empty = composer?.textView.string.isEmpty ?? true
        placeholderField.isHidden = !empty
        let full = ComposerPlaceholder(subject: subject, purpose: purpose)
        placeholder = full.fitted(to: textFrame.width) { Self.placeholderText($0).size().width }
        placeholderField.attributedStringValue = Self.placeholderText(placeholder)
        composer?.textView.setAccessibilityPlaceholderValue(placeholder.spoken)
        composer?.textView.setAccessibilityLabel(placeholder.spoken)
        placeholderField.frame = CGRect(x: textFrame.minX, y: textFrame.minY, width: textFrame.width, height: ComposerLayout.lineHeight)
    }

    /// The placeholder drawn: its words in `placeholder` at 14 pt, the glyph inline at 12 pt 3 pt from the words.
    package static func placeholderText(_ placeholder: ComposerPlaceholder) -> NSAttributedString {
        let font = FabricFont.font(.composerText)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = ComposerLayout.lineHeight
        paragraph.maximumLineHeight = ComposerLayout.lineHeight
        paragraph.lineBreakMode = .byClipping
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: FabricColor.color(.placeholder), .paragraphStyle: paragraph,
            .baselineOffset: ComposerTypography.centring(font, inLine: ComposerLayout.lineHeight),
        ]
        let text = NSMutableAttributedString(string: placeholder.lead, attributes: attributes)
        if let glyph = placeholder.glyph, let image = FabricSymbol.image(SymbolUse(glyph == .number ? .number : .lock, 12, .semibold)) {
            let attachment = NSTextAttachment()
            attachment.image = Self.padded(image)
            attachment.bounds = CGRect(x: 0, y: -1.5, width: attachment.image?.size.width ?? 0, height: attachment.image?.size.height ?? 0)
            let glyphText = NSMutableAttributedString(attachment: attachment)
            glyphText.addAttributes(attributes, range: NSRange(location: 0, length: glyphText.length))
            text.append(glyphText)
        } else if placeholder.name != nil {
            text.append(NSAttributedString(string: " ", attributes: attributes))
        }
        if let name = placeholder.name {
            text.append(NSAttributedString(string: name, attributes: attributes))
        }
        if let suffix = placeholder.suffix {
            text.append(NSAttributedString(string: " " + suffix, attributes: attributes))
        }
        return text
    }

    /// The glyph with 3 pt either side, tinted in the placeholder's colour.
    private static func padded(_ symbol: NSImage) -> NSImage {
        let size = CGSize(width: symbol.size.width + 6, height: symbol.size.height)
        return NSImage(size: size, flipped: false) { _ in
            FabricColor.color(.placeholder).set()
            let rect = CGRect(x: 3, y: 0, width: symbol.size.width, height: symbol.size.height)
            symbol.draw(in: rect)
            rect.fill(using: .sourceAtop)
            return true
        }
    }

    /// The typing line 24 pt in from the leading edge; the Return hint ending 24 pt in from the trailing edge, shown while
    /// Return would send and hidden when it would come within 16 pt of the typing line.
    private func layoutStrip(width: CGFloat) {
        let inner = max(width - 2 * ComposerLayout.stripInset, 0)
        let typed = typingLine.attributedStringValue.size().width
        let typingWidth = typed > 0 ? min(typed.rounded(.up) + 4, inner) : 0
        typingLine.frame = CGRect(x: ComposerLayout.stripInset, y: 1, width: typingWidth, height: 16)
        let hintWidth = returnHint.attributedStringValue.size().width.rounded(.up) + 4
        let showsHint = sendability.sends && sendability.hasText && (typingWidth == 0 || typingWidth + 16 + hintWidth <= inner)
        returnHint.isHidden = !showsHint
        returnHint.frame = CGRect(x: width - ComposerLayout.stripInset - hintWidth, y: 1, width: hintWidth, height: 16)
    }

    // MARK: Actions

    /// The Add menu: Photos… (photos and videos) and Files….
    package func addMenu() -> NSMenu {
        let menu = NSMenu()
        for (title, symbol, visual) in [(L10n.composerAddPhotos(), SymbolName.photoOnRectangle, true), (L10n.composerAddFiles(), .doc, false)] {
            let item = NSMenuItem(title: title, action: #selector(addChosen(_:)), keyEquivalent: "")
            item.target = self
            item.image = FabricSymbol.image(SymbolUse(symbol, 15))
            item.tag = visual ? 1 : 0
            menu.addItem(item)
        }
        return menu
    }

    /// + opens the Add menu from the circle.
    @objc private func openAddMenu(_ sender: Any?) {
        addMenu().popUp(positioning: nil, at: CGPoint(x: 0, y: plusButton.bounds.height + 4), in: plusButton)
    }

    /// Photos… or Files…: the chosen files become chips; an account that may not upload is told why instead.
    @objc private func addChosen(_ sender: NSMenuItem) {
        guard let composer else {
            return
        }
        guard composer.mayAttach else {
            composer.refuseAttachment()
            return
        }
        choose(sender.tag == 1, composer.window) { [weak composer] urls in
            composer?.attach(urls.map { .file($0) })
        }
    }

    /// Aa shows or hides the formatting row.
    @objc private func toggleFormatting(_ sender: Any?) {
        setFormattingShown(!formattingShown)
    }

    /// Emoji opens the Character Viewer at the caret.
    @objc private func openEmoji(_ sender: Any?) {
        guard let view = composer?.textView else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        NSApp.orderFrontCharacterPalette(view)
    }

    /// Mention inserts "@" at the caret, with a space before it after a word character, which opens the `@` panel.
    @objc private func insertMention(_ sender: Any?) {
        guard let view = composer?.textView else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        let caret = view.selectedRange().location
        let before = caret > 0 ? (view.string as NSString).substring(with: NSRange(location: caret - 1, length: 1)) : ""
        let needsSpace = before.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) } ?? false
        view.insertText(needsSpace ? " @" : "@", replacementRange: view.selectedRange())
    }

    /// Commands inserts "/" at the message's start, where commands are recognised, which opens the `/` panel.
    @objc private func insertCommand(_ sender: Any?) {
        guard let view = composer?.textView else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        guard !view.string.hasPrefix("/") else {
            return
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        view.insertText("/", replacementRange: NSRange(location: 0, length: 0))
    }

    /// Send sends what Return would.
    @objc private func sendClicked(_ sender: Any?) {
        guard sendability.sends else {
            return
        }
        composer?.send()
    }

    /// The reply row's ✕.
    @objc private func cancelReply(_ sender: Any?) {
        composer?.cancelReply()
    }

    /// A chip's remove button.
    @objc private func removeChip(_ sender: NSButton) {
        composer?.removeAttachment(at: sender.tag)
    }

    /// A formatting cell does what its Format menu item does.
    @objc private func formatCell(_ sender: NSButton) {
        guard let view = composer?.textView, ComposerFormattingRow.items.indices.contains(sender.tag) else {
            return
        }
        composer?.window?.makeFirstResponder(view)
        switch ComposerFormattingRow.items[sender.tag] {
        case .bold: view.toggleComposerBold(sender)
        case .italic: view.toggleComposerItalic(sender)
        case .underline: view.toggleComposerUnderline(sender)
        case .strikethrough: view.toggleComposerStrikethrough(sender)
        case .link: view.insertComposerLink(sender)
        case .bulletedList: view.toggleComposerBulletedList(sender)
        case .numberedList: view.toggleComposerNumberedList(sender)
        case .quote: view.toggleComposerQuote(sender)
        case .inlineCode: view.toggleComposerInlineCode(sender)
        case .codeBlock: view.toggleComposerCodeBlock(sender)
        }
        refreshFormatting()
    }

    // MARK: Window

    /// Follows the text view's every change (marked text included, which the controller never hears of), its selection
    /// and its focus.
    private func observeText(of view: ComposerTextView) {
        textFocused = composer?.window?.firstResponder === view
        view.focusChanged = { [weak view, weak self] focused in
            // Hiding the glass resigns the field without anyone leaving it; the row is hidden with it and keeps the
            // focus it showed until the field really loses or gains the focus.
            self?.textFocused = focused || view?.isHiddenOrHasHiddenAncestor == true
            self?.refreshFormatting()
        }
        view.contentChanged = { [weak self] in
            self?.refreshPlaceholderVisibility()
            self?.refreshFormatting()
        }
        textObservers = [
            NotificationObservation(center: .default, names: [NSTextView.didChangeSelectionNotification], object: view, delivery: .duringPost) { [weak self] in
                self?.refreshFormatting()
            },
        ]
    }

    /// Follows `window`'s key state.
    private func observeKeyState(of window: NSWindow?) {
        keyObservers.forEach { $0.cancel() }
        keyObservers = []
        guard let window else {
            return
        }
        keyObservers = [
            NotificationObservation(center: .default, names: [NSWindow.didBecomeKeyNotification], object: window, delivery: .duringPost) { [weak self] in
                self?.keyState = .key
            },
            NotificationObservation(center: .default, names: [NSWindow.didResignKeyNotification], object: window, delivery: .duringPost) { [weak self] in
                self?.keyState = .notKey
            },
        ]
    }

    /// Returns once every video chip's first frame has been read and shown, or found unreadable.
    package func thumbnailsSettled() async {
        await thumbnailTasks.settled()
    }

    /// The default reading of a visual chip's image: the pasted data, or a photo file's image; a video's frame is read
    /// by `videoFrame`.
    private static func defaultImage(_ attachment: ComposerAttachment) -> NSImage? {
        switch attachment {
        case .image(let data, _): NSImage(data: data)
        case .file(let url): ComposerChipContent.isVideo(url) ? nil : NSImage(contentsOf: url)
        }
    }

    /// A video's first frame within 180 pt, with its track's transform applied, or `nil` when it can't be read.
    nonisolated private static func firstFrame(_ url: URL) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 180, height: 180)
        return try? await generator.image(at: .zero).image
    }

    /// The default reading of a file's byte count.
    private static func defaultSize(_ url: URL) -> Int64? {
        (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map(Int64.init)
    }

    /// The system's open panel as a sheet on `window`, for images and movies or any file.
    private static func openPanel(visual: Bool, window: NSWindow?, chosen: @escaping @MainActor ([URL]) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        let filter = visual ? VisualFileFilter() : nil
        panel.delegate = filter
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                withExtendedLifetime(filter) {
                    chosen(response == .OK ? panel.urls : [])
                }
            }
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }
}

/// The composer redraws whenever its controller changes.
extension ComposerSurfaceView: ComposerStateObserving {
    /// Redraws the surface for the composer's new state.
    package func composerStateChanged(_ composer: ComposerController) {
        guard composer === self.composer else {
            return
        }
        refresh()
    }

    /// The glass on screen, through the composer's window.
    package func composerFrameOnScreen() -> NSRect? {
        guard let window = composer?.window, !glass.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        return window.convertToScreen(glass.convert(glass.bounds, to: nil))
    }
}

/// Photos…'s filter: only photos, videos and the folders that hold them can be chosen.
final class VisualFileFilter: NSObject, NSOpenSavePanelDelegate {
    /// Folders and photos and videos are enabled.
    func panel(_ sender: Any, shouldEnable url: URL) -> Bool {
        url.hasDirectoryPath || ComposerChipContent.isVisual(url)
    }
}

/// The glass's measured layout.
struct ComposerMeasure {
    /// One row or two.
    let rows: ComposerRows
    /// The glass's height and the lines it shows.
    let height: ComposerHeight
    /// The chip rows.
    let chipRows: Int
}
