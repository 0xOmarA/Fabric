package import AppKit
package import FabricComponents
internal import FabricCore
internal import FabricPlatform
package import FabricPresentation
package import Foundation
internal import FabricStrings
internal import FabricRichText
internal import FabricSync

/// A message result of the results page: the component library's one result card (`SearchResultCardView`), filled
/// with the result's conversation line and its message drawn by the conversation's own row (`TimelineRowView`), the
/// sender's picture, name and the date beside the name ("Jun 15th at 5:51 PM") in the same places on every card (the
/// owner's report of 2026-11-24). The page gives the row its configuration (`showRow`); this class draws nothing.
package final class SearchPageCardView: SearchResultCardView {
    /// The hit.
    package let result: SearchMessageResult
    /// The message as its conversation draws it: every result's picture, name, date, text, files and replies.
    package let row = TimelineRowView()
    /// The date beside the sender's name: "Today at 12:22 PM", "Jun 15th, 2025 at 5:51 PM".
    package let date: String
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
    /// The message facts used for speech, available as soon as the store read returns.
    private var descriptionItem: (TimelineItem, TimelineRowContext)?
    /// Told when an action over the hovered card is pressed, with its button.
    package var acted: (SearchPageCardAction, NSView) -> Void = { _, _ in }

    /// A card of `result`, dated against `now` in `style`.
    package init(result: SearchMessageResult, now: Date, style: RelativeTimeStyle, formatter: TimeFormatter, locale: Locale) {
        self.result = result
        date = SearchPageWords.cardTime(result.record.sent, now: now, style: style, formatter: formatter)
        fullDate = TimelineRowLines.fullTime(of: SearchPageCardView.instant(of: result.record.sent), locale: locale)
        let glyph = DecorativeImageView()
        glyph.contentTintColor = FabricColor.color(.searchSecondaryText)
        let context = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
        context.textColor = FabricColor.color(.searchSecondaryText)
        let dateLabel = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
        dateLabel.textColor = FabricColor.color(.metaText)
        dateLabel.alignment = .right
        let serverChip = searchResultBadge()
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
            labelPadding: SearchPageMetrics.labelPadding, actionsInset: card.actionsInset)
        let buttons = SearchPageCardAction.allCases.map(Self.actionButton)
        let actions = RowActionsBar(buttons: buttons, fill: FabricColor.color(.cardBackground), ring: FabricColor.color(.actionsBarRing))
        let parts = SearchResultCardView.Parts(
            plate: searchResultPlate(onDraw: { SuiteRows.noteDraw("search-result-card") }), glyph: glyph, context: context,
            badges: [serverChip, leftChip], date: dateLabel, pills: searchResultPills(), fold: fold, actions: actions)
        super.init(metrics: metrics, parts: parts)
        for button in buttons {
            button.target = self
            button.action = #selector(actionPressed(_:))
        }
        let left = switch result.standing.conversation {
        case .joined: ""
        case .left: L10n.searchPageLeftChip()
        case .notJoined: L10n.searchPageNotJoinedChip()
        }
        showContext(
            lead: SearchWords.contextLead(result.context), glyph: SearchWords.contextGlyph(result.context).map { $0.image(side: card.glyph) },
            text: SearchWords.contextShown(result.context),
            badges: [result.found == .serverOnly ? L10n.searchOnServerChip() : "", left])
        showDate(date)
        showPills(Self.pills(replies: result.replies?.count ?? 0, reactions: []))
        nameLine = { [weak self] in self?.senderLine }
        row.isHidden = true
        unfold = { [weak self] in self?.showWhole() }
        speech = { [weak self] in self?.spoken ?? "" }
        messagePress = { [weak self] point in self?.press(at: point) }
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// One of the hover actions: Slack's glyph on a message action, tagged with its case's index.
    private static func actionButton(_ action: SearchPageCardAction) -> IconButton {
        let side = RowActionsBarMetrics.glyphSide
        let (image, label): (NSImage, String) = switch action {
        case .showBeside: (SlackComposerGlyph.openInWindow.image(side: side), L10n.searchResultShowBeside())
        case .forward: (SlackComposerGlyph.shareMessage.image(side: side), L10n.messageMenuForward())
        case .goToMessage: (SlackComposerGlyph.home.image(side: side), L10n.searchResultGoToMessage())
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

    /// The count pills Slack draws under a result's text: the replies, then the reactions' emoji, the account's first.
    package static func pills(replies: Int, reactions: [ReactionItem]) -> [SearchResultPill] {
        var pills: [SearchResultPill] = []
        if replies > 0 {
            pills.append(SearchResultPill(glyph: SlackComposerGlyph.comment.image(side: SearchPageMetrics.card.pillGlyph), words: "\(replies)"))
        }
        let ordered = reactions.filter { $0.own != .none } + reactions.filter { $0.own == .none }
        if let first = ordered.first, !first.key.isEmpty {
            pills.append(SearchResultPill(glyph: nil, words: first.key, emoji: true))
        }
        return pills
    }

    /// Shows the pills of the message's `header` as its conversation holds it; nil keeps the record's reply count.
    func showPills(for header: EventHeader?) {
        let replies: Int = switch header?.thread {
        case .root(.exact(let count), _), .root(.approximate(atLeast: let count), _): Int(count)
        case .some(.none), nil: result.replies?.count ?? 0
        }
        showPills(Self.pills(replies: replies, reactions: header?.reactions ?? []))
    }

    /// Where the row's sender name ends and its baseline, in the row, once the row is laid out.
    private var senderLine: (end: CGFloat, baseline: CGFloat)? {
        let target = row.senderNameTarget.frame
        guard drawsRow, !row.senderNameTarget.isHidden, target.width > 0 else { return nil }
        // The target is a little wider than the name's ink; the conversation follows the ink.
        let header = row.configuration.flatMap { TimelineRowHeader.header(of: $0.item.content) }
        let name = header.map { TimelineText.sender($0.senderLabel).revealForDisplay() } ?? result.senderName
        let width = (name as NSString).size(withAttributes: [.font: FabricFont.font(.senderName)]).width
        return (target.minX + min(width, target.width), TimelineRowLines.nameBaseline)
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
        var parts = [SearchWords.context(result.context), sender, fullDate]
        if let (item, rowContext) = descriptionItem, let header {
            parts += TimelineRowDescription.eventDetails(of: item, header: header, context: rowContext, spoilers: spoilers)
        } else {
            parts.append(result.record.text)
            if let word = result.authenticity.flatMap(TimelineRowDescription.shieldWord(of:)) {
                parts.append(word)
            }
            if result.edited {
                parts.append(L10n.a11yEdited())
            }
            if let thread = result.replies {
                parts.append(SearchPageWords.replies(thread.count))
            }
        }
        if result.found == .serverOnly {
            parts.append(L10n.searchOnServerSpoken())
        }
        switch result.standing.conversation {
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
    /// with Show More under it while `cut`; nil shows no message (a page without the window's text layout).
    package func showRow(_ configuration: TimelineRowConfiguration?, height: CGFloat, cut: Bool, marks: [String]) {
        drawsRow = configuration != nil
        if let configuration {
            row.configure(configuration)
            row.textView.matches = marks
        }
        row.isHidden = !drawsRow
        showMessage(drawsRow ? row : nil, height: height, foldX: TimelineRowMetrics.textLeading, folded: cut && !whole)
    }

    /// The width of the timeline row's text in a card `width` wide.
    package static func rowTextWidth(_ width: CGFloat) -> CGFloat {
        let card = SearchPageMetrics.card
        return TimelineRowMetrics.textWidth(inTableOf: width - card.messageLeading - card.messageTrailing)
    }
}

/// A file under a card's text, as `search/022` draws it, and a file of the Files results (DESIGN 3.6.3): a 36 pt lead
/// (the picture the conversation shows for it once there is one, else a document's or a picture's glyph), the name and
/// its second line ("Shared by … on …" under a card, "sender · conversation · date" in the Files results).
package final class SearchPageFileCard: NSView {
    /// The attachment variant of the common result plate.
    private let plate = searchResultPlate(attachment: true)
    /// The file.
    package let file: SearchAttachment
    /// The lead: the file's picture or its glyph.
    package let lead: SearchFileLeadView
    /// The glyph of the file's kind, shown while there is no picture.
    private let glyph: NSImage
    /// The name.
    private let name = searchLabel(FabricFont.font(size: 13.5, weight: .semibold, design: .standard))
    /// "Shared by … on …".
    package let shared = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))

    /// A card of `file`, shared as `sharedBy` says.
    package init(file: SearchAttachment, shared sharedBy: String) {
        self.file = file
        glyph = FabricSymbol.image(SymbolUse(file.kind == .visual ? .photoFill : .docTextFill, SearchFileLeadView.glyphSide)) ?? NSImage()
        lead = SearchFileLeadView(.glyph(glyph)) { appearance in
            let look = DesignAppearance(appearance)
            return SearchFileLeadView.Look(
                glyph: FabricColor.resolved(.metaText, in: look).color, edge: FabricColor.resolved(.hairline, in: look).color)
        }
        super.init(frame: .zero)
        addSubview(plate)
        name.stringValue = file.name
        name.textColor = FabricColor.color(.bodyText)
        shared.stringValue = sharedBy
        shared.textColor = FabricColor.color(.metaText)
        addSubview(lead)
        addSubview(name)
        addSubview(shared)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(file.name), \(sharedBy)")
    }

    /// Shows the file's picture as its conversation has it (C-62), or the glyph again when there is none.
    package func showPicture(_ image: CGImage?) {
        let content: SearchFileLeadView.Content = image.map { .picture($0) } ?? .glyph(glyph)
        guard content != lead.content else { return }
        lead.show(content)
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Places the lead and the name.
    override package func layout() {
        super.layout()
        plate.frame = bounds
        let side = SearchFileLeadView.side
        lead.frame = CGRect(x: 10, y: (bounds.height - side) / 2, width: side, height: side)
        name.frame = CGRect(x: 56, y: bounds.height / 2 - 18, width: max(bounds.width - 66, 0), height: 18)
        shared.frame = CGRect(x: 56, y: bounds.height / 2 + 1, width: max(bounds.width - 66, 0), height: 16)
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }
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
