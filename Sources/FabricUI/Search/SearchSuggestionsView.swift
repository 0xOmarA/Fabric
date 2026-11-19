package import AppKit
package import FabricPresentation
package import FabricCore
package import FabricRuntime
internal import FabricSearch
internal import FabricStrings

/// The suggestions panel ([C63], DESIGN.md 3.6.2): dropped from the toolbar's search field as Slack's is, its leading
/// edge on the field's, 6 pt below it, as wide as the field but at least 560 pt, kept 8 pt inside the window, as tall as
/// its rows up to 480 pt, corner radius 12. It is opaque in every appearance (`floatingPillOpaque` with a 1 pt
/// `hairline` edge, the menu-style panel of 2.9.1 layer 4); rows are plain content, never vibrant. The selected row is a
/// full-bleed `prefsNavSelected` bar with `prefsNavSelectedText` words, Slack's #1163A2 with white (`search/007`), never
/// the system accent. Rows are 32 pt with 12 pt insets; section headers 12 pt Semibold `metaText`, 24 pt.
///
/// The panel is a view over the window's content, above the cards, so it never becomes key: the field keeps focus and
/// ↑, ↓, Return and Escape reach the panel through the field's `doCommand(by:)`.
///
/// The pointer: the row under it becomes the selected row, as Slack's panel selects the row the pointer is over
/// (`search/007`), through the shared tracker (`HoverTracker`), so Return then acts on what the pointer chose; a row the
/// panel rebuilds under a resting pointer (typing) keeps the keyboard's selection, and a scroll under it selects the
/// row now under it. Rows and photos show the pointing hand. Choosing a row this way opens nothing and sends nothing.
/// Show More is the shared link (underlined under the pointer, the hand, the first click) and a stop of the arrows
/// between the last conversation and the photos, where Return grows the section.
package final class SearchSuggestionsView: NSView {
    /// Where people's photos come from: the account's, the sidebar's source; set by the window.
    package weak var avatars: (any RoomAvatarImages)?
    /// A row's height.
    package static let rowHeight: CGFloat = 32
    /// A section header's height.
    package static let headerHeight: CGFloat = 24
    /// The tallest the panel grows.
    package static let maximumHeight: CGFloat = 480
    /// The narrowest the panel is.
    package static let minimumWidth: CGFloat = 560
    /// The space between the field and the panel.
    package static let gap: CGFloat = 6
    /// The panel's corner radius.
    package static let radius: CGFloat = 12
    /// A recent photo's side.
    package static let photo: CGFloat = 72

    /// What the panel shows.
    package private(set) var content = SearchSuggestionsContent.hidden
    /// The selected row among the selectable ones.
    package private(set) var selection = 0
    /// The rows' views, top to bottom.
    private var rows: [NSView] = []
    /// The rounded, opaque surface the rows sit on; the view itself casts the menu's shadow around it.
    private let surface = FlippedClearView()
    /// Scrolls the rows past 480 pt.
    private let scroller = NSScrollView()
    /// The rows' container.
    private let rowsView = FlippedClearView()
    /// The selectable rows' views, in order.
    private var selectable: [SearchSuggestionRowView] = []
    /// The selectable rows' views, in order (tests read that a row that stays keeps its view).
    package var rowViews: [SearchSuggestionRowView] {
        selectable
    }
    /// The row views shown, by what each row is, kept across contents so a row that stays is neither made again nor
    /// drawn again while the person types (the owner's report of 2026-11-18: the panel flickered with every letter).
    private var keptRows: [SearchSuggestionRowView.Key: SearchSuggestionRowView] = [:]
    /// The section headers shown, by title, kept as the rows are.
    private var keptHeaders: [String: SuggestionHeaderView] = [:]
    /// The Recent Photos row, while one shows.
    package private(set) var photosRow: SuggestionPhotosView?
    /// The Recent Photos header's Show More, while it shows.
    package private(set) var showMoreLink: NSButton?
    /// The decoded thumbnails, by event, which new photo rows draw.
    package var pictures: [EventId: CGImage] = [:]
    /// How many recent photos there are, which decides whether the one-row section offers Show More.
    package var photosAvailable = 0
    /// Called when a selectable row is clicked, with its index.
    package var clicked: (Int) -> Void = { _ in }
    /// Called when Show More is clicked.
    package var showMore: () -> Void = {}
    /// Called when a photo is clicked.
    package var photoClicked: (SearchPhoto) -> Void = { _ in }
    /// The Recent Photo the keyboard is on, by its place among the shown photos; nil while the keyboard is on the rows.
    package private(set) var photoFocus: Int?
    /// Whether the keyboard is on Show More.
    package private(set) var showMoreFocused = false
    /// The panel's hover: the row or photo under the pointer.
    package let hover: HoverTracker<SuggestionHoverTarget>
    /// The pointer's shape over the panel: the pointing hand over a row or a photo.
    package let pointerCursor = PointerCursor()
    /// Whether the panel is deciding the hover again for rows it just rebuilt, which keep the keyboard's selection.
    private var rebuilding = false
    /// Follows the rows' scrolling, which moves rows under a resting pointer.
    private var scrollObservation: NotificationObservation?

    /// An empty panel whose hover's trace counts its lines on `clock`.
    package init(clock: any InstantClock = TimeSourceInstantClock(.system)) {
        hover = HoverTracker(container: .searchSuggestions, clock: clock)
        super.init(frame: CGRect(x: 0, y: 0, width: Self.minimumWidth, height: 100))
        identifier = SearchIdentifier.suggestions
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.shadowOpacity = 0.5
        layer?.shadowRadius = 12
        layer?.shadowOffset = CGSize(width: 0, height: -4)
        surface.wantsLayer = true
        surface.layer?.cornerRadius = Self.radius
        surface.layer?.cornerCurve = .continuous
        surface.layer?.borderWidth = 1
        surface.layer?.masksToBounds = true
        addSubview(surface)
        scroller.drawsBackground = false
        scroller.contentView.drawsBackground = false
        scroller.hasVerticalScroller = true
        scroller.autohidesScrollers = true
        scroller.documentView = rowsView
        surface.addSubview(scroller)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(L10n.searchSuggestionsLabel())
        refreshColours()
        hover.element = { [weak self] point in self?.hoverTarget(at: point) }
        hover.elementKind = { target in
            switch target {
            case .none: .none
            case .row: .row
            case .photo: .fileItem
            }
        }
        hover.changed = { [weak self] _, target in self?.hoverChanged(to: target) }
        scroller.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroller.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.hover.recompute(.scroll)
        }
    }

    /// The row or photo a click at `point` (window coordinates) would reach: the selectable row there, or a Recent
    /// Photo's tile, when the window's hit test lands in the panel's rows.
    private func hoverTarget(at point: CGPoint) -> SuggestionHoverTarget? {
        switch rowsView.windowHit(at: point) {
        case .view(let hit):
            guard hit.isDescendant(of: rowsView) else {
                return nil
            }
        case .nothing:
            return nil
        case .outsideWindow:
            break
        }
        if let row = selectable.first(where: { $0.bounds.contains($0.convert(point, from: nil)) }) {
            return .row(ObjectIdentifier(row))
        }
        if let photosRow, let index = photosRow.tileIndex(at: photosRow.convert(point, from: nil)) {
            return .photo(photosRow.photos[index].event)
        }
        return nil
    }

    /// The hover moved to `target`: a row the pointer came over becomes the selected row (unless the rows were just
    /// rebuilt under a resting pointer), and the hand shows over a row or a photo.
    private func hoverChanged(to target: SuggestionHoverTarget?) {
        if target == nil {
            pointerCursor.leave()
        } else {
            pointerCursor.follow(.pointingHand)
        }
        guard !rebuilding, case .row(let id) = target, let index = selectable.firstIndex(where: { ObjectIdentifier($0) == id }) else {
            return
        }
        focusShowMore(false)
        focusPhoto(nil)
        select(index)
    }

    /// Panels are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// The rows' height with the panel's 6 pt insets.
    private var rowsHeight: CGFloat {
        rows.reduce(0) { $0 + $1.frame.height } + 12
    }

    /// The panel's height for its content: its rows up to 480 pt, past which they scroll.
    package var contentHeight: CGFloat {
        min(rowsHeight, Self.maximumHeight)
    }

    /// Draws `picture` on the tile of `event`'s photo.
    package func show(_ picture: CGImage, for event: EventId) {
        pictures[event] = picture
        photosRow?.show(picture, for: event)
    }

    /// Shows `content` with the row at `selection` selected.
    package func show(_ content: SearchSuggestionsContent, selection: Int) {
        let keptFocus = content == self.content ? photoFocus : nil
        let keptShowMore = content == self.content && showMoreFocused
        self.content = content
        self.selection = selection
        photoFocus = nil
        showMoreFocused = false
        let previousRows = rows
        let previousPhotos = photosRow
        rows = []
        selectable = []
        photosRow = nil
        showMoreLink = nil
        var usedRows: [SearchSuggestionRowView.Key: SearchSuggestionRowView] = [:]
        var usedHeaders: [String: SuggestionHeaderView] = [:]
        func header(_ title: String) -> SuggestionHeaderView {
            let view = keptHeaders[title] ?? SuggestionHeaderView(title: title, trailing: nil)
            usedHeaders[title] = view
            return view
        }
        func row(_ model: SearchSuggestionRowView.Model) -> SearchSuggestionRowView {
            let key = model.key
            let view = keptRows[key] ?? SearchSuggestionRowView(model, avatars: avatars)
            view.show(model)
            usedRows[key] = view
            return view
        }
        switch content {
        case .hidden:
            keptRows = [:]
            keptHeaders = [:]
            previousRows.forEach { $0.removeFromSuperview() }
            isHidden = true
            rebuilt()
            return
        case .recents(let recents, let photos, _):
            if !recents.isEmpty {
                add(header(L10n.searchRecentConversations()))
                for conversation in recents {
                    addSelectable(row(.recent(conversation)))
                }
            }
            if !photos.isEmpty {
                let expanded: Bool = if case .recents(_, _, let grown) = content { grown } else { false }
                let header = SuggestionHeaderView(title: L10n.searchRecentPhotos(), trailing: expanded || photosAvailable <= photos.count ? nil : L10n.searchShowMore())
                header.linkPressed = { [weak self] in
                    self?.showMore()
                }
                showMoreLink = header.trailingLink
                if keptShowMore, let link = header.trailingLink as? ContentLinkButton {
                    showMoreFocused = true
                    SuggestionHeaderView.showFocus(true, on: link)
                }
                add(header)
                let kept = previousPhotos.flatMap { $0.photos == photos ? $0 : nil }
                let row = kept ?? SuggestionPhotosView(photos: photos, pictures: pictures, avatars: avatars)
                row.pressed = { [weak self] photo in
                    self?.photoClicked(photo)
                }
                photosRow = row
                add(row)
                if let keptFocus, photos.indices.contains(keptFocus) {
                    photoFocus = keptFocus
                    row.focused = keptFocus
                }
            }
        case .typing(let suggestions):
            var conversationsHeaded = false
            var peopleHeaded = false
            let query = suggestions.compactMap { if case .query(let text) = $0 { text } else { nil } }.first ?? ""
            for suggestion in suggestions {
                if case .conversation = suggestion, !conversationsHeaded {
                    add(header(L10n.searchConversationsHeader()))
                    conversationsHeaded = true
                }
                if case .person = suggestion, !peopleHeaded {
                    add(header(L10n.searchPeopleHeader()))
                    peopleHeaded = true
                }
                addSelectable(row(.suggestion(suggestion, query: query)))
            }
        }
        keptRows = usedRows
        keptHeaders = usedHeaders
        let shown = Set(rows.map(ObjectIdentifier.init))
        for view in previousRows where !shown.contains(ObjectIdentifier(view)) {
            view.removeFromSuperview()
        }
        isHidden = rows.isEmpty
        select(photoFocus == nil && !showMoreFocused ? selection : -1)
        needsLayout = true
        layoutSubtreeIfNeeded()
        rebuilt()
    }

    /// Decides the hover again for the rows just built under a pointer that may not have moved, keeping the keyboard's
    /// selection.
    private func rebuilt() {
        rebuilding = true
        hover.recompute(.layout)
        rebuilding = false
    }

    /// Puts the keyboard on Show More, the rows and the photos losing it, or takes it off; false where none shows.
    @discardableResult
    package func focusShowMore(_ on: Bool) -> Bool {
        guard let link = showMoreLink as? ContentLinkButton else {
            showMoreFocused = false
            return false
        }
        showMoreFocused = on
        SuggestionHeaderView.showFocus(on, on: link)
        if on {
            photoFocus = nil
            photosRow?.focused = nil
            select(-1)
        }
        return true
    }

    /// Puts the keyboard on the shown photo at `index`, the rows losing their selection; nil puts it back on the rows.
    package func focusPhoto(_ index: Int?) {
        guard let index else {
            photoFocus = nil
            photosRow?.focused = nil
            return
        }
        guard let photosRow, photosRow.photos.indices.contains(index) else {
            return
        }
        if showMoreFocused, let link = showMoreLink as? ContentLinkButton {
            showMoreFocused = false
            SuggestionHeaderView.showFocus(false, on: link)
        }
        photoFocus = index
        photosRow.focused = index
        select(-1)
    }

    /// Selects the selectable row at `index`.
    package func select(_ index: Int) {
        selection = index
        for (offset, row) in selectable.enumerated() {
            row.selected = offset == index
        }
    }

    /// Stacks the rows.
    override package func layout() {
        super.layout()
        surface.frame = bounds
        scroller.frame = surface.bounds
        layer?.shadowPath = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius).cgPath
        let width = scroller.contentSize.width
        rowsView.frame = CGRect(x: 0, y: 0, width: width, height: max(rowsHeight, scroller.contentSize.height))
        var y: CGFloat = 6
        for row in rows {
            row.frame = CGRect(x: 0, y: y, width: width, height: row.frame.height)
            y += row.frame.height
        }
        hover.install(on: scroller)
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// The panel's fill and edge.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            surface.layer?.backgroundColor = FabricColor.color(.floatingPillOpaque).cgColor
            surface.layer?.borderColor = FabricColor.color(.hairline).cgColor
            layer?.shadowColor = FabricColor.color(.mediaDim).cgColor
        }
    }

    /// Adds a row.
    private func add(_ row: NSView) {
        rows.append(row)
        if !rowsView.subviews.contains(where: { $0 === row }) {
            rowsView.addSubview(row)
        }
    }

    /// Adds a selectable row.
    private func addSelectable(_ row: SearchSuggestionRowView) {
        let index = selectable.count
        row.pressed = { [weak self] in
            self?.clicked(index)
        }
        selectable.append(row)
        add(row)
    }
}

/// What the suggestions panel's hover is on: a selectable row (its view, which the panel builds anew for new content)
/// or a Recent Photo.
nonisolated package enum SuggestionHoverTarget: Hashable, Sendable {
    /// A selectable row.
    case row(ObjectIdentifier)
    /// A Recent Photo, by its event.
    case photo(EventId)
}

/// A section header of the panel: 12 pt Semibold `metaText`, 24 pt tall, with a trailing link where one is offered.
final class SuggestionHeaderView: NSView {
    /// The title.
    private let title = searchLabel(FabricFont.font(size: 12, weight: .semibold, design: .standard))
    /// The trailing link (Show More): the shared link in 12 pt Semibold `link`, underlined under the pointer, with the
    /// pointing hand and the first click.
    private let link: ContentLinkButton
    /// Called when the link is clicked.
    var linkPressed: () -> Void = {}

    /// The trailing link, while the header offers one.
    var trailingLink: NSButton? {
        link.isHidden ? nil : link
    }

    /// A header titled `title` with `trailing` as its link.
    init(title text: String, trailing: String?) {
        link = ContentLinkButton(title: trailing ?? "", font: FabricFont.font(size: 12, weight: .semibold, design: .standard))
        super.init(frame: CGRect(x: 0, y: 0, width: 560, height: SearchSuggestionsView.headerHeight))
        title.stringValue = text
        title.textColor = FabricColor.color(.metaText)
        link.wantsLayer = true
        link.isHidden = trailing == nil
        link.target = self
        link.action = #selector(pressLink(_:))
        addSubview(title)
        addSubview(link)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(text)
    }

    /// Headers are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Places the title and the link.
    override func layout() {
        super.layout()
        title.frame = CGRect(x: 12, y: 5, width: max(bounds.width / 2, 0), height: 16)
        let size = link.fittingSize
        link.frame = CGRect(x: max(bounds.width - 12 - size.width, bounds.width / 2), y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// The link's action.
    @objc private func pressLink(_ sender: NSButton) {
        linkPressed()
    }

    /// Draws the keyboard's 2 pt `focusRing` edge round `link` while the arrows are on it, as a Recent Photo's tile
    /// shows it, since the field keeps the window's focus.
    static func showFocus(_ on: Bool, on link: ContentLinkButton) {
        link.layer?.cornerRadius = 3
        link.layer?.borderWidth = on ? 2 : 0
        link.effectiveAppearance.performAsCurrentDrawingAppearance {
            link.layer?.borderColor = FabricColor.color(.focusRing).cgColor
        }
    }
}

/// One selectable row of the panel: a 20 pt avatar or glyph tile, or a symbol, then its words; the selected row is
/// Slack's full-bleed blue bar (`prefsNavSelected`) with white words (`prefsNavSelectedText`).
package final class SearchSuggestionRowView: NSView {
    /// Where a person's photo comes from (the sidebar's source), so a conversation shows the photo the sidebar shows.
    private weak var avatars: (any RoomAvatarImages)?
    /// The tile behind a glyph.
    private let tile = NSView()
    /// The glyph or symbol.
    private let glyph = NSImageView()
    /// A person's or space's avatar.
    private let avatar = AvatarView(side: 20, surface: .card)
    /// The words.
    private let words = searchLabel(FabricFont.font(size: 13.5, weight: .regular, design: .standard))
    /// The hint after the query.
    private let hint = searchLabel(FabricFont.font(size: 13.5, weight: .regular, design: .standard))
    /// The words before marking, for redrawing in white.
    private var text = NSAttributedString()
    /// Whether the glyph sits on a tile.
    private var tiled = false
    /// Called when the row is clicked.
    var pressed: () -> Void = {}
    /// Whether the row is selected.
    var selected = false {
        didSet { refreshColours() }
    }

    /// What a row shows: a recent conversation, or a typed suggestion marked for the query.
    package enum Model: Hashable {
        /// A conversation of the recents.
        case recent(SearchConversation)
        /// A typed suggestion, its words marked where they match `query`.
        case suggestion(SearchSuggestion, query: String)

        /// What the row is, whatever it shows of it now: the panel keeps one view per key while the person types.
        package var key: Key {
            switch self {
            case .recent(let conversation): .recent(conversation.room)
            case .suggestion(.query, _): .query
            case .suggestion(.conversation(let conversation), _): .conversation(conversation.room)
            case .suggestion(.person(let person), _): .person(person.user)
            case .suggestion(let other, _): .other(other)
            }
        }
    }

    /// What a row is: the query row, a conversation, or another suggestion.
    package enum Key: Hashable {
        /// The query row, whatever text it holds.
        case query
        /// A recent conversation.
        case recent(RoomId)
        /// A matching conversation, whatever letters are marked in its name.
        case conversation(RoomId)
        /// A person, whatever letters are marked in their name and whether their picture is known yet.
        case person(UserId)
        /// An address, a person or a link row.
        case other(SearchSuggestion)
    }

    /// What the row shows now.
    package private(set) var model: Model
    /// How many times the row was configured: once when made, once more each time what it shows changed (tests read
    /// that a row whose content did not change was not drawn again).
    package private(set) var configurationCount = 0

    /// A row showing `model`.
    init(_ model: Model, avatars: (any RoomAvatarImages)? = nil) {
        self.avatars = avatars
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 560, height: SearchSuggestionsView.rowHeight))
        wantsLayer = true
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 5
        for view in [tile, avatar, glyph, words, hint] as [NSView] {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.row)
        configure(model)
    }

    /// Shows `model`; a row already showing it is left exactly as it is, neither configured nor drawn again.
    func show(_ model: Model) {
        guard model != self.model else {
            return
        }
        self.model = model
        configure(model)
    }

    /// Sets the row's parts for `model`.
    private func configure(_ model: Model) {
        configurationCount += 1
        tiled = false
        glyph.image = nil
        hint.stringValue = ""
        switch model {
        case .recent(let conversation):
            configure(conversation: conversation, query: "")
        case .suggestion(.conversation(let conversation), let query):
            configure(conversation: conversation, query: query)
        case .suggestion(.person(let person), let query):
            avatar.show(.defaultAvatar(userID: person.user), photo: person.photo, from: avatars)
            text = SearchMarking.marked(person.name, marks: [query], rule: .name, attributes: [.font: Self.font], bold: Self.font)
            hint.stringValue = person.user.rawValue
        case .suggestion(.openLink(let link), _):
            glyph.image = FabricSymbol.image(SymbolUse(.link, 14, .semibold))
            text = NSAttributedString(string: SearchWords.goTo(link), attributes: [.font: Self.font])
        case .suggestion(.openAddress(let alias), _):
            glyph.image = FabricSymbol.image(SymbolUse(.number, 14, .semibold))
            text = NSAttributedString(string: L10n.searchOpenAddress(address: alias.rawValue), attributes: [.font: Self.font])
        case .suggestion(.messagePerson(let user), _):
            glyph.image = FabricSymbol.image(SymbolUse(.bubbleLeft, 14))
            text = NSAttributedString(string: L10n.searchMessagePerson(user: user.rawValue), attributes: [.font: Self.font])
        case .suggestion(.query(let typed), _):
            glyph.image = FabricSymbol.image(SymbolUse(.magnifyingglass, 14, .semibold))
            text = NSAttributedString(string: typed, attributes: [.font: FabricFont.font(size: 13.5, weight: .semibold, design: .standard)])
            hint.stringValue = L10n.searchQueryRowHint()
        }
        finish()
    }

    /// Rows are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The words' font.
    private static let font = FabricFont.font(size: 13.5, weight: .regular, design: .standard)

    /// A conversation's tile and name.
    private func configure(conversation: SearchConversation, query: String) {
        switch conversation.mark {
        case .publicRoom, .privateRoom:
            tiled = true
            glyph.image = FabricSymbol.image(SymbolUse(conversation.mark == .privateRoom ? .lock : .number, 11, .semibold))
        case .person(let user), .group(let user):
            avatar.show(.defaultAvatar(userID: user), photo: conversation.photo, from: avatars)
        case .personNotKnown:
            avatar.show(.personNotKnown)
        case .space:
            avatar.show(.roomMonogram(roomID: conversation.room.rawValue, name: conversation.name))
        }
        text = SearchMarking.conversationName(
            conversation, query: query, attributes: [.font: Self.font], bold: Self.font, addressColour: FabricColor.color(.metaText))
    }

    /// Shows the parts the configuration set, names the row for VoiceOver and lays it out again.
    private func finish() {
        tile.isHidden = !tiled
        avatar.isHidden = !(glyph.image == nil)
        glyph.isHidden = glyph.image == nil
        hint.isHidden = hint.stringValue.isEmpty
        setAccessibilityLabel([text.string, hint.stringValue].filter { !$0.isEmpty }.joined(separator: ", "))
        refreshColours()
        needsLayout = true
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Places the tile, the words and the hint.
    override package func layout() {
        super.layout()
        let centre = bounds.height / 2
        let lead = CGRect(x: 12, y: centre - 10, width: 20, height: 20)
        tile.frame = lead
        avatar.frame = lead
        glyph.frame = tiled ? lead.insetBy(dx: 3, dy: 3) : lead
        let x = lead.maxX + 10
        words.sizeToFit()
        let wordsWidth = min(words.frame.width, max(bounds.width - x - 12, 0))
        words.frame = CGRect(x: x, y: centre - 9, width: wordsWidth, height: 18)
        hint.frame = CGRect(x: words.frame.maxX + 8, y: centre - 9, width: max(bounds.width - words.frame.maxX - 20, 0), height: 18)
    }

    /// The selected fill and the words' colours.
    private func refreshColours() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = selected ? FabricColor.color(.prefsNavSelected).cgColor : CGColor.clear
            tile.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
            let ink = selected ? FabricColor.color(.prefsNavSelectedText) : FabricColor.color(.bodyText)
            glyph.contentTintColor = ink
            let shown = NSMutableAttributedString(attributedString: text)
            shown.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: shown.length))
            if selected {
                shown.removeAttribute(.backgroundColor, range: NSRange(location: 0, length: shown.length))
            }
            words.attributedStringValue = shown
            hint.textColor = selected ? FabricColor.color(.prefsNavSelectedText) : FabricColor.color(.metaText)
        }
    }

    /// Colours follow the appearance.
    override package func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshColours()
    }

    /// A click acts on the row.
    override package func mouseDown(with event: NSEvent) {
        pressed()
    }

    /// An Accessibility press acts on the row as a click does (VoiceOver, Voice Control, Switch Control).
    override package func accessibilityPerformPress() -> Bool {
        pressed()
        return true
    }
}

/// The Recent Photos row: up to six 72 pt square thumbnails (radius 8, 6 pt apart) a row, each with the sender's 20 pt
/// avatar at its top trailing corner; one row, or four once Show More grew the section. A click opens the photo in
/// Quick Look.
package final class SuggestionPhotosView: NSView {
    /// The photos shown.
    package let photos: [SearchPhoto]
    /// The thumbnails and their avatars, in the photos' order.
    private var tiles: [(PressableView, AvatarView)] = []
    /// Called when a photo is clicked.
    var pressed: (SearchPhoto) -> Void = { _ in }
    /// The photo the keyboard is on, which draws the focus ring; nil for none.
    package internal(set) var focused: Int? {
        didSet { needsLayout = true }
    }

    /// A row of `photos`, drawing the decoded `pictures` it has.
    init(photos: [SearchPhoto], pictures: [EventId: CGImage], avatars: (any RoomAvatarImages)? = nil) {
        self.photos = photos
        let rows = (photos.count + SearchSuggestionRules.photoRow - 1) / SearchSuggestionRules.photoRow
        super.init(frame: CGRect(x: 0, y: 0, width: 560, height: CGFloat(rows) * (SearchSuggestionsView.photo + 6) + 4))
        for photo in photos {
            let tile = PressableView()
            tile.wantsLayer = true
            tile.layer?.cornerRadius = 8
            tile.layer?.cornerCurve = .continuous
            tile.layer?.masksToBounds = true
            tile.layer?.contentsGravity = .resizeAspectFill
            tile.layer?.contents = pictures[photo.event]
            tile.setAccessibilityElement(true)
            tile.setAccessibilityRole(.image)
            tile.setAccessibilityLabel(L10n.searchPhotoFrom(sender: UserText(photo.sender.name)))
            tile.toolTip = L10n.searchPhotoFrom(sender: UserText(photo.sender.name))
            tile.onPress = { [weak self] in
                self?.pressed(photo)
            }
            let avatar = AvatarView(side: 20, surface: .card)
            if let user = photo.sender.user {
                avatar.show(.defaultAvatar(userID: user), photo: photo.sender.photo, from: avatars)
            }
            addSubview(tile)
            addSubview(avatar)
            tiles.append((tile, avatar))
        }
    }

    /// Rows are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override package var isFlipped: Bool {
        true
    }

    /// Whether the tile of `event` draws a decoded thumbnail (tests).
    package func drawsPicture(for event: EventId) -> Bool {
        guard let index = photos.firstIndex(where: { $0.event == event }) else {
            return false
        }
        return tiles[index].0.layer?.contents != nil
    }

    /// Draws `picture` on the tile of `event`.
    func show(_ picture: CGImage, for event: EventId) {
        guard let index = photos.firstIndex(where: { $0.event == event }) else {
            return
        }
        tiles[index].0.layer?.contents = picture
    }

    /// The index of the tile at `point` (the row's coordinates), if one is there.
    package func tileIndex(at point: CGPoint) -> Int? {
        tiles.firstIndex { $0.0.frame.contains(point) }
    }

    /// Clicks `photo`, as a click on its tile does (tests).
    package func press(_ photo: SearchPhoto) {
        pressed(photo)
    }

    /// Places the thumbnails six to a row.
    override package func layout() {
        super.layout()
        let side = SearchSuggestionsView.photo
        for (index, (tile, avatar)) in tiles.enumerated() {
            let x = 12 + CGFloat(index % SearchSuggestionRules.photoRow) * (side + 6)
            let y = 2 + CGFloat(index / SearchSuggestionRules.photoRow) * (side + 6)
            tile.frame = CGRect(x: x, y: y, width: side, height: side)
            avatar.frame = CGRect(x: tile.frame.maxX - 24, y: y + 4, width: 20, height: 20)
            effectiveAppearance.performAsCurrentDrawingAppearance {
                tile.layer?.backgroundColor = FabricColor.color(.tileFill).cgColor
                tile.layer?.borderColor = FabricColor.color(.focusRing).cgColor
            }
            tile.layer?.borderWidth = index == focused ? 3 : 0
        }
    }

    /// A click between the tiles does nothing; a click on a tile is the tile's, which opens its photo.
    override package func mouseDown(with event: NSEvent) {}
}
