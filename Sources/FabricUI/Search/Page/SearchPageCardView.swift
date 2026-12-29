package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPlatform
package import FabricPresentation
package import Foundation
internal import FabricStrings
internal import FabricRichText
internal import FabricSearch
package import FabricSync
internal import FabricTextLayout

/// A message result of the results page: the component library's one result card (`SearchResultCardView`), filled
/// with the result's conversation line and its message drawn by the conversation's own row (`TimelineRowView`), the
/// sender's picture, name and the date beside the name ("Jun 15th at 5:51 PM") in the same places on every card (the
/// owner's report of 2026-11-24). The page gives the row its configuration (`showRow`); this class draws nothing.
package final class SearchPageCardView: SearchResultCardView {
    /// The hit.
    package let result: SearchMessageResult
    let roomLabel: RoomListItem.AddressLabel?
    /// The message as its conversation draws it: every result's picture, name, date, text, files and replies.
    package let row = TimelineRowView()
    /// The date beside the sender's name: "Today at 12:22 PM", "Jun 15th, 2025 at 5:51 PM".
    package let date: String
    /// An evicted or remote hit renders from the same record for every layout pass.
    lazy var recordRow = result.recordRow(time: date)
    /// The full date and time VoiceOver reads and the date's help tag shows.
    package let fullDate: String
    /// The "Left" badge, for a conversation the person left, or "Not joined" for a public one they never joined.
    package let leftChip: NSTextField
    /// Whether the whole message shows (Show More was pressed).
    package private(set) var whole = false
    /// Whether the row has been given its message.
    package private(set) var drawsRow = false
    /// Told when Show More grew the card.
    package var grew: () -> Void = {}
    /// The reply count requests the thread. The rest of the card previews the room.
    package var openReplies: () -> Void = {}
    /// The message facts used for speech, available as soon as the store read returns.
    private var descriptionItem: (TimelineItem, TimelineRowContext)?
    /// Told when an action over the hovered card is pressed, with its button.
    package var acted: (SearchPageCardAction, NSView) -> Void = { _, _ in }
    /// The message's files, under its text, as Slack's result draws them.
    package private(set) var fileCards: [SearchPageFileCard] = []
    /// The row with the file cards under it: the card's message while it has files.
    private let body = FlippedContainerView()

    /// A card of `result`, dated against `now` in `style`.
    package init(
        result: SearchMessageResult, now: Date, style: RelativeTimeStyle, formatter: TimeFormatter, locale: Locale,
        roomLabel: RoomListItem.AddressLabel? = nil
    ) {
        self.result = result
        self.roomLabel = roomLabel
        date = SearchPageWords.cardTime(result.record.sent, now: now, style: style, formatter: formatter)
        fullDate = TimelineRowLines.fullTime(of: SearchPageCardView.instant(of: result.record.sent), locale: locale)
        let glyph = DecorativeImageView()
        glyph.contentTintColor = FabricColor.color(.searchSecondaryText)
        let context = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
        context.textColor = FabricColor.color(.searchSecondaryText)
        let dateLabel = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
        dateLabel.textColor = FabricColor.color(.metaText)
        dateLabel.alignment = .right
        leftChip = searchResultBadge()
        leftChip.alignment = .center
        let fold = SearchPageLink(style: .quiet)
        fold.show(L10n.searchPageShowMore(), size: 13, chevron: false)
        let card = SearchPageMetrics.card
        let metrics = SearchResultCardView.Metrics(
            messageTop: card.messageTop, messageLeading: card.messageLeading, messageTrailing: card.messageTrailing,
            contextGap: card.contextGap, glyphSide: card.glyph, glyphGap: card.glyphGap, badgeGap: SearchPageMetrics.badgeGap,
            badgeInset: SearchPageMetrics.badgeInset, labelHeight: SearchPageMetrics.contextLabel, dateTrailing: card.dateTrailing,
            pillsTop: card.pillsTop, pillsHeight: card.pillHeight, bottom: card.bottom, messageBottom: TimelineRowMetrics.runBottom,
            labelPadding: SearchPageMetrics.labelPadding, actionsInset: card.actionsInset, actionCount: SearchPageCardAction.allCases.count)
        let counts = searchResultPills()
        let parts = SearchResultCardView.Parts(
            plate: searchResultPlate(onDraw: { SuiteRows.noteDraw("search-result-card") }), glyph: glyph, context: context,
            badges: [leftChip], date: dateLabel, pills: counts, fold: fold, makeActions: Self.makeActions)
        super.init(metrics: metrics, parts: parts)
        counts.openReplies = { [weak self] in self?.openReplies() }
        let left = switch result.standing {
        case .joined: ""
        case .left: L10n.searchPageLeftChip()
        case .notJoined: L10n.searchPageNotJoinedChip()
        }
        let title = SearchWords.contextShown(result.context)
        let shorter = roomLabel.map { label in
            label.text == label.compact ? [label.compact] : [title + " · " + label.compact, label.compact]
        }
        showContext(
            lead: SearchWords.contextLead(result.context), glyph: SearchWords.contextGlyph(result.context).map { $0.image(side: card.glyph) },
            text: title + (roomLabel.map { " · " + $0.text } ?? ""), badges: [left], shorter: shorter ?? [])
        context.toolTip = roomLabel?.full
        showDate(date, help: fullDate)
        showPills([])
        nameLine = { [weak self] in self?.senderLine }
        row.isHidden = true
        unfold = { [weak self] in self?.showWhole() }
        speech = { [weak self] in self?.spoken ?? "" }
        messagePress = { [weak self] point in self?.press(at: point) }
    }

    /// Build the actions with the hovered card as their target.
    private static func makeActions(for card: SearchResultCardView) -> RowActionsBar {
        let buttons = SearchPageCardAction.allCases.map(Self.actionButton)
        for button in buttons {
            button.target = card
            button.action = #selector(actionPressed(_:))
        }
        return RowActionsBar(buttons: buttons, fill: FabricColor.color(.cardBackground), ring: FabricColor.color(.actionsBarRing))
    }

    /// One of the hover actions: Slack's glyph on a message action, tagged with its case's index.
    private static func actionButton(_ action: SearchPageCardAction) -> IconButton {
        let side = RowActionsBarMetrics.glyphSide
        let (image, label): (NSImage, String) = switch action {
        case .showBeside: (IconOutline.openInWindow.image(side: side), L10n.searchResultShowBeside())
        case .forward: (IconOutline.shareMessage.image(side: side), L10n.searchFileShare())
        case .goToMessage: (IconOutline.home.image(side: side), L10n.searchResultGoToMessage())
        case .more: (RowActionsBar.moreGlyph(), L10n.searchResultMoreActions())
        }
        let button = IconButton(image: image, tint: .messageActionGlyph, label: label, shape: .messageAction)
        button.colours = IconButtonColours(
            ink: FabricColor.color(.messageActionGlyph), hoverInk: FabricColor.color(.messageActionGlyphHover),
            hover: FabricColor.color(.messageActionHover), pressed: FabricColor.color(.messageActionHover))
        button.tag = SearchPageCardAction.allCases.firstIndex(of: action) ?? 0
        button.setAccessibilityIdentifier("search-result-action-\(button.tag)")
        return button
    }

    /// A hover action was pressed.
    @objc private func actionPressed(_ sender: NSButton) {
        let all = SearchPageCardAction.allCases
        guard all.indices.contains(sender.tag) else { return }
        acted(all[sender.tag], sender)
    }

    /// Keep the leading reactions and their counts, with the account's own first.
    package static func pills(replies: ThreadReplyCount?, reactions: [ReactionItem], files: Int = 0) -> [SearchResultPill] {
        var pills: [SearchResultPill] = []
        if let replies, replies != .exact(0) {
            let words = switch replies {
            case .exact(let count): String(count)
            case .approximate(let count): "\(count)+"
            }
            let title = L10n.actionsViewThread() + ", " + RowInteractionsLayout.repliesText(replies)
            pills.append(SearchResultPill(glyph: IconOutline.comment.image(side: SearchPageMetrics.card.pillGlyph),
                                          words: words, replyTitle: title))
        }
        let ordered = reactions.filter { $0.own != .none } + reactions.filter { $0.own == .none }
        for reaction in ordered.lazy.filter({ !$0.key.isEmpty && $0.count > 0 }).prefix(3) {
            pills.append(SearchResultPill(glyph: nil, words: reaction.key, reactionCount: reaction.count))
        }
        if files > 0 {
            pills.append(SearchResultPill(glyph: IconOutline.attachment.image(side: SearchPageMetrics.card.pillGlyph), words: "\(files)"))
        }
        return pills
    }

    /// Shows the pills of the message's `header` as its conversation holds it.
    func showPills(for header: EventHeader?) {
        let replies: ThreadReplyCount? = if case .root(let count, _)? = header?.thread { count } else { nil }
        showPills(Self.pills(replies: replies, reactions: header?.reactions ?? [], files: fileCards.count))
    }

    /// Where the sender line ends after any security badge, in the card's message view.
    private var senderLine: (end: CGFloat, baseline: CGFloat)? {
        guard drawsRow, let message, let line = row.senderLine else { return nil }
        let position = row.convert(CGPoint(x: line.end, y: line.baseline), to: message)
        return (position.x, position.y)
    }

    /// The server's instant of a date.
    private static func instant(of date: Date) -> ServerInstant {
        ServerInstant(milliseconds: Int64((date.timeIntervalSince1970 * 1_000).rounded()))
    }

    /// The row's text when a press at `point` (in the row) lands on a link or pill of it; nil leaves it to the card.
    private func press(at point: CGPoint) -> NSView? {
        let text = row.textView
        let textPoint = text.convert(point, from: row)
        // Prepared regions can arrive before AppKit places the row. Only the visible text can take a press.
        guard drawsRow, !row.isHidden, !text.isHidden, text.bounds.contains(textPoint), text.activatesRegion(at: textPoint) else {
            return nil
        }
        return text
    }

    /// What VoiceOver reads (3.6.6): context, sender, the full date and time, body, "4 replies", then "on server" and
    /// the conversation's standing where they apply.
    package var spoken: String {
        let header = descriptionItem.flatMap { TimelineRowHeader.header(of: $0.0.content) }
        let sender: String
        if case .named(let name) = header?.senderLabel {
            sender = name.revealForDisplay()
        } else {
            sender = result.senderName
        }
        var parts = [SearchWords.context(result.context) + (roomLabel.map { ", " + $0.full } ?? ""), sender, fullDate]
        if let (item, rowContext) = descriptionItem, let header {
            parts += TimelineRowDescription.eventDetails(of: item, header: header, context: rowContext, spoilers: spoilers)
        } else {
            parts.append(result.record.text)
            if let word = result.authenticity.flatMap(TimelineRowDescription.shieldWord(of:)) {
                parts.append(word)
            }
        }
        switch result.standing {
        case .joined: break
        case .left: parts.append(L10n.searchPageLeftSpoken())
        case .notJoined: parts.append(L10n.searchPageNotJoinedSpoken())
        }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Before the text is drawn, any spoiler is still covered.
    private var spoilers: SpoilerSpeech {
        !drawsRow || row.textView.text == nil || row.textView.hasCoveredSpoiler ? .hidden : .revealed
    }

    /// Takes the classified message before measurement, so its label does not depend on layout.
    func describe(_ item: TimelineItem, in context: TimelineRowContext) {
        descriptionItem = (item, context)
    }

    /// Shows the whole message (Show More), in place, in the frame the press is answered in.
    package func showWhole() {
        guard !whole else {
            return
        }
        if let window = FormKit.window(of: self), let responder = window.firstResponder as? NSView, responder.isDescendant(of: self) {
            window.selectKeyView(following: responder)
        }
        whole = true
        grew()
    }

    /// Draws the message through the conversation's row with `configuration`, `height` tall, its matched words marked,
    /// with Show More under it while `cut` and `files` under its text (under the name line when `textless`); nil shows no
    /// message (a page without the window's text layout).
    package func showRow(
        _ configuration: TimelineRowConfiguration?, height: CGFloat, cut: Bool, marks: [String], files: [SearchPageFileCard] = [], textless: Bool = false
    ) {
        drawsRow = configuration != nil
        if let configuration {
            if let header = TimelineRowHeader.header(of: configuration.item.content) {
                let scale = configuration.previewScale
                let sender = TimelineText.sender(header.senderLabel).revealForDisplay()
                let name = TimelineRowLines.measure(sender, font: FabricFont.font(.senderName, scale: scale))
                let aside = header.senderAside.map {
                    ceil(TimelineRowLines.measure($0.text, font: FabricFont.font(.messageTime, scale: scale))) + TimelineRowLines.nameToTime + 1
                } ?? 0
                senderWidth = ceil(name) + 1 + aside + TimelineRowLines.badgeSlotWidth(of: configuration.item)
            }
            row.configure(configuration)
            row.textView.matches = marks
        }
        row.isHidden = !drawsRow
        if files.map(ObjectIdentifier.init) != fileCards.map(ObjectIdentifier.init) {
            fileCards.forEach { $0.removeFromSuperview() }
            fileCards = files
            files.forEach(body.addSubview)
        }
        guard drawsRow, !files.isEmpty else {
            showMessage(drawsRow ? row : nil, height: height, foldX: TimelineRowMetrics.textLeading, folded: cut && !whole)
            return
        }
        // The files follow the text, one card under another, and the row's own bottom space follows the last.
        if unsafe row.superview !== body {
            body.addSubview(row)
        }
        let card = SearchPageMetrics.fileCard
        let bottom = TimelineRowMetrics.runBottom
        var y = textless ? TimelineRowLines.nameBaseline + card.belowName : height - bottom + card.gap
        row.frame = CGRect(x: 0, y: 0, width: Self.rowWidth(of: self), height: textless ? y : height)
        row.autoresizingMask = [.width]
        for file in files {
            file.frame = CGRect(x: TimelineRowMetrics.textLeading, y: y, width: card.width, height: card.height)
            y += card.height + card.gap
        }
        showMessage(body, height: y - card.gap + bottom, foldX: TimelineRowMetrics.textLeading, folded: cut && !whole)
    }

    /// The row's width inside the card's message.
    private static func rowWidth(of card: SearchPageCardView) -> CGFloat {
        card.messageFrame.width
    }

    /// The width of the timeline row's text in a card `width` wide.
    package static func rowTextWidth(_ width: CGFloat) -> CGFloat {
        let card = SearchPageMetrics.card
        return TimelineRowMetrics.textWidth(inTableOf: width - card.messageLeading - card.messageTrailing)
    }
}

/// A file under a result's text, as Slack's result draws it, and a file of the Files results (DESIGN 3.6.3): a 36 pt lead
/// (the picture the conversation shows for it once there is one, else a document's or a picture's glyph), the name with
/// the query marked and its second line ("Shared by … on …" under a result, "sender · conversation · date" in the Files
/// results), on a card whose edge lightens under the pointer.
package final class SearchPageFileCard: FlippedProgrammaticView {
    /// The attachment variant of the common result plate.
    private let plate = searchResultPlate(attachment: true)
    /// The file.
    package let file: SearchAttachment
    /// The lead: the file's picture or its glyph.
    package let lead: SearchFileLeadView
    /// The glyph of the file's kind, shown while there is no picture.
    private let glyph: NSImage
    /// The name.
    private let name = searchLabel(FabricFont.font(size: 15, weight: .bold, design: .standard))
    /// "Shared by … on …".
    package let shared = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
    /// The pointer's tracking area, which lightens the edge.
    private var tracking: NSTrackingArea?
    /// Slack's Download, Share, File details and More over the hovered card, for a file under a result.
    private let actions: RowActionsBar?
    /// The second line's words: who shared the file and when.
    private let sharedBy: String
    /// A standalone Files result opens on release. The copy embedded in a
    /// message result keeps its own action bar.
    var openResult: (() -> Void)? {
        didSet { setAccessibilityRole(openResult == nil ? .staticText : .button) }
    }
    private var press = ClickRelease()
    private var hovered = false
    var chosen = false {
        didSet { updatePlate() }
    }
    private func updatePlate() {
        plate.state = press.pressed ? .pressed : chosen ? .selected : hovered ? .hovered : .resting
    }
    /// Told when one of the hovered card's actions is pressed, with its button, and with the card itself for a click.
    package var acted: (SearchPageFileAction, NSView) -> Void = { _, _ in }

    /// A card of `file`, shared as `sharedBy` says, the words of `marks` marked in its name, with Slack's actions over it
    /// while hovered when `offersActions`.
    package init(file: SearchAttachment, shared sharedBy: String, marks: [String] = [], offersActions: Bool = false) {
        self.file = file
        self.sharedBy = sharedBy
        actions = offersActions
            ? RowActionsBar(
                buttons: SearchPageFileAction.allCases.map(Self.actionButton), fill: FabricColor.color(.cardBackground),
                ring: FabricColor.color(.actionsBarRing), lastWidth: SearchPageMetrics.fileCard.moreWidth)
            : nil
        glyph = FabricSymbol.image(SymbolUse(file.kind == .visual ? .photoFill : .docTextFill, SearchFileLeadView.glyphSide)) ?? NSImage()
        lead = SearchFileLeadView(Self.resting(file, glyph: glyph), radius: SearchPageMetrics.fileCard.leadRadius) { appearance in
            let look = DesignAppearance(appearance)
            return SearchFileLeadView.Look(
                glyph: FabricColor.resolved(.metaText, in: look).color, edge: FabricColor.resolved(.hairline, in: look).color,
                tile: FabricColor.resolved(.fileTilePDF, in: look).color, mark: FabricColor.resolved(.onPrimary, in: look).color)
        }
        super.init(frame: .zero)
        addSubview(plate)
        name.attributedStringValue = Self.name(file.name, marks: marks)
        name.lineBreakMode = .byTruncatingTail
        shared.stringValue = sharedBy
        shared.textColor = FabricColor.color(.metaText)
        shared.lineBreakMode = .byTruncatingTail
        addSubview(lead)
        addSubview(name)
        addSubview(shared)
        if let actions {
            actions.isHidden = true
            addSubview(actions)
            for case let button as NSButton in actions.buttons {
                button.target = self
                button.action = #selector(actionPressed(_:))
            }
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(file.name), \(sharedBy)")
    }

    /// One of the hover actions: Slack's glyph on a message action, tagged with its case's index.
    private static func actionButton(_ action: SearchPageFileAction) -> IconButton {
        let side = RowActionsBarMetrics.glyphSide
        let (image, label): (NSImage, String) = switch action {
        case .download: (IconOutline.fileDownload.image(side: side), L10n.mediaHoverDownload())
        case .share: (IconOutline.shareMessage.image(side: side), L10n.searchFileShare())
        case .details: (IconOutline.fileInfo.image(side: side), L10n.searchFileDetails())
        case .more: (RowActionsBar.moreGlyph(), L10n.searchResultMoreActions())
        }
        let button = IconButton(image: image, tint: .messageActionGlyph, label: label, shape: .messageAction)
        button.colours = IconButtonColours(
            ink: FabricColor.color(.messageActionGlyph), hoverInk: FabricColor.color(.messageActionGlyphHover),
            hover: FabricColor.color(.messageActionHover), pressed: FabricColor.color(.messageActionHover))
        button.tag = SearchPageFileAction.allCases.firstIndex(of: action) ?? 0
        return button
    }

    /// A hover action was pressed.
    @objc private func actionPressed(_ sender: NSButton) {
        let all = SearchPageFileAction.allCases
        guard all.indices.contains(sender.tag) else { return }
        acted(all[sender.tag], sender)
    }

    /// The name in the body's ink with the matched words in the page's match colours.
    private static func name(_ name: String, marks: [String]) -> NSAttributedString {
        let font = FabricFont.font(size: 15, weight: .bold, design: .standard)
        let text = NSMutableAttributedString(string: name, attributes: [.font: font, .foregroundColor: FabricColor.color(.bodyText)])
        for range in SearchSuggestionRules.matchedRanges(in: name, query: marks.joined(separator: " ")) {
            text.addAttributes(
                [.foregroundColor: FabricColor.color(.searchMatchText), .backgroundColor: FabricColor.color(.searchMatchFill)], range: NSRange(range, in: name))
        }
        return text
    }

    /// Shows the file's picture as its conversation has it (C-62), or the glyph again when there is none.
    package func showPicture(_ image: CGImage?) {
        let content: SearchFileLeadView.Content = image.map { .picture($0) } ?? Self.resting(file, glyph: glyph)
        guard content != lead.content else { return }
        lead.show(content)
    }

    /// The lead without a picture: Slack's PDF tile for a PDF, else the kind's glyph.
    private static func resting(_ file: SearchAttachment, glyph: NSImage) -> SearchFileLeadView.Content {
        guard file.kind == .document, (file.name as NSString).pathExtension.lowercased() == "pdf" else {
            return .glyph(glyph)
        }
        return .tile(IconOutline.pdfMark.image(side: SearchFileLeadView.side))
    }

    /// Places the lead and the words, centred on the card's height as Slack's 62 pt card has them.
    override package func layout() {
        super.layout()
        plate.frame = bounds
        let card = SearchPageMetrics.fileCard
        let side = SearchFileLeadView.side
        let shift = ((bounds.height - card.height) / 2).rounded()
        let padding = SearchPageMetrics.labelPadding
        let width = max(bounds.width - card.wordsX - card.leadInset + padding, 0)
        lead.frame = CGRect(x: card.leadInset, y: (bounds.height - side) / 2, width: side, height: side)
        name.frame = CGRect(x: card.wordsX - padding, y: shift + card.nameTop, width: width, height: card.nameHeight)
        shared.frame = CGRect(x: card.wordsX - padding, y: shift + card.sharedTop, width: width, height: card.sharedHeight)
        if let actions {
            let box = RowActionsBarMetrics.box(buttons: actions.buttons.count, inRow: .zero, lastWidth: card.moreWidth)
            let placed = CGRect(x: bounds.width - card.actionsInset - box.width, y: card.actionsInset, width: box.width, height: box.height)
            actions.frame = RowActionsBarMetrics.frame(around: placed)
        }
    }

    /// Tracks the pointer over the card.
    override package func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking {
            removeTrackingArea(tracking)
        }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        addTrackingArea(area)
        tracking = area
    }

    /// The pointer came over the card: its edge lightens and its actions show.
    override package func mouseEntered(with event: NSEvent) {
        hovered = true
        updatePlate()
        guard let actions else { return }
        actions.isHidden = false
        shared.attributedStringValue = Self.viewHint(of: file.name)
    }

    /// The pointer left the card.
    override package func mouseExited(with event: NSEvent) {
        hovered = false
        updatePlate()
        guard let actions else { return }
        actions.isHidden = true
        shared.stringValue = sharedBy
    }

    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return openResult == nil ? hit : self
    }

    override package func mouseDown(with event: NSEvent) {
        if openResult != nil {
            press.press(inside: bounds.contains(convert(event.locationInWindow, from: nil)))
            updatePlate()
            return
        }
        guard actions != nil else {
            super.mouseDown(with: event)
            return
        }
        acted(.details, self)
    }

    override package func mouseDragged(with event: NSEvent) {
        guard openResult != nil else { super.mouseDragged(with: event); return }
        if !bounds.contains(convert(event.locationInWindow, from: nil)) {
            press.press(inside: false)
            updatePlate()
        }
    }

    override package func mouseUp(with event: NSEvent) {
        guard let openResult else { super.mouseUp(with: event); return }
        let activate = press.release(inside: bounds.contains(convert(event.locationInWindow, from: nil)))
        updatePlate()
        if activate { openResult() }
    }

    override package func accessibilityPerformPress() -> Bool {
        guard let openResult else { return super.accessibilityPerformPress() }
        openResult()
        return true
    }

    /// The hovered card's second line, as Slack's reads: "View PNG in Fabric", the file's kind in bold.
    private static func viewHint(of name: String) -> NSAttributedString {
        let kind = (name as NSString).pathExtension.uppercased()
        let shown = kind.isEmpty ? L10n.searchFileKindFallback() : kind
        let line = NSMutableAttributedString(string: L10n.searchFileViewHint(kind: shown), attributes: [
            .font: FabricFont.font(size: 13, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.metaText),
        ])
        let range = (line.string as NSString).range(of: shown)
        if range.location != NSNotFound {
            line.addAttribute(.font, value: FabricFont.font(size: 13, weight: .bold, design: .standard), range: range)
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        return line
    }
}

/// The actions over a hovered file card under a result, as Slack's file card offers them.
package enum SearchPageFileAction: CaseIterable {
    /// Saves the file.
    case download
    /// Forwards its message.
    case share
    /// Opens the file in the viewer.
    case details
    /// Opens the card's menu.
    case more
}

/// The actions over a hovered result card, as Slack's result offers them.
package enum SearchPageCardAction: CaseIterable {
    /// Shows the message beside the results.
    case showBeside
    /// Forwards the message.
    case forward
    /// Opens the message in its conversation.
    case goToMessage
    /// Opens the card's menu.
    case more
}
