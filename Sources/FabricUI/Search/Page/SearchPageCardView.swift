package import AppKit
internal import FabricCore
internal import FabricPlatform
package import FabricPresentation
package import Foundation
internal import FabricStrings
internal import FabricRichText

/// A message card's excerpt before its full row is available (DESIGN.md 3.6.3, S17): at most three lines around
/// the first match, "…" where text is left out, and "Show More" at the end of the last line when cut.
nonisolated package struct SearchCardExcerpt {
    /// The text drawn.
    package let text: NSAttributedString
    /// Whether text was left out, so the card offers Show More.
    package let cut: Bool
    /// The ranges of the drawn text that are marked.
    package let marked: [NSRange]
    /// The range of "Show More" in the drawn text, when cut.
    package let showMore: NSRange?
    /// How many lines it takes.
    package let lines: Int
    /// How tall each line is.
    package let lineHeight: CGFloat

    /// The link "Show More" carries.
    package static let showMoreLink = "fabric-search:show-more"

    /// The body of `text` with `matches` marked, `width` wide: whole when `whole` or when it fits three lines.
    package static func make(
        text: String, matches: [SearchMatchSpan], edited: Bool, width: CGFloat, whole: Bool, style: MessageStyle = .text
    ) -> SearchCardExcerpt {
        let typography = ExcerptTypography(style)
        let string = text as NSString
        let full = marked(string, matches: matches, from: 0, to: string.length, prefix: false, edited: edited, typography: typography)
        let fullLines = lineCount(full.text, width: width, lineHeight: typography.lineHeight)
        if whole || fullLines <= SearchPageMetrics.bodyLines {
            return SearchCardExcerpt(text: full.text, cut: false, marked: full.marked, showMore: nil, lines: fullLines, lineHeight: typography.lineHeight)
        }
        // The lines shown are those around the first match: start at a word a little before it.
        let first = matches.map(\.range.lowerBound).min() ?? 0
        var start = 0
        if first > 40 {
            start = wordStart(in: string, before: first - 30)
        }
        var low = start + 1
        var high = string.length
        var best = cutExcerpt(string, matches: matches, from: start, to: low, edited: edited, typography: typography)
        while low <= high {
            let middle = (low + high) / 2
            let end = wordEnd(in: string, at: middle)
            let candidate = cutExcerpt(string, matches: matches, from: start, to: end, edited: edited, typography: typography)
            if lineCount(candidate.text, width: width, lineHeight: typography.lineHeight) <= SearchPageMetrics.bodyLines {
                best = candidate
                low = middle + 1
            } else {
                high = middle - 1
            }
        }
        return SearchCardExcerpt(
            text: best.text, cut: true, marked: best.marked, showMore: best.showMore,
            lines: lineCount(best.text, width: width, lineHeight: typography.lineHeight), lineHeight: typography.lineHeight)
    }

    /// How many lines `text` takes `width` wide.
    private static func lineCount(_ text: NSAttributedString, width: CGFloat, lineHeight: CGFloat) -> Int {
        guard width > 0, text.length > 0 else {
            return 1
        }
        let bounds = text.boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return max(Int((bounds.height / lineHeight).rounded(.up)), 1)
    }

    /// `string` from `start` to `end`, "…" before it when it starts inside, " … Show More" after it.
    private static func cutExcerpt(
        _ string: NSString, matches: [SearchMatchSpan], from start: Int, to end: Int, edited: Bool, typography: ExcerptTypography
    ) -> SearchCardExcerpt {
        let part = marked(string, matches: matches, from: start, to: end, prefix: start > 0, edited: false, typography: typography)
        let result = NSMutableAttributedString(attributedString: part.text)
        result.append(NSAttributedString(string: " … ", attributes: typography.attributes()))
        if edited {
            result.append(NSAttributedString(string: "\(L10n.searchPageEdited()) ", attributes: typography.attributes(ink: .metaText)))
        }
        var link = typography.attributes(ink: .link)
        link[.font] = FabricFont.font(size: 12.5, weight: .semibold, design: .standard)
        link[.link] = showMoreLink
        let words = L10n.searchPageShowMore()
        let range = NSRange(location: result.length, length: (words as NSString).length)
        result.append(NSAttributedString(string: words, attributes: link))
        return SearchCardExcerpt(text: result, cut: true, marked: part.marked, showMore: range, lines: 0, lineHeight: typography.lineHeight)
    }

    /// `string` from `start` to `end` with the spans inside marked, "…" before it when `prefix`, "(edited)" after it.
    private static func marked(
        _ string: NSString, matches: [SearchMatchSpan], from start: Int, to end: Int, prefix: Bool, edited: Bool, typography: ExcerptTypography
    ) -> (text: NSAttributedString, marked: [NSRange]) {
        let lead = prefix ? "… " : ""
        let offset = (lead as NSString).length - start
        let result = NSMutableAttributedString(
            string: lead + string.substring(with: NSRange(location: start, length: end - start)), attributes: typography.attributes())
        var ranges: [NSRange] = []
        let bold = FabricFont.font(size: typography.font.pointSize, weight: .semibold, design: .standard)
        for span in matches where span.range.lowerBound >= start && span.range.upperBound <= end {
            let range = NSRange(location: span.range.lowerBound + offset, length: span.range.count)
            result.addAttributes([.backgroundColor: FabricColor.color(.searchMatchFill), .foregroundColor: FabricColor.color(.searchMatchText), .font: bold], range: range)
            ranges.append(range)
        }
        if edited {
            result.append(NSAttributedString(string: " \(L10n.searchPageEdited())", attributes: typography.attributes(ink: .metaText)))
        }
        return (result, ranges)
    }

    /// The start of the word at or after `index`.
    private static func wordStart(in string: NSString, before index: Int) -> Int {
        var at = max(index, 0)
        while at > 0, !isSpace(string.character(at: at - 1)) {
            at -= 1
        }
        return at
    }

    /// The end of the word before `index`, so a cut never splits a word.
    private static func wordEnd(in string: NSString, at index: Int) -> Int {
        var at = min(index, string.length)
        while at > 0, at < string.length, !isSpace(string.character(at: at)) {
            at -= 1
        }
        while at > 0, isSpace(string.character(at: at - 1)) {
            at -= 1
        }
        return max(at, 1)
    }

    /// Whether a UTF-16 unit is white space.
    private static func isSpace(_ unit: unichar) -> Bool {
        unit == 0x20 || unit == 0x0A || unit == 0x09
    }
}

/// The plain excerpt's font, ink and line height. A known notice uses the same role as its full row.
nonisolated private struct ExcerptTypography {
    /// The regular face used for plain excerpt text.
    let font: NSFont
    /// The body ink while drawing, in the view's appearance.
    let ink: ColourRole
    /// The exact height of an excerpt line.
    let lineHeight: CGFloat

    /// An ordinary excerpt uses the search page's metrics. A notice uses its body role.
    init(_ style: MessageStyle) {
        if style == .notice {
            let role = TextRole.messageNotice
            font = FabricFont.font(role)
            ink = role.transcriptBodyInk
            lineHeight = role.style.lineHeight() ?? SearchPageMetrics.bodyLine
        } else {
            font = FabricFont.font(size: 13.5, weight: .regular, design: .standard)
            ink = .bodyText
            lineHeight = SearchPageMetrics.bodyLine
        }
    }

    /// Attributes for plain text, with a different ink for a styled part such as Show More.
    func attributes(ink: ColourRole? = nil) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = lineHeight
        paragraph.maximumLineHeight = lineHeight
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: font, .foregroundColor: FabricColor.color(ink ?? self.ink), .paragraphStyle: paragraph]
    }
}

/// A message card [C64] of the results page (S17), drawn as `search/022` draws them: the sender's 32 pt avatar, the bold
/// name, the context and the time; the body with its marks and Show More; the files; the replies line.
package final class SearchPageCardView: NSView {
    /// The hit.
    package let result: SearchMessageResult
    /// The sender's avatar.
    private let avatar = AvatarView(side: SearchPageMetrics.avatar, surface: .card)
    /// The name.
    package let name = searchLabel(FabricFont.font(size: 13.5, weight: .bold, design: .standard))
    /// The context symbol.
    private let contextGlyph = DecorativeImageView()
    /// The context.
    package let context = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
    /// The time.
    package let time = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
    /// The "On Server" chip.
    private let serverChip = searchLabel(FabricFont.font(size: 10.5, weight: .semibold, design: .standard))
    /// The "Left" chip, for a conversation the person left, or "Not joined" for a public one they never joined.
    package let leftChip = searchLabel(FabricFont.font(size: 10.5, weight: .semibold, design: .standard))
    /// The body.
    package let body = SearchLinkTextView()
    /// The file cards.
    private var fileCards: [SearchPageFileCard] = []
    /// "+3 more".
    private let moreFiles = searchLabel(FabricFont.font(size: 12.5, weight: .semibold, design: .standard))
    /// The replies line's faces.
    package private(set) var faces: [AvatarView] = []
    /// "4 replies".
    package let replies = searchLabel(FabricFont.font(.replyCount))
    /// "Last reply 3 days ago".
    private let lastReply = searchLabel(FabricFont.font(.lastReply))
    /// Whether the whole message shows (Show More was pressed).
    package private(set) var whole = false
    /// The excerpt laid out last.
    package private(set) var excerpt: SearchCardExcerpt?
    /// Whether the card is chosen: drawn so, and the selected cell for VoiceOver and every assistive application (the
    /// real window's check of 2026-11-19 saw no change on any card when ⌘G or Find Next chose one).
    package var chosen = false {
        didSet {
            needsDisplay = true
            setAccessibilitySelected(chosen)
        }
    }
    /// Whether the pointer is over it.
    package var hovered = false {
        didSet { needsDisplay = true }
    }
    /// Told when Show More grew the card.
    package var grew: () -> Void = {}
    /// The message as its conversation draws it (`TimelineRowView`), once its item and prepared text are known: its
    /// sender's picture, name and time, pills, links, code, emoji and formatting, its files and its thread's replies.
    package let row = TimelineRowView()
    /// "Show More" under the row while three lines cut the message.
    package let rowShowMore = SearchPageLink()
    /// Whether the card draws its message through `row`.
    package private(set) var drawsRow = false
    /// The row's height.
    private var rowHeight: CGFloat = 0
    /// The message facts used for speech, available as soon as the store read returns.
    private var descriptionItem: (TimelineItem, TimelineRowContext)?
    /// Told a click on the card and its count (a double click opens it).
    package var clicked: (Int) -> Void = { _ in }

    /// A card of `result`, dated against `now` in `style`.
    package init(result: SearchMessageResult, now: Date, style: RelativeTimeStyle, formatter: TimeFormatter, locale: Locale) {
        self.result = result
        super.init(frame: .zero)
        name.stringValue = result.senderName
        name.textColor = FabricColor.color(.nameText)
        contextGlyph.image = FabricSymbol.image(SymbolUse(SearchWords.contextSymbol(result.context), 11))
        contextGlyph.contentTintColor = FabricColor.color(.metaText)
        context.stringValue = SearchWords.context(result.context)
        context.textColor = FabricColor.color(.metaText)
        time.stringValue = SearchPageWords.cardTime(result.record.sent, now: now, style: style, formatter: formatter)
        time.textColor = FabricColor.color(.metaText)
        time.alignment = .right
        serverChip.stringValue = L10n.searchOnServerChip()
        serverChip.textColor = FabricColor.color(.metaText)
        serverChip.isHidden = result.found != .serverOnly
        serverChip.wantsLayer = true
        serverChip.layer?.cornerRadius = 8
        leftChip.stringValue = result.standing.conversation == .notJoined ? L10n.searchPageNotJoinedChip() : L10n.searchPageLeftChip()
        leftChip.textColor = FabricColor.color(.metaText)
        leftChip.alignment = .center
        leftChip.isHidden = result.standing.conversation == .joined
        leftChip.wantsLayer = true
        leftChip.layer?.cornerRadius = 8
        body.followed = { [weak self] link in
            if link == SearchCardExcerpt.showMoreLink {
                self?.showWhole()
            }
        }
        row.isHidden = true
        rowShowMore.isHidden = true
        rowShowMore.show(L10n.searchPageShowMore(), size: 12.5, chevron: false)
        rowShowMore.target = self
        rowShowMore.action = #selector(rowShowMorePressed(_:))
        for view in [avatar, name, contextGlyph, context, serverChip, leftChip, time, body, row, rowShowMore] as [NSView] {
            addSubview(view)
        }
        let shared = SearchPageWords.sharedBy(result.senderName, on: result.record.sent, now: now, style: style)
        fileCards = result.files.prefix(2).map { SearchPageFileCard(file: $0, shared: shared) }
        fileCards.forEach(addSubview)
        if result.files.count > 2 {
            moreFiles.stringValue = L10n.searchPageMoreFiles(count: result.files.count - 2)
            moreFiles.textColor = FabricColor.color(.link)
            addSubview(moreFiles)
        }
        if let thread = result.replies {
            faces = thread.repliers.prefix(4).map { _ in AvatarView(side: RowInteractionsLayout.replierSide, surface: .card) }
            faces.forEach(addSubview)
            replies.stringValue = SearchPageWords.replies(thread.count)
            replies.textColor = FabricColor.color(.link)
            lastReply.stringValue = SearchPageWords.lastReply(thread.last, now: now, locale: locale)
            lastReply.textColor = FabricColor.color(.metaText)
            addSubview(replies)
            addSubview(lastReply)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.cell)
        showPeople(from: nil)
    }

    /// Draws the record's faces while the full message is being prepared, or if the event is unavailable here.
    func showPeople(from avatars: (any RoomAvatarImages)?) {
        let room = result.record.room
        avatar.show(person: result.record.sender, in: room, from: avatars)
        if let thread = result.replies {
            for (face, replier) in zip(faces, thread.repliers) {
                if let user = replier.user {
                    face.show(person: user, in: room, from: avatars)
                }
            }
        }
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// What VoiceOver reads (3.6.6): context, sender, time, body, "4 replies", then "on server" where it applies.
    package var spoken: String {
        let header = descriptionItem.flatMap { TimelineRowHeader.header(of: $0.0.content) }
        let sender: String
        if case .named(let name) = header?.senderLabel {
            sender = name.revealForDisplay()
        } else {
            sender = result.senderName
        }
        var parts = [context.stringValue, sender, time.stringValue]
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

    /// Reads the same label that Find Next and Find Previous announce.
    package override func accessibilityLabel() -> String? {
        spoken
    }

    /// Before the text is drawn, any spoiler is still covered.
    private var spoilers: SpoilerSpeech {
        !drawsRow || row.textView.text == nil || row.textView.hasCoveredSpoiler ? .hidden : .revealed
    }

    /// Takes the classified message before measurement, so its label does not depend on layout.
    func describe(_ item: TimelineItem, in context: TimelineRowContext) {
        descriptionItem = (item, context)
    }

    /// Shows the whole message (Show More).
    package func showWhole() {
        guard !whole else {
            return
        }
        whole = true
        grew()
    }

    /// Draws the message through the timeline's row with `configuration`, `height` tall, its matched words marked; "Show
    /// More" under it when `cut`. Nil goes back to the card's own drawing of the record (the message is not on this Mac).
    package func showRow(_ configuration: TimelineRowConfiguration?, height: CGFloat, cut: Bool, marks: [String]) {
        drawsRow = configuration != nil
        rowHeight = height
        if let configuration {
            row.configure(configuration)
            row.textView.matches = marks
        }
        row.isHidden = !drawsRow
        rowShowMore.isHidden = !drawsRow || !cut || whole
        for part in [avatar, name, body] as [NSView] {
            part.isHidden = drawsRow
        }
        for part in fileCards as [NSView] + faces as [NSView] + [replies, lastReply, moreFiles] {
            part.isHidden = drawsRow
        }
        needsLayout = true
    }

    /// The width of the timeline row's text in a card `width` wide.
    package static func rowTextWidth(_ width: CGFloat) -> CGFloat {
        TimelineRowMetrics.textWidth(inTableOf: width)
    }

    /// The context line's height above the row.
    static let contextLine: CGFloat = 18

    /// Show More under the row grows the card to the whole message.
    @objc private func rowShowMorePressed(_ sender: Any?) {
        showWhole()
    }

    /// The text column's width in a card `width` wide.
    private static func textWidth(_ width: CGFloat) -> CGFloat {
        max(width - 2 * SearchPageMetrics.cardSide - SearchPageMetrics.avatar - SearchPageMetrics.avatarGap, 1)
    }

    /// The card's height `width` wide, laying its body out.
    package func height(forWidth width: CGFloat) -> CGFloat {
        if drawsRow {
            let more: CGFloat = rowShowMore.isHidden ? 0 : 18
            return SearchPageMetrics.cardPadding + Self.contextLine + 2 + rowHeight + more + SearchPageMetrics.cardBottom - 6
        }
        let excerpt = makeExcerpt(width: Self.textWidth(width))
        self.excerpt = excerpt
        var height = SearchPageMetrics.cardPadding + SearchPageMetrics.nameLine + SearchPageMetrics.bodyTop + CGFloat(excerpt.lines) * excerpt.lineHeight
        if !result.files.isEmpty {
            height += SearchPageMetrics.attachmentTop + SearchPageMetrics.fileCard
        }
        if result.replies != nil {
            height += SearchPageMetrics.attachmentTop + RowInteractionsLayout.repliesHeight
        }
        height = max(height, SearchPageMetrics.cardPadding + SearchPageMetrics.avatar)
        return height + SearchPageMetrics.cardBottom
    }

    /// Places the parts.
    override package func layout() {
        super.layout()
        if drawsRow {
            layoutRow()
            return
        }
        let width = bounds.width
        let side = SearchPageMetrics.cardSide
        let top = SearchPageMetrics.cardPadding
        avatar.frame = CGRect(x: side, y: top, width: SearchPageMetrics.avatar, height: SearchPageMetrics.avatar)
        let textX = avatar.frame.maxX + SearchPageMetrics.avatarGap
        let textWidth = Self.textWidth(width)
        time.sizeToFit()
        let timeWidth = ceil(time.frame.width)
        time.frame = CGRect(x: width - side - timeWidth, y: top + 1, width: timeWidth, height: 16)
        let room = max(time.frame.minX - 12 - textX, 0)
        let nameWidth = min(ceil(name.fittingSize.width), room)
        name.frame = CGRect(x: textX, y: top - 1, width: nameWidth, height: SearchPageMetrics.nameLine)
        var x = name.frame.maxX + 6
        contextGlyph.frame = CGRect(x: x, y: top + 2, width: 13, height: 13)
        x += 15
        let contextWidth = min(ceil(context.fittingSize.width), max(time.frame.minX - 12 - x, 0))
        context.frame = CGRect(x: x, y: top + 1, width: contextWidth, height: 16)
        var chipX = context.frame.maxX + 6
        for chip in [serverChip, leftChip] where !chip.isHidden {
            let chipWidth = ceil(chip.fittingSize.width) + 12
            chip.frame = CGRect(x: chipX, y: top + 1, width: chipWidth, height: 16)
            chip.layer?.backgroundColor = cgColour(.tileFill)
            chipX = chip.frame.maxX + 6
        }
        let excerpt = excerpt ?? makeExcerpt(width: textWidth)
        let bodyY = name.frame.maxY + SearchPageMetrics.bodyTop
        body.frame = CGRect(x: textX, y: bodyY, width: textWidth, height: CGFloat(excerpt.lines) * excerpt.lineHeight)
        body.show(excerpt.text, links: excerpt.showMore.map { [SearchTextLink(range: $0, link: SearchCardExcerpt.showMoreLink)] } ?? [])
        var y = body.frame.maxY
        if !fileCards.isEmpty {
            y += SearchPageMetrics.attachmentTop
            let cardWidth = min((textWidth - 8) / 2, 360)
            for (index, card) in fileCards.enumerated() {
                card.frame = CGRect(x: textX + CGFloat(index) * (cardWidth + 8), y: y, width: cardWidth, height: SearchPageMetrics.fileCard)
            }
            if result.files.count > 2 {
                moreFiles.sizeToFit()
                moreFiles.frame.origin = CGPoint(x: textX + 2 * (cardWidth + 8), y: y + (SearchPageMetrics.fileCard - moreFiles.frame.height) / 2)
            }
            y += SearchPageMetrics.fileCard
        }
        if result.replies != nil {
            y += SearchPageMetrics.attachmentTop
            let side = RowInteractionsLayout.replierSide
            let line = RowInteractionsLayout.repliesHeight
            let faceGap = FabricMetric[.repliersGap]
            let labelGap = FabricMetric[.repliesGap]
            let end = textX + textWidth
            var faceX = textX
            for face in faces {
                face.frame = CGRect(x: faceX, y: y + (line - side) / 2, width: side, height: side)
                faceX += side + faceGap
            }
            replies.sizeToFit()
            let countX = faces.last.map { $0.frame.maxX + labelGap } ?? textX
            replies.frame.origin = CGPoint(x: countX, y: y + (line - replies.frame.height) / 2)
            replies.frame.size.width = min(replies.frame.width, max(end - countX, 0))
            lastReply.sizeToFit()
            let lastX = replies.frame.maxX + labelGap
            lastReply.frame.origin = CGPoint(x: lastX, y: y + (line - lastReply.frame.height) / 2)
            lastReply.frame.size.width = min(lastReply.frame.width, max(end - lastX, 0))
        }
    }

    /// The text-only card before the full event's row is available.
    private func makeExcerpt(width: CGFloat) -> SearchCardExcerpt {
        SearchCardExcerpt.make(text: result.record.text, matches: result.matches, edited: result.edited, width: width, whole: whole, style: result.bodyStyle)
    }

    /// The row's layout: the context line (the conversation, the chips, the date and time at the trailing side), then the
    /// message as its conversation draws it, then Show More while cut.
    private func layoutRow() {
        let width = bounds.width
        let side = SearchPageMetrics.cardSide
        let top = SearchPageMetrics.cardPadding
        time.sizeToFit()
        let timeWidth = ceil(time.frame.width)
        time.frame = CGRect(x: width - side - timeWidth, y: top, width: timeWidth, height: 16)
        contextGlyph.frame = CGRect(x: side, y: top + 1, width: 13, height: 13)
        let x = side + 17
        let contextWidth = min(ceil(context.fittingSize.width), max(time.frame.minX - 12 - x, 0))
        context.frame = CGRect(x: x, y: top, width: contextWidth, height: 16)
        var chipX = context.frame.maxX + 6
        for chip in [serverChip, leftChip] where !chip.isHidden {
            let chipWidth = ceil(chip.fittingSize.width) + 12
            chip.frame = CGRect(x: chipX, y: top, width: chipWidth, height: 16)
            chip.layer?.backgroundColor = cgColour(.tileFill)
            chipX = chip.frame.maxX + 6
        }
        row.frame = CGRect(x: 0, y: top + Self.contextLine + 2, width: width, height: rowHeight)
        if !rowShowMore.isHidden {
            let more = rowShowMore.intrinsicContentSize
            rowShowMore.frame = CGRect(x: TimelineRowMetrics.textLeading, y: row.frame.maxY, width: more.width, height: more.height)
        }
    }

    /// A click on a link or pill of the message goes to the message's text, which opens it as the conversation does;
    /// every other click is the card's (it chooses the result). The point is in the superview's coordinates and every
    /// view of the page is flipped, so the frame's origin takes it to the card's.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        guard !isHidden, frame.contains(point) else {
            return nil
        }
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        if drawsRow {
            let text = row.textView
            let textPoint = text.convert(local, from: self)
            // Prepared regions can arrive before AppKit places the row. Only the visible text can take a press.
            if row.frame.contains(local), !text.isHidden, text.bounds.contains(textPoint), text.activatesRegion(at: textPoint) {
                return text
            }
            if !rowShowMore.isHidden, rowShowMore.frame.contains(local) {
                return rowShowMore
            }
            return self
        }
        if let hit = super.hitTest(point), hit is SearchLinkTextView {
            return hit
        }
        return self
    }

    /// Draws the card: `resultCard` with a 1 pt `resultCardEdge`, `rowHover` under the pointer, the chosen tint and a
    /// 1.5 pt `accent` edge when chosen.
    override package func draw(_ dirtyRect: NSRect) {
        SuiteRows.noteDraw("search-result-card")
        let radius = SearchPageMetrics.cardRadius
        let edgeWidth: CGFloat = chosen ? 1.5 : 1
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: edgeWidth / 2, dy: edgeWidth / 2), xRadius: radius, yRadius: radius)
        FabricColor.color(.resultCard).setFill()
        path.fill()
        if chosen {
            FabricColor.color(.selectedCardTint).setFill()
            path.fill()
        } else if hovered {
            FabricColor.color(.rowHover).setFill()
            path.fill()
        }
        FabricColor.color(chosen ? .accent : .resultCardEdge).setStroke()
        path.lineWidth = edgeWidth
        path.stroke()
    }

    /// The cgColor of `role` in the card's appearance.
    private func cgColour(_ role: ColourRole) -> CGColor {
        var colour = CGColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colour = FabricColor.color(role).cgColor
        }
        return colour
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
        needsDisplay = true
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The click that only brings Fabric forward does nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }

    /// A click chooses the card; a double click opens it.
    override package func mouseDown(with event: NSEvent) {
        clicked(event.clickCount)
    }

    /// The pointing hand over the card.
    override package func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    /// VoiceOver's press chooses the card.
    override package func accessibilityPerformPress() -> Bool {
        clicked(1)
        return true
    }
}

/// A file under a card's text, as `search/022` draws it: a 36 pt glyph (a document's or a picture's), the name and
/// "Shared by … on …".
package final class SearchPageFileCard: NSView {
    /// The file.
    package let file: SearchAttachment
    /// The glyph.
    private let glyph = DecorativeImageView()
    /// The name.
    private let name = searchLabel(FabricFont.font(size: 13.5, weight: .semibold, design: .standard))
    /// "Shared by … on …".
    package let shared = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))

    /// A card of `file`, shared as `sharedBy` says.
    package init(file: SearchAttachment, shared sharedBy: String) {
        self.file = file
        super.init(frame: .zero)
        glyph.image = FabricSymbol.image(SymbolUse(file.kind == .visual ? .photoFill : .docTextFill, 22))
        glyph.contentTintColor = FabricColor.color(.metaText)
        name.stringValue = file.name
        name.textColor = FabricColor.color(.bodyText)
        shared.stringValue = sharedBy
        shared.textColor = FabricColor.color(.metaText)
        addSubview(glyph)
        addSubview(name)
        addSubview(shared)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(file.name), \(sharedBy)")
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Places the glyph and the name.
    override package func layout() {
        super.layout()
        glyph.frame = CGRect(x: 10, y: (bounds.height - 36) / 2, width: 36, height: 36)
        name.frame = CGRect(x: 56, y: bounds.height / 2 - 18, width: max(bounds.width - 66, 0), height: 18)
        shared.frame = CGRect(x: 56, y: bounds.height / 2 + 1, width: max(bounds.width - 66, 0), height: 16)
    }

    /// The tile and its edge.
    override package func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 8, yRadius: 8)
        FabricColor.color(.tileFill).setFill()
        path.fill()
        FabricColor.color(.resultCardEdge).setStroke()
        path.stroke()
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }
}

/// A link of a `SearchLinkTextView`: its characters and what it follows.
nonisolated package struct SearchTextLink: Sendable, Hashable {
    /// Its characters.
    package let range: NSRange
    /// What it follows.
    package let link: String

    /// A link over `range` following `link`.
    package init(range: NSRange, link: String) {
        self.range = range
        self.link = link
    }
}

/// Text of the results page whose only interactive parts are its links (a card's Show More, the coverage note's Show
/// Conversations and Try Again, a correction's links): a click elsewhere goes to the view under it. It owns its text
/// system and draws it, background marks included.
package final class SearchLinkTextView: NSView {
    /// Told the link pressed.
    package var followed: (String) -> Void = { _ in }
    /// The text.
    private let storage = NSTextStorage()
    /// Its layout.
    private let layoutManager = NSLayoutManager()
    /// Its container.
    private let container = NSTextContainer(size: CGSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
    /// The links and their ranges.
    package private(set) var links: [SearchTextLink] = []

    /// A text.
    init() {
        super.init(frame: .zero)
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
    }

    /// Texts are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `text`, whose links are `links`.
    package func show(_ text: NSAttributedString, links: [SearchTextLink]) {
        if !storage.isEqual(to: text) {
            storage.setAttributedString(text)
        }
        self.links = links
        needsDisplay = true
        discardCursorRects()
    }

    /// The text drawn.
    package var shown: NSAttributedString {
        NSAttributedString(attributedString: storage)
    }

    /// The height of the text laid out `width` wide.
    package func height(forWidth width: CGFloat) -> CGFloat {
        container.size = CGSize(width: width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        return ceil(layoutManager.usedRect(for: container).height)
    }

    /// Presses `link` as a click on it does (tests and VoiceOver's press).
    package func follow(_ link: String) {
        followed(link)
    }

    /// The link at `point` in the view, if any.
    private func link(at point: CGPoint) -> String? {
        links.first { link in rects(of: link.range).contains { $0.contains(point) } }?.link
    }

    /// The rectangles `range`'s characters are drawn in, one per line.
    private func rects(of range: NSRange) -> [CGRect] {
        guard range.length > 0, NSMaxRange(range) <= storage.length else {
            return []
        }
        container.size = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        layoutManager.ensureLayout(for: container)
        let first = layoutManager.glyphIndexForCharacter(at: range.location)
        let last = layoutManager.glyphIndexForCharacter(at: NSMaxRange(range) - 1)
        var rects: [CGRect] = []
        var glyph = first
        while glyph <= last {
            let start = glyph
            var end = glyph
            let lineTop = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).minY
            while end + 1 <= last, layoutManager.boundingRect(forGlyphRange: NSRange(location: end + 1, length: 1), in: container).minY == lineTop {
                end += 1
            }
            rects.append(layoutManager.boundingRect(forGlyphRange: NSRange(location: start, length: end - start + 1), in: container))
            glyph = end + 1
        }
        return rects
    }

    /// Draws the text with its background marks.
    override package func draw(_ dirtyRect: NSRect) {
        container.size = CGSize(width: bounds.width, height: .greatestFiniteMagnitude)
        let glyphs = layoutManager.glyphRange(for: container)
        layoutManager.drawBackground(forGlyphRange: glyphs, at: .zero)
        layoutManager.drawGlyphs(forGlyphRange: glyphs, at: .zero)
    }

    /// Only a link takes a click; anywhere else the click reaches the view under the text. The point is in the
    /// superview's coordinates, and every view of the page is flipped, so the frame's origin takes it to this view's.
    override package func hitTest(_ point: NSPoint) -> NSView? {
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        return link(at: local) == nil ? nil : self
    }

    /// A click on a link follows it.
    override package func mouseDown(with event: NSEvent) {
        if let link = link(at: convert(event.locationInWindow, from: nil)) {
            followed(link)
        }
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The pointing hand over the links.
    override package func resetCursorRects() {
        for link in links {
            for rect in rects(of: link.range) {
                addCursorRect(rect, cursor: .pointingHand)
            }
        }
    }

    /// The click that only brings Fabric forward does nothing.
    override package func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        false
    }
}
