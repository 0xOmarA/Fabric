package import AppKit
package import FabricPresentation
package import FabricCore
internal import FabricSearch
internal import FabricStrings

/// The geometry of the results card's rows (DESIGN.md 3.6.3, 3.6.4, 3.6.6, C64).
nonisolated package enum SearchRowMetrics {
    /// The side inset of notes, headers and conversation rows.
    package static let sideInset: CGFloat = 18
    /// The side margin of message cards.
    package static let cardMargin: CGFloat = 14
    /// The space between message cards.
    package static let cardGap: CGFloat = 6
    /// A message card's corner radius.
    package static let cardRadius: CGFloat = 10
    /// A message card's padding.
    package static let cardTop: CGFloat = 9
    /// A message card's side padding.
    package static let cardSide: CGFloat = 12
    /// A message card's bottom padding.
    package static let cardBottom: CGFloat = 10
    /// The context line's height.
    package static let contextHeight: CGFloat = 15
    /// The space between the context line and the sender.
    package static let senderGap: CGFloat = 6
    /// The sender's avatar.
    package static let avatar: CGFloat = 28
    /// The space between the avatar and the name.
    package static let avatarGap: CGFloat = 10
    /// The name line's height.
    package static let nameHeight: CGFloat = 18
    /// The space between the sender's name label and the date label after it: with the labels' padding, 8 pt between
    /// their inks.
    package static let nameToTime: CGFloat = 4
    /// The body's line height.
    package static let bodyLine: CGFloat = 19
    /// The most body lines.
    package static let bodyLines = 4
    /// A conversation row's height.
    package static let conversationRow: CGFloat = 46
    /// A conversation row's tile.
    package static let tile: CGFloat = 32
    /// A group header's height: 10 above, the line, 4 below.
    package static let groupHeader: CGFloat = 32
    /// A thumbnail's side.
    package static let thumbnail: CGFloat = 96
    /// The space between thumbnails.
    package static let thumbnailGap: CGFloat = 6
    /// A document row's height.
    package static let documentRow: CGFloat = 52
    /// The server row's height.
    package static let serverRow: CGFloat = 34
    /// The space above the server row.
    package static let serverRowTop: CGFloat = 12

    /// The body's attributes for measuring and drawing.
    static func bodyAttributes(colour: NSColor) -> [NSAttributedString.Key: Any] {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = bodyLine
        paragraph.maximumLineHeight = bodyLine
        paragraph.lineBreakMode = .byWordWrapping
        return [.font: FabricFont.font(size: 13.5, weight: .regular, design: .standard), .foregroundColor: colour, .paragraphStyle: paragraph]
    }

    /// How many body lines `text` takes at `width`, at most four.
    package static func bodyLineCount(_ text: String, width: CGFloat) -> Int {
        guard width > 0, !text.isEmpty else {
            return 1
        }
        let bounds = NSAttributedString(string: text, attributes: bodyAttributes(colour: .clear))
            .boundingRect(with: CGSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return min(max(Int((bounds.height / bodyLine).rounded(.up)), 1), bodyLines)
    }

    /// The width the body wraps at in a list `width` wide.
    static func bodyWidth(listWidth width: CGFloat) -> CGFloat {
        width - 2 * cardMargin - 2 * cardSide - avatar - avatarGap
    }

    /// The height of `card` in a list `width` wide, with the gap below it.
    static func cardHeight(_ card: SearchMessageCard, width: CGFloat) -> CGFloat {
        let lines: Int
        switch card.hit.kind {
        case .message: lines = bodyLineCount(card.hit.text.revealForDisplay(), width: bodyWidth(listWidth: width))
        case .roomNameChange, .roomTopicChange: lines = 1
        }
        let sender = max(avatar, nameHeight + CGFloat(lines) * bodyLine)
        return cardTop + contextHeight + senderGap + sender + cardBottom + cardGap
    }

    /// The coverage note's height in a list `width` wide.
    static func noteHeight(_ text: String, width: CGFloat) -> CGFloat {
        let bounds = NSAttributedString(string: text, attributes: [.font: FabricFont.font(size: 12.5, weight: .regular, design: .standard)])
            .boundingRect(with: CGSize(width: max(width - 2 * sideInset - 19, 1), height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin])
        return 10 + max(bounds.height.rounded(.up), 16) + 6
    }

    /// The height of `item` in a list `width` wide.
    package static func height(of item: SearchListItem, width: CGFloat) -> CGFloat {
        switch item {
        case .coverageNote(let note): noteHeight(SearchWords.note(note), width: width)
        case .groupHeader: groupHeader
        case .conversation: conversationRow
        case .visuals: thumbnailGap + thumbnail + thumbnailGap
        case .document: documentRow
        case .message(let card): cardHeight(card, width: width)
        case .skeleton: cardTop + contextHeight + senderGap + avatar + 8 + cardBottom + cardGap
        case .empty: SearchEmptyRowView.titleTop + 24 + 6 + 3 * 22 + 40
        case .unavailable: 96
        case .serverRow: serverRowTop + serverRow
        case .serverFootnote: 7 + 15 + 7
        }
    }
}

/// Text marked where it matches (3.6.3): matched words on `searchMatchFill` behind `searchMatchText`, Semibold; what is
/// marked is what matched (`SearchMarks`), never a fragment inside another word.
nonisolated enum SearchMarking {
    /// `text` in `attributes`, with the ranges matching `marks` under `rule` marked.
    static func marked(
        _ text: String, marks: [String], rule: SearchMarkRule = .message, attributes: [NSAttributedString.Key: Any], bold: NSFont
    ) -> NSAttributedString {
        let marked = NSMutableAttributedString(string: text, attributes: attributes)
        let query = marks.joined(separator: " ")
        for range in SearchMarks.ranges(in: text, query: query, rule: rule) {
            let span = NSRange(range, in: text)
            marked.addAttributes(
                [.backgroundColor: FabricColor.color(.searchMatchFill), .foregroundColor: FabricColor.color(.searchMatchText), .font: bold], range: span)
        }
        return marked
    }

    /// A conversation's name for `query` (DESIGN 3.6.2, 3.6.3): its matched word beginnings marked (`SearchMarkRule.name`),
    /// and, when nothing in the name matched and an address did (the directory offered it by its address), that
    /// address after it in `addressColour`, its local part's match marked.
    static func conversationName(
        _ conversation: SearchConversation, query: String, attributes: [NSAttributedString.Key: Any], bold: NSFont, addressColour: NSColor
    ) -> NSAttributedString {
        let title = NSMutableAttributedString(attributedString: marked(conversation.name, marks: [query], rule: .name, attributes: attributes, bold: bold))
        guard let address = conversation.matchedAddress(for: query) else {
            return title
        }
        var quiet = attributes
        quiet[.foregroundColor] = addressColour
        let local = SearchConversation.localPart(of: address)
        title.append(NSAttributedString(string: "  ", attributes: quiet))
        title.append(marked(local, marks: [query], rule: .name, attributes: quiet, bold: bold))
        title.append(NSAttributedString(string: String(address.dropFirst(local.count)), attributes: quiet))
        return title
    }
}

/// A label of one line, tail-truncated, drawing no background.
@MainActor
func searchLabel(_ font: NSFont, lines: Int = 1) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = font
    label.maximumNumberOfLines = lines
    label.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
    label.cell?.truncatesLastVisibleLine = true
    label.drawsBackground = false
    label.isSelectable = false
    return label
}

/// The base of every row of the results list: flipped, drawing no table selection, its colours re-resolved when the
/// appearance changes.
package class SearchRowView: NSTableRowView {
    /// The element VoiceOver reads and presses for the row (`RowPressTarget`), installed once the row says what it reads
    /// as: a press on the cell AppKit makes of the row view answers failure out of process although it acts.
    package let pressTarget = RowPressTarget()
    /// What the row reads.
    private var spoken = ""

    /// A row.
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    /// Whether the row reads through its target: it said what it reads as.
    private(set) var readsThroughTarget = false

    /// Makes the row read as `role` named `label`, through its target.
    func reads(as role: NSAccessibility.Role, _ label: String) {
        if !readsThroughTarget {
            readsThroughTarget = true
            pressTarget.install(in: self)
            pressTarget.read = { [weak self] in self?.spoken }
        }
        pressTarget.role = role
        spoken = label
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The table's selection is drawn by the card itself.
    override package func drawSelection(in dirtyRect: NSRect) {}

    /// No row background.
    override package func drawBackground(in dirtyRect: NSRect) {}

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// Re-resolves layer colours in the row's appearance.
    func refreshColours() {}

    /// Shows the hover look when `target`, the list's hover, is this row's result; rows that are no result have none.
    func showHover(of target: SearchHoverTarget?) {}

    /// Whether the arrows put the list's selection on this row, which is no result (the server row, the unavailable
    /// state's row): its button shows the keyboard's ring, and Return presses it.
    var keyboardChosen = false {
        didSet {
            if keyboardChosen != oldValue {
                keyboardChosenChanged()
            }
        }
    }

    /// The row shows or drops the keyboard's ring on its button.
    func keyboardChosenChanged() {}

    /// The cgColor of `role` in the row's appearance.
    func cg(_ role: ColourRole) -> CGColor {
        var colour = CGColor.clear
        effectiveAppearance.performAsCurrentDrawingAppearance {
            colour = FabricColor.color(role).cgColor
        }
        return colour
    }
}

/// The coverage note (3.6.3): `checkmark.shield` 13 pt, then 12.5 pt `metaText`, 10 pt above, 18 pt side insets.
final class SearchNoteRowView: SearchRowView {
    /// The shield.
    private let shield = DecorativeImageView()
    /// The sentences.
    private let text = searchLabel(FabricFont.font(size: 12.5, weight: .regular, design: .standard), lines: 0)

    /// A note.
    init(note: SearchCoverageNote) {
        super.init(frame: .zero)
        shield.image = FabricSymbol.image(SymbolUse(.checkmarkShield, 13))
        shield.contentTintColor = FabricColor.color(.metaText)
        text.stringValue = SearchWords.note(note)
        text.textColor = FabricColor.color(.metaText)
        addSubview(shield)
        addSubview(text)
        reads(as: .staticText, text.stringValue)
    }

    /// Notes are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Places the shield and the sentences.
    override func layout() {
        super.layout()
        let inset = SearchRowMetrics.sideInset
        shield.frame = CGRect(x: inset, y: 10, width: 15, height: 16)
        let x = shield.frame.maxX + 4
        text.frame = CGRect(x: x, y: 10, width: max(bounds.width - x - inset, 0), height: max(bounds.height - 16, 16))
    }
}

/// A group header of the All tab (3.6.3): 13 pt Bold `bodyText`, 10 pt above, and "Show All 5" trailing where the
/// group is cut.
final class SearchGroupHeaderView: SearchRowView {
    /// The title.
    private let title = searchLabel(FabricFont.font(size: 13, weight: .bold, design: .standard))
    /// "Show All n": the shared link, underlined under the pointer, with the pointing hand and the first click.
    let showAll: ContentLinkButton
    /// The group's tab.
    let tab: SearchTab

    /// A header of `tab`'s group, cut at `count` when given.
    init(tab: SearchTab, showAll count: Int?, target: AnyObject?, action: Selector?) {
        self.tab = tab
        showAll = ContentLinkButton(title: count.map { L10n.searchShowAll(count: $0) } ?? "", font: FabricFont.font(size: 12.5, weight: .semibold, design: .standard))
        super.init(frame: .zero)
        title.stringValue = SearchWords.tab(tab)
        title.textColor = FabricColor.color(.bodyText)
        addSubview(title)
        showAll.isHidden = count == nil
        showAll.target = target
        showAll.action = action
        addSubview(showAll)
        reads(as: .group, title.stringValue)
    }

    /// Headers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Places the title and Show All.
    override func layout() {
        super.layout()
        let inset = SearchRowMetrics.sideInset
        showAll.sizeToFit()
        showAll.frame = CGRect(x: bounds.width - inset - showAll.frame.width, y: 10, width: showAll.frame.width, height: 18)
        title.frame = CGRect(x: inset, y: 10, width: max(showAll.frame.minX - inset - 8, 0), height: 18)
    }
}

/// A conversation result [C64]: a 32 pt tile, the name with its matches marked, and the second line.
final class SearchConversationRowView: SearchRowView {
    /// The tile behind a glyph.
    private let tile = NSView()
    /// The glyph.
    private let glyph = DecorativeImageView()
    /// The avatar of a direct conversation or a space.
    private let avatar = AvatarView(side: SearchRowMetrics.tile, surface: .card)
    /// The name.
    private let name = searchLabel(FabricFont.font(size: 14, weight: .semibold, design: .standard))
    /// The shield of an unencrypted room.
    private let shield = DecorativeImageView()
    /// The second line.
    private let line = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
    /// The conversation.
    let conversation: SearchConversation
    /// Whether the row is chosen.
    var chosen = false {
        didSet { refreshColours() }
    }
    /// Whether the pointer is over the row.
    private(set) var hovered = false {
        didSet {
            if hovered != oldValue {
                refreshColours()
            }
        }
    }

    /// A row of `conversation` with `query`'s matches marked.
    init(conversation: SearchConversation, query: String, avatars: (any RoomAvatarImages)? = nil) {
        self.conversation = conversation
        super.init(frame: .zero)
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 8
        tile.layer?.cornerCurve = .continuous
        addSubview(tile)
        tile.addSubview(glyph)
        addSubview(avatar)
        switch conversation.mark {
        case .publicRoom, .privateRoom:
            avatar.isHidden = true
            glyph.image = FabricSymbol.image(SymbolUse(conversation.mark == .privateRoom ? .lock : .number, 15, .semibold))
            glyph.contentTintColor = FabricColor.color(.bodyText)
        case .person(let user), .group(let user):
            tile.isHidden = true
            avatar.show(.defaultAvatar(userID: user), photo: conversation.photo, from: avatars)
        case .personNotKnown:
            tile.isHidden = true
            avatar.show(.personNotKnown)
        case .space:
            tile.isHidden = true
            avatar.show(.roomMonogram(roomID: conversation.room.rawValue, name: conversation.name))
        }
        let nameFont = FabricFont.font(size: 14, weight: .semibold, design: .standard)
        name.attributedStringValue = SearchMarking.conversationName(
            conversation, query: query, attributes: [.font: nameFont, .foregroundColor: FabricColor.color(.nameText)], bold: nameFont,
            addressColour: FabricColor.color(.metaText))
        if case .notEncrypted = conversation.line {
            shield.image = FabricSymbol.image(SymbolUse(.shieldSlash, 11))
            shield.contentTintColor = FabricColor.color(.metaText)
        }
        shield.isHidden = shield.image == nil
        line.stringValue = SearchWords.line(conversation.line)
        line.textColor = FabricColor.color(.metaText)
        for view in [name, shield, line] as [NSView] {
            addSubview(view)
        }
        reads(as: .cell, "\(conversation.name), \(line.stringValue)")
        refreshColours()
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Places the tile, the name and the line.
    override func layout() {
        super.layout()
        let inset = SearchRowMetrics.sideInset
        let side = SearchRowMetrics.tile
        let tileFrame = CGRect(x: inset, y: (bounds.height - side) / 2, width: side, height: side)
        tile.frame = tileFrame
        avatar.frame = tileFrame
        glyph.frame = CGRect(x: (side - 18) / 2, y: (side - 18) / 2, width: 18, height: 18)
        let x = tileFrame.maxX + 10
        let width = max(bounds.width - x - inset, 0)
        name.frame = CGRect(x: x, y: 5, width: width, height: 19)
        var lineX = x
        if !shield.isHidden {
            shield.frame = CGRect(x: x, y: 26, width: 13, height: 13)
            lineX = shield.frame.maxX + 3
        }
        line.frame = CGRect(x: lineX, y: 25, width: max(bounds.width - lineX - inset, 0), height: 16)
    }

    /// The pointer is over this conversation's row or not.
    override func showHover(of target: SearchHoverTarget?) {
        hovered = target == .conversation(conversation.room)
    }

    /// The tile's fill, the chosen row's tint, and `rowHover` under the pointer (C64).
    override func refreshColours() {
        tile.layer?.backgroundColor = cg(.tileFill)
        layer?.backgroundColor = chosen ? cg(.selectedCardTint) : hovered ? cg(.rowHover) : CGColor.clear
    }
}

/// A message card [C64]: the context line, the sender's avatar, name with the date in grey right after it (Slack's
/// `search/021`: "Lisa Zhang  Jan 5th", their baselines shared, as the transcript's name row sets its time) and body, on
/// `resultCard` with its edge; the chosen card takes `selectedCardTint` and a 1.5 pt `accent` edge.
package final class SearchMessageCardView: SearchRowView {
    /// The card's surface.
    package let surface = FlippedClearView()
    /// The tint of the chosen card.
    private let tint = CALayer()
    /// The context symbol.
    private let contextGlyph = DecorativeImageView()
    /// The context text.
    package let context = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
    /// The "On Server" chip.
    package let chip = FlippedClearView()
    /// The chip's globe.
    private let chipGlobe = DecorativeImageView()
    /// The chip's words.
    private let chipText = searchLabel(FabricFont.font(size: 10.5, weight: .semibold, design: .standard))
    /// The date, after the name.
    package let time = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
    /// The sender's avatar.
    private let avatar = AvatarView(side: SearchRowMetrics.avatar, surface: .card)
    /// The sender's name.
    package let name = searchLabel(FabricFont.font(size: 13.5, weight: .bold, design: .standard))
    /// The body.
    private let body = searchLabel(FabricFont.font(size: 13.5, weight: .regular, design: .standard), lines: SearchRowMetrics.bodyLines)
    /// The card.
    package let card: SearchMessageCard
    /// Whether the card is chosen.
    package var chosen = false {
        didSet { refreshColours() }
    }
    /// Whether the pointer is over the card.
    package private(set) var hovered = false {
        didSet {
            if hovered != oldValue {
                refreshColours()
            }
        }
    }

    /// A card showing `card`.
    package init(card: SearchMessageCard, avatars: (any RoomAvatarImages)? = nil) {
        self.card = card
        super.init(frame: .zero)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = SearchRowMetrics.cardRadius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.masksToBounds = true
        surface.layer?.addSublayer(tint)
        addSubview(surface)
        contextGlyph.image = FabricSymbol.image(SymbolUse(SearchWords.contextSymbol(card.context), 11))
        contextGlyph.contentTintColor = FabricColor.color(.metaText)
        context.stringValue = SearchWords.context(card.context)
        context.textColor = FabricColor.color(.metaText)
        if case .thread(let room, .privateRoom) = card.context, let font = context.font {
            // A private room's thread names the room with its padlock, as the sidebar does.
            context.attributedStringValue = SearchLockText.text(
                context.stringValue, name: room, attributes: [.font: font, .foregroundColor: FabricColor.color(.metaText)])
        }
        time.stringValue = card.time
        time.textColor = FabricColor.color(.metaText)
        chip.wantsLayer = true
        chip.layer?.cornerRadius = 8
        chip.isHidden = !card.onServer
        chipGlobe.image = FabricSymbol.image(SymbolUse(.globe, 9))
        chipGlobe.contentTintColor = FabricColor.color(.metaText)
        chipText.stringValue = L10n.searchOnServerChip()
        chipText.textColor = FabricColor.color(.metaText)
        chip.addSubview(chipGlobe)
        chip.addSubview(chipText)
        if let user = card.sender.user {
            avatar.show(person: user, photo: card.sender.photo, in: card.hit.room, from: avatars)
        }
        name.stringValue = card.sender.name
        name.textColor = FabricColor.color(.nameText)
        body.attributedStringValue = Self.body(of: card)
        for view in [contextGlyph, context, chip, time, avatar, name, body] as [NSView] {
            surface.addSubview(view)
        }
        reads(as: .cell, SearchWords.spoken(card))
        refreshColours()
    }

    /// Cards are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The body: the event's text with its matches marked; a name or topic change in the system row's italic meta
    /// type.
    package static func body(of card: SearchMessageCard) -> NSAttributedString {
        let text = card.hit.text.revealForDisplay()
        let bold = FabricFont.font(size: 13.5, weight: .semibold, design: .standard)
        switch card.hit.kind {
        case .message:
            return SearchMarking.marked(text, marks: card.marks, attributes: SearchRowMetrics.bodyAttributes(colour: FabricColor.color(.bodyText)), bold: bold)
        case .roomNameChange, .roomTopicChange:
            var attributes = SearchRowMetrics.bodyAttributes(colour: FabricColor.color(.metaText))
            attributes[.font] = FabricFont.font(size: 13, weight: .regular, design: .standard, slant: .italic)
            let sender = UserText(card.sender.name)
            let line =
                card.hit.kind == .roomNameChange
                ? L10n.searchRoomNamed(sender: sender, name: UserText(text)) : L10n.searchTopicChanged(sender: sender, topic: UserText(text))
            return SearchMarking.marked(line, marks: card.marks, attributes: attributes, bold: bold)
        }
    }

    /// Places the card and its parts.
    override package func layout() {
        super.layout()
        let margin = SearchRowMetrics.cardMargin
        let frame = CGRect(x: margin, y: 0, width: max(bounds.width - 2 * margin, 0), height: max(bounds.height - SearchRowMetrics.cardGap, 0))
        surface.frame = frame
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = surface.bounds
        CATransaction.commit()
        let side = SearchRowMetrics.cardSide
        let top = SearchRowMetrics.cardTop
        let width = frame.width
        contextGlyph.frame = CGRect(x: side, y: top + 1, width: 13, height: 13)
        context.sizeToFit()
        var x = contextGlyph.frame.maxX + 4
        let chipWidth: CGFloat = chip.isHidden ? 0 : 6 + 11 + 3 + chipText.fittingSize.width + 7
        let contextWidth = min(context.frame.width, max(width - side - x - (chipWidth > 0 ? chipWidth + 6 : 0), 0))
        context.frame = CGRect(x: x, y: top, width: contextWidth, height: SearchRowMetrics.contextHeight)
        x = context.frame.maxX + 6
        if !chip.isHidden {
            chip.frame = CGRect(x: x, y: top - 0.5, width: chipWidth, height: 16)
            chipGlobe.frame = CGRect(x: 6, y: 3, width: 11, height: 10)
            chipText.frame = CGRect(x: 20, y: 1, width: chipText.fittingSize.width, height: 14)
        }
        let senderTop = top + SearchRowMetrics.contextHeight + SearchRowMetrics.senderGap
        avatar.frame = CGRect(x: side, y: senderTop, width: SearchRowMetrics.avatar, height: SearchRowMetrics.avatar)
        let textX = avatar.frame.maxX + SearchRowMetrics.avatarGap
        let textWidth = max(width - textX - side, 0)
        // The date follows the name's words, 8 pt of clear space between their inks as Slack's 9 pt at its 15 pt name
        // (`search/021`); the labels' own 2 pt of padding each side makes up the rest. A long name gives way to it.
        time.sizeToFit()
        let timeWidth = time.stringValue.isEmpty ? 0 : ceil(time.frame.width)
        let gap = timeWidth > 0 ? SearchRowMetrics.nameToTime : 0
        let nameWidth = min(ceil(name.fittingSize.width), max(textWidth - timeWidth - gap, 0))
        name.frame = CGRect(x: textX, y: senderTop - 1, width: nameWidth, height: SearchRowMetrics.nameHeight)
        let nameAscender = name.font?.ascender ?? 0
        let timeAscender = time.font?.ascender ?? 0
        time.frame = CGRect(
            x: name.frame.maxX + gap, y: name.frame.minY + nameAscender - timeAscender, width: timeWidth, height: time.frame.height)
        let bodyTop = name.frame.maxY + 1
        body.frame = CGRect(x: textX, y: bodyTop, width: textWidth, height: max(frame.height - bodyTop - SearchRowMetrics.cardBottom + 2, 0))
    }

    /// The tint the card draws over its surface now: the chosen tint, `rowHover`, or clear (tests read what is drawn).
    package var drawnTint: CGColor? {
        tint.backgroundColor
    }

    /// The pointer is over this card or not.
    override func showHover(of target: SearchHoverTarget?) {
        hovered = target == .message(card.hit.event)
    }

    /// The card's fill, edge and tint: the chosen card's, else `rowHover` under the pointer.
    override func refreshColours() {
        guard let layer = surface.layer else {
            return
        }
        layer.backgroundColor = cg(.resultCard)
        tint.backgroundColor = chosen ? cg(.selectedCardTint) : hovered ? cg(.rowHover) : CGColor.clear
        layer.borderColor = chosen ? cg(.accent) : cg(.resultCardEdge)
        layer.borderWidth = chosen ? 1.5 : 1
        chip.layer?.backgroundColor = cg(.tileFill)
    }
}

/// A row of photo and video thumbnails (3.6.3): 96 pt squares, radius 8, a 1 pt `hairline`, 6 pt apart, each with the
/// sender's 20 pt avatar at its top trailing corner.
package final class SearchVisualsRowView: SearchRowView {
    /// The thumbnails.
    private var tiles: [(tile: SearchTileView, glyph: NSImageView, avatar: AvatarView, play: VideoPlayMark)] = []
    /// The files.
    package let files: [SearchFileResult]
    /// The chosen file's event, whose tile takes the chosen card's 1.5 pt `accent` edge.
    package internal(set) var chosen: EventId? {
        didSet { refreshColours() }
    }
    /// A click on a tile: its index and the click count (two opens Quick Look).
    var tileClicked: (Int, Int) -> Void = { _, _ in }

    /// A row of `files`, showing the thumbnails `pictures` holds.
    init(files: [SearchFileResult], pictures: [EventId: CGImage], avatars: (any RoomAvatarImages)? = nil) {
        self.files = files
        super.init(frame: .zero)
        for (index, file) in files.enumerated() {
            let tile = SearchTileView()
            tile.wantsLayer = true
            tile.layer?.cornerRadius = 8
            tile.layer?.cornerCurve = .continuous
            tile.layer?.masksToBounds = true
            tile.layer?.contentsGravity = .resizeAspectFill
            tile.layer?.borderWidth = 1
            tile.setAccessibilityElement(true)
            tile.setAccessibilityRole(.button)
            tile.setAccessibilityLabel(file.name)
            tile.toolTip = file.name
            tile.clicked = { [weak self] count in self?.tileClicked(index, count) }
            let glyph = DecorativeImageView()
            glyph.image = FabricSymbol.image(SymbolUse(file.media?.kind == .video ? .filmFill : .photoFill, 22))
            glyph.contentTintColor = FabricColor.color(.metaText)
            tile.addSubview(glyph)
            let play = VideoPlayMark()
            if let media = file.media, media.kind == .video, case .request = GalleryMediaRequests.original(of: GalleryEntry(media)) {
                glyph.isHidden = true
            } else {
                play.isHidden = true
            }
            tile.addSubview(play)
            let avatar = AvatarView(side: 20, surface: .card)
            if let user = file.sender.user {
                avatar.show(person: user, photo: file.sender.photo, in: file.room, from: avatars)
            }
            addSubview(tile)
            addSubview(avatar)
            tiles.append((tile, glyph, avatar, play))
        }
        for file in files {
            if let picture = pictures[file.event] {
                show(picture, for: file.event)
            }
        }
        refreshColours()
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The index of the tile at `point` (the row's coordinates), if one is there.
    package func tileIndex(at point: CGPoint) -> Int? {
        tiles.firstIndex { $0.tile.frame.contains(point) }
    }

    /// The tile of the file at `index`, for tests and VoiceOver.
    package func tile(at index: Int) -> SearchTileView? {
        tiles.indices.contains(index) ? tiles[index].tile : nil
    }

    /// Shows the decoded thumbnail of `event`'s file in its tile.
    func show(_ picture: CGImage, for event: EventId) {
        guard let index = files.firstIndex(where: { $0.event == event }) else {
            return
        }
        let (tile, glyph, _, _) = tiles[index]
        tile.layer?.contents = picture
        glyph.isHidden = true
    }

    /// Places the thumbnails.
    override package func layout() {
        super.layout()
        let side = SearchRowMetrics.thumbnail
        var x = SearchRowMetrics.sideInset
        for (tile, glyph, avatar, play) in tiles {
            tile.frame = CGRect(x: x, y: SearchRowMetrics.thumbnailGap, width: side, height: side)
            glyph.frame = CGRect(x: (side - 26) / 2, y: (side - 22) / 2, width: 26, height: 22)
            play.centre(in: tile.bounds)
            avatar.frame = CGRect(x: tile.frame.maxX - 20 - 5, y: tile.frame.minY + 5, width: 20, height: 20)
            x += side + SearchRowMetrics.thumbnailGap
        }
    }

    /// The tiles' fill and edge: the chosen file's tile edged in `accent`.
    override package func refreshColours() {
        for (item, file) in zip(tiles, files) {
            let tile = item.tile
            let isChosen = file.event == chosen
            tile.layer?.backgroundColor = cg(.tileFill)
            tile.layer?.borderColor = isChosen ? cg(.accent) : cg(.hairline)
            tile.layer?.borderWidth = isChosen ? 1.5 : 1
        }
    }
}

/// A photo or video tile of the Files results: a click chooses its file, a double-click opens Quick Look.
package final class SearchTileView: NSView {
    /// A click, with its click count.
    var clicked: (Int) -> Void = { _ in }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The tile takes the click, which the table would otherwise read as a click on the row.
    override package func mouseDown(with event: NSEvent) {
        clicked(event.clickCount)
    }

    /// VoiceOver's press chooses the file.
    override package func accessibilityPerformPress() -> Bool {
        clicked(1)
        return true
    }
}

/// A document result (3.6.3): a 36 pt thumbnail (radius 6), the name with its matches marked, and "Ava Chen ·
/// #design-review · Oct 12".
final class SearchDocumentRowView: SearchRowView {
    /// The thumbnail's tile.
    private let tile = NSView()
    /// The thumbnail's glyph.
    private let glyph = DecorativeImageView()
    /// The name.
    private let name = searchLabel(FabricFont.font(size: 13.5, weight: .semibold, design: .standard))
    /// The second line.
    private let line = searchLabel(FabricFont.font(size: 12, weight: .regular, design: .standard))
    /// The file.
    let file: SearchFileResult
    /// Whether the document is the chosen result.
    var chosen = false {
        didSet { refreshColours() }
    }
    /// Whether the pointer is over the row.
    private(set) var hovered = false {
        didSet {
            if hovered != oldValue {
                refreshColours()
            }
        }
    }

    /// A row of `file`, `query`'s matches marked.
    init(file: SearchFileResult, query: String) {
        self.file = file
        super.init(frame: .zero)
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 6
        glyph.image = FabricSymbol.image(SymbolUse(.docFill, 16))
        glyph.contentTintColor = FabricColor.color(.metaText)
        tile.addSubview(glyph)
        let font = FabricFont.font(size: 13.5, weight: .semibold, design: .standard)
        name.attributedStringValue = SearchMarking.marked(file.name, marks: [query], attributes: [.font: font, .foregroundColor: FabricColor.color(.nameText)], bold: font)
        line.stringValue = [file.sender.name, file.roomName, file.date].filter { !$0.isEmpty }.joined(separator: " · ")
        line.textColor = FabricColor.color(.metaText)
        for view in [tile, name, line] as [NSView] {
            addSubview(view)
        }
        reads(as: .cell, "\(file.name), \(line.stringValue)")
        refreshColours()
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Places the thumbnail and the lines.
    override func layout() {
        super.layout()
        let inset = SearchRowMetrics.sideInset
        tile.frame = CGRect(x: inset, y: 8, width: 36, height: 36)
        glyph.frame = CGRect(x: 9, y: 8, width: 18, height: 20)
        let x = tile.frame.maxX + 10
        name.frame = CGRect(x: x, y: 8, width: max(bounds.width - x - inset, 0), height: 18)
        line.frame = CGRect(x: x, y: 27, width: max(bounds.width - x - inset, 0), height: 16)
    }

    /// The pointer is over this document's row or not.
    override func showHover(of target: SearchHoverTarget?) {
        hovered = target == .document(file.event)
    }

    /// The thumbnail's fill, the chosen row's tint as a conversation row's, and `rowHover` under the pointer.
    override func refreshColours() {
        tile.layer?.backgroundColor = cg(.tileFill)
        layer?.backgroundColor = chosen ? cg(.selectedCardTint) : hovered ? cg(.rowHover) : CGColor.clear
    }
}

/// A loading card (C38): a 28 pt rounded block and 8 pt bars at 210 and 420 pt in `skeleton`, no shimmer.
final class SearchSkeletonRowView: SearchRowView {
    /// The block and the bars.
    private let shapes = [NSView(), NSView(), NSView()]

    /// A loading card.
    init() {
        super.init(frame: .zero)
        for shape in shapes {
            shape.wantsLayer = true
            addSubview(shape)
        }
        shapes[0].layer?.cornerRadius = 6
        shapes[1].layer?.cornerRadius = 4
        shapes[2].layer?.cornerRadius = 4
        hideFromVoiceOver(because: .loading)
        refreshColours()
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Places the block and the bars.
    override func layout() {
        super.layout()
        let x = SearchRowMetrics.cardMargin + SearchRowMetrics.cardSide
        let available = max(bounds.width - x - SearchRowMetrics.cardMargin - SearchRowMetrics.cardSide - 38, 0)
        shapes[0].frame = CGRect(x: x, y: 18, width: 28, height: 28)
        shapes[1].frame = CGRect(x: x + 38, y: 20, width: min(210, available), height: 8)
        shapes[2].frame = CGRect(x: x + 38, y: 36, width: min(420, available), height: 8)
    }

    /// The skeleton fill.
    override func refreshColours() {
        for shape in shapes {
            shape.layer?.backgroundColor = cg(.skeleton)
        }
    }
}

/// The empty state of a tab (3.6.6), as Slack's "Nothing turned up" (`states/070`, `gallery-2026-11/01-desktop-app/
/// slack-product-search`): no symbol; "Nothing turned up" in 17 pt Bold `nameText` and "You may want to try using
/// different keywords, checking for typos, or adjusting filters." in 15 pt `bodyText` on 22 pt lines, at most 460 pt
/// wide so it wraps as Slack's does, both centred, the title's top `titleTop` under the row's. Slack's "Give feedback"
/// sentence is Slack's own feature and is left out.
package final class SearchEmptyRowView: SearchRowView {
    /// The title's top in the row.
    package static let titleTop: CGFloat = 48
    /// The hint's widest line, Slack's 456 pt (`states/070`).
    package static let hintWidth: CGFloat = 460
    /// The title.
    package let title = searchLabel(FabricFont.font(size: 17, weight: .bold, design: .standard))
    /// The hint.
    package let hint = searchLabel(FabricFont.font(size: 15, weight: .regular, design: .standard), lines: 3)

    /// The empty state of `tab`.
    package init(tab: SearchTab) {
        super.init(frame: .zero)
        title.stringValue = SearchWords.empty(tab)
        title.textColor = FabricColor.color(.nameText)
        title.alignment = .center
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.minimumLineHeight = 22
        paragraph.maximumLineHeight = 22
        hint.attributedStringValue = NSAttributedString(
            string: L10n.searchNoResultsHint(),
            attributes: [.font: hint.font as Any, .paragraphStyle: paragraph, .foregroundColor: FabricColor.color(.bodyText)])
        for view in [title, hint] as [NSView] {
            addSubview(view)
        }
        reads(as: .staticText, "\(title.stringValue). \(hint.stringValue)")
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Centres the state.
    override package func layout() {
        super.layout()
        let width = min(max(bounds.width - 36, 0), Self.hintWidth)
        let x = ((bounds.width - width) / 2).rounded()
        title.frame = CGRect(x: 18, y: Self.titleTop, width: max(bounds.width - 36, 0), height: 24)
        let height = hint.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        hint.frame = CGRect(x: x, y: title.frame.maxY + 6, width: width, height: height)
    }
}

/// An outlined button: a 1 pt `controlEdge` capsule of radius `radius` around its title; `rowHover` while the pointer is
/// over it where a click reaches it and that fill once more while it is pressed (C67's outlined button), the pointing
/// hand there, and the keyboard's 2 pt `focusRing` edge while the arrows have its row selected.
package final class SearchOutlinedButton: NSButton, PointerHoverable {
    /// The corner radius.
    private let radius: CGFloat
    /// The hover: only where the pointer is over the button and a click there would reach it.
    private let pointerHover = PointerHover(activity: .activeInActiveApp)
    /// The pointing hand where a click on the button acts.
    package let pointerHand = PointerHand()
    /// Whether the pointer is over the button.
    package private(set) var isHovered = false {
        didSet { refresh() }
    }
    /// Whether the mouse is down on it: the cell's tracking highlights it.
    package private(set) var isPressed = false {
        didSet { refresh() }
    }
    /// Whether the arrows have its row selected.
    package var keyboardChosen = false {
        didSet { refresh() }
    }

    /// Shows or drops the hover fill as the pointer hover changed.
    package func pointerHoverChanged(_ hovered: Bool) {
        isHovered = hovered && isEnabled
    }

    /// The cell's tracking highlights or unhighlights the button: the pressed fill follows.
    override package func highlight(_ flag: Bool) {
        super.highlight(flag)
        isPressed = flag
    }

    /// The state the button draws: pressed over hovered over rest.
    package var lookState: ContentButtonState {
        isPressed ? .pressed : isHovered ? .hovered : .rest
    }

    /// An outlined button titled `title` with `symbol` before it.
    init(title: String, symbol: SymbolName?, radius: CGFloat, target: AnyObject?, action: Selector?) {
        self.radius = radius
        super.init(frame: .zero)
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.borderWidth = 1
        self.title = title
        if let symbol {
            image = FabricSymbol.image(SymbolUse(symbol, 12.5, .semibold))
            imagePosition = .imageLeading
            imageHugsTitle = true
        }
        font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        self.target = target
        self.action = action
        pointerHover.install(on: self)
        pointerHand.install(on: self)
        refresh()
    }

    /// Buttons are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Re-resolves the edge and the title's colour.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// Whether the button can be pressed; a disabled one draws at the system's disabled look and takes no hover.
    override package var isEnabled: Bool {
        didSet {
            if !isEnabled {
                isHovered = false
            }
            refresh()
        }
    }

    /// The edge, the fill and the title in the button's appearance.
    func refresh() {
        let appearance = DesignAppearance(effectiveAppearance)
        // At rest the button keeps no fill of its own, as before, so the card shows through; hovered and pressed take the
        // outlined button's fills.
        let fill = lookState == .rest ? nil : ContentButtonLook.fill(of: .outlined, in: lookState, appearance: appearance)
        layer?.backgroundColor = (fill ?? .clear).cgColor
        layer?.borderWidth = keyboardChosen ? 2 : 1
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = keyboardChosen ? FabricColor.color(.focusRing).cgColor : FabricColor.color(.controlEdge).cgColor
            let ink = FabricColor.color(isEnabled ? .bodyText : .metaText)
            contentTintColor = ink
            attributedTitle = NSAttributedString(
                string: title, attributes: [.font: FabricFont.font(size: 13, weight: .semibold, design: .standard), .foregroundColor: ink])
        }
    }
}

/// The server search row (3.6.4): an outlined row button 34 pt tall, full width minus 28 pt, radius 9, 12 pt below the
/// last card; while searching, Slack's 16 pt arc spinner (`SlackSpinnerView`) and "Searching the Server…"; after a failure, the sentence with an
/// outline `exclamationmark.triangle` and an outlined Try Again; with nothing more found, the sentence alone.
package final class SearchServerRowView: SearchRowView {
    /// The row button ("Search Older Messages on the Server").
    package let button: SearchOutlinedButton
    /// Try Again after a failure.
    package let retry: SearchOutlinedButton
    /// The spinner while searching: Slack's arc, never the system's.
    package let spinner = SlackSpinnerView(side: 16)
    /// The sentence of the searching, failed and finished states.
    private let sentence = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
    /// The failure's triangle.
    private let triangle = DecorativeImageView()
    /// What the row shows.
    package private(set) var state = SearchServerRow.offered(enabled: true)

    /// A row whose buttons send `action` to `target`.
    package init(target: AnyObject?, action: Selector?) {
        button = SearchOutlinedButton(title: L10n.searchOnServer(), symbol: .magnifyingglass, radius: 9, target: target, action: action)
        retry = SearchOutlinedButton(title: L10n.searchTryAgain(), symbol: nil, radius: 9, target: target, action: action)
        super.init(frame: .zero)
        triangle.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13))
        triangle.contentTintColor = FabricColor.color(.metaText)
        sentence.textColor = FabricColor.color(.metaText)
        for view in [button, retry, spinner, sentence, triangle] as [NSView] {
            addSubview(view)
        }
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Shows `state`.
    package func show(_ state: SearchServerRow) {
        self.state = state
        button.isHidden = true
        retry.isHidden = true
        triangle.isHidden = true
        sentence.isHidden = true
        spinner.isHidden = true
        switch state {
        case .offered(let enabled):
            button.isHidden = false
            button.isEnabled = enabled
        case .searching:
            spinner.isHidden = false
            sentence.isHidden = false
            sentence.stringValue = SearchWords.serverRow(state)
        case .failed:
            sentence.isHidden = false
            triangle.isHidden = false
            retry.isHidden = false
            sentence.stringValue = SearchWords.serverRow(state)
        case .noneFound:
            sentence.isHidden = false
            sentence.stringValue = SearchWords.serverRow(state)
        }
        reads(as: .button, sentence.isHidden ? button.title : sentence.stringValue)
        pressTarget.press = { [weak self] in self?.pressShown() ?? false }
        needsLayout = true
    }

    /// VoiceOver's press on the row presses the button it shows (Search Older Messages on the Server, or Try Again); a
    /// row showing only its sentence does nothing.
    func pressShown() -> Bool {
        guard let shown = [button, retry].first(where: { !$0.isHidden && $0.isEnabled }) else {
            return false
        }
        shown.performClick(nil)
        return true
    }

    /// The arrows' selection shows on the button the row offers.
    override func keyboardChosenChanged() {
        button.keyboardChosen = keyboardChosen
        retry.keyboardChosen = keyboardChosen
    }

    /// Hides every part: the list holds no server row.
    func hide() {
        for view in [button, retry, spinner, sentence, triangle] as [NSView] {
            view.isHidden = true
        }
    }

    /// Places the button or the state's parts.
    override package func layout() {
        super.layout()
        let margin = SearchRowMetrics.cardMargin
        let top = SearchRowMetrics.serverRowTop
        let height = SearchRowMetrics.serverRow
        button.frame = CGRect(x: margin, y: top, width: max(bounds.width - 2 * margin, 0), height: height)
        sentence.sizeToFit()
        retry.sizeToFit()
        let retryWidth = retry.isHidden ? 0 : retry.frame.width + 24
        let lead: CGFloat = spinner.isHidden && triangle.isHidden ? 0 : 20
        let total = lead + sentence.frame.width + (retryWidth > 0 ? 10 + retryWidth : 0)
        var x = max((bounds.width - total) / 2, margin)
        let centre = top + height / 2
        spinner.frame = CGRect(x: x, y: centre - 8, width: 16, height: 16)
        triangle.frame = CGRect(x: x, y: centre - 8, width: 16, height: 15)
        x += lead
        sentence.frame = CGRect(x: x, y: centre - 8, width: sentence.frame.width, height: 17)
        retry.frame = CGRect(x: sentence.frame.maxX + 10, y: centre - 13, width: retryWidth, height: 26)
    }
}

/// The server's footnote (3.6.4): 11.5 pt `metaText`, centred, 7 pt above and below.
final class SearchFootnoteRowView: SearchRowView {
    /// The sentence.
    private let text = searchLabel(FabricFont.font(size: 11.5, weight: .regular, design: .standard))

    /// A footnote.
    init(footnote: SearchServerFootnote) {
        super.init(frame: .zero)
        text.stringValue = SearchWords.footnote(footnote)
        text.textColor = FabricColor.color(.metaText)
        text.alignment = .center
        addSubview(text)
        reads(as: .staticText, text.stringValue)
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Centres the sentence.
    override func layout() {
        super.layout()
        text.frame = CGRect(x: 18, y: 7, width: max(bounds.width - 36, 0), height: 15)
    }
}

/// Where the local index cannot answer (3.6.6): "Search isn't available right now." in 13 pt `metaText` with an outline
/// `exclamationmark.triangle` and an outlined Try Again. Never red, never a toast.
final class SearchUnavailableRowView: SearchRowView {
    /// The triangle.
    private let triangle = DecorativeImageView()
    /// The sentence.
    private let sentence = searchLabel(FabricFont.font(size: 13, weight: .regular, design: .standard))
    /// Try Again.
    let retry: SearchOutlinedButton

    /// The state, its Try Again sending `action` to `target`.
    init(target: AnyObject?, action: Selector?) {
        retry = SearchOutlinedButton(title: L10n.searchTryAgain(), symbol: nil, radius: 9, target: target, action: action)
        super.init(frame: .zero)
        triangle.image = FabricSymbol.image(SymbolUse(.exclamationmarkTriangle, 13))
        triangle.contentTintColor = FabricColor.color(.metaText)
        sentence.stringValue = L10n.searchUnavailable()
        sentence.textColor = FabricColor.color(.metaText)
        for view in [triangle, sentence, retry] as [NSView] {
            addSubview(view)
        }
        reads(as: .staticText, sentence.stringValue)
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// The arrows' selection shows on Try Again.
    override func keyboardChosenChanged() {
        retry.keyboardChosen = keyboardChosen
    }

    /// Centres the sentence and Try Again.
    override func layout() {
        super.layout()
        sentence.sizeToFit()
        retry.sizeToFit()
        let width = 20 + sentence.frame.width
        let x = max((bounds.width - width) / 2, 18)
        triangle.frame = CGRect(x: x, y: 24, width: 16, height: 15)
        sentence.frame = CGRect(x: x + 20, y: 23, width: sentence.frame.width, height: 17)
        let retryWidth = retry.frame.width + 24
        retry.frame = CGRect(x: (bounds.width - retryWidth) / 2, y: 52, width: retryWidth, height: 26)
    }
}
