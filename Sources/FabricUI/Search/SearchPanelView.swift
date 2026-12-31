package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRuntime
package import FabricSearch
internal import FabricStrings
internal import FabricTextLayout

extension SearchPanelPage {
    static func matching(_ query: String) -> Self? {
        guard query.count >= 3 else { return nil }
        if query.localizedCaseInsensitiveCompare(L10n.searchDirectorySingular()) == .orderedSame { return .directories }
        return allCases.first { $0.title.range(of: query, options: [.anchored, .caseInsensitive, .diacriticInsensitive]) != nil }
    }

    private var link: SidebarLink {
        switch self {
        case .threads: .threads
        case .drafts, .sent: .draftsAndSent
        case .directories: .directories
        }
    }

    var title: String {
        self == .sent ? L10n.draftsPageTabSent() : link.title
    }

    var glyph: SlackGlyph { link.glyph }
}

private extension SearchPanelRow {
    var destinationRoom: SearchConversation? {
        switch self {
        case .conversation(let room, _), .recentConversation(let room): room
        case .value(_, .conversation(let offer)): offer.conversation
        default: nil
        }
    }
}

/// Where the keyboard is in the new suggestions panel: nowhere, on a quick-filter chip, or on a selectable row.
nonisolated package enum SearchPanelSelection: Sendable, Hashable {
    /// Nothing selected (the focused, empty panel before an arrow).
    case none
    /// The chip at this place of the quick-filter row.
    case chip(Int)
    /// The selectable row at this place.
    case row(Int)
}

/// The toolbar's suggestions panel (DESIGN.md [C63], §3.6.8.2). It shows quick filters, section headers,
/// suggestions, notices and keyboard hints around the native query field.
///
/// The panel never becomes key: the field keeps focus and its `doCommand(by:)` moves the selection. The pointer selects
/// the row under it (`HoverTracker`), which opens and sends nothing; only a click acts. No part of the panel takes the
/// first click that only brings Fabric forward: every part is a plain view, which AppKit gives that click to the window
/// alone.
package final class SearchPanelView: FlippedProgrammaticView {
    /// Where people's photos come from: the account's, the sidebar's source; set by the window.
    package weak var avatars: (any RoomAvatarImages)?
    /// What the panel shows.
    package private(set) var content = SearchPanelContent.hidden
    /// Where the keyboard is.
    package private(set) var selection = SearchPanelSelection.none
    /// Whether the selected row shows Slack's quiet grey and Enter keycap, as Slack's flyout draws it.
    package var softSelection = false
    /// Called after the keyboard's row moved or the rows changed under it.
    package var selectionChanged: () -> Void = {}
    var resumeDraft: (SearchConversation) -> Void = { _ in }
    /// Whether the pointer made the current selection.
    private(set) var selectedByPointer = false
    /// Called when a selectable row is clicked, with its index.
    package var rowClicked: (Int) -> Void = { _ in }
    /// Called when a chip is clicked.
    package var chipClicked: (SearchQuickFilter) -> Void = { _ in }
    /// Called when a recent search's cross is clicked.
    package var removeRecent: (String) -> Void = { _ in }
    /// Called when Recent Searches' Clear is clicked.
    package var clearRecents: () -> Void = {}
    /// Names a value as the panel draws it.
    package var label: (SearchValueOffer) -> String = { SearchPanelWords.value($0) }
    /// The query as its conversation names are shown, including queries saved earlier.
    var displayQuery: (String) -> String = { SearchConversationQuery($0, conversation: { _ in nil }).shown }
    /// The room to draw beside the query, when one conversation is named.
    var queryConversation: (String) -> SearchConversation? = { _ in nil }

    /// Updates query rows when a selected room's name arrives.
    func refreshQueryNames() {
        for view in rowViews {
            view.refreshQueryName()
        }
    }
    /// The panel's hover: the row under the pointer.
    package let hover = HoverTracker<ObjectIdentifier>()
    /// The pointer's shape over the panel: the pointing hand over a row or a chip.
    package let pointerCursor = PointerCursor()

    /// The opaque surface around the live editor, scroll and hints.
    private lazy var surface = SearchSuggestionsSurface(document: rowsView, footer: footer) {
        SearchSuggestionsMaterial(
            fill: FabricColor.color(.cardBackground), edge: FabricColor.color(.actionsBarRing), shadow: NSColor.black.withAlphaComponent(0.12),
            rule: FabricColor.color(.searchCardEdge))
    }
    /// The scroller with the suggestion rows.
    private var scroller: NSScrollView { surface.scroller }
    /// The rows' container.
    private let rowsView = FlippedClearView()
    /// The chips' row, while it shows.
    package private(set) var chipRow: SearchPanelChipRow?
    /// The selectable rows' views, in order.
    package private(set) var rowViews: [SearchPanelRowView] = []
    /// The section headers, in order.
    package private(set) var headerViews: [SearchPanelHeaderView] = []
    /// The notices, in order.
    package private(set) var noticeViews: [SearchPanelNoticeView] = []
    /// The footer.
    package let footer = SearchSuggestionFooter(
        hints: [
            ([.glyph(IconOutline.caretUpFilled.image(side: 13), "↑"), .glyph(IconOutline.caretDownFilled.image(side: 13), "↓")],
                L10n.searchHintSelect())
        ],
        keyFont: FabricFont.SearchPopover.key, labelFont: FabricFont.SearchPopover.time, palette: SearchSuggestionStyle.palette)
    /// The native editor uses the first row while the panel is attached beneath it.
    package var hasQueryRow: Bool {
        get { surface.hasQuery }
        set {
            guard newValue != surface.hasQuery else { return }
            surface.hasQuery = newValue
            needsLayout = true
        }
    }
    /// Whether the current scroll was caused by keyboard selection.
    private var revealingSelection = false
    /// Whether rows were just rebuilt under a resting pointer, which keep the keyboard's selection.
    private var rebuilding = false
    /// Follows the rows' scrolling.
    private var scrollObservation: NotificationObservation?

    package init() {
        super.init(frame: CGRect(x: 0, y: 0, width: SearchPanelMetrics.minimumWidth, height: 100))
        identifier = SearchIdentifier.suggestions
        clipsToBounds = false
        addSubview(surface)
        isHidden = true
        setAccessibilityElement(true)
        setAccessibilityRole(.list)
        setAccessibilityLabel(L10n.searchSuggestionsLabel())
        hover.element = { [weak self] point in self?.hoverTarget(at: point) }
        hover.changed = { [weak self] _, target in self?.hoverChanged(to: target) }
        scroller.contentView.postsBoundsChangedNotifications = true
        scrollObservation = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroller.contentView, delivery: .duringPost
        ) { [weak self] in
            self?.hover.recompute()
        }
    }

    /// Quick filters carry their own top inset.
    private var partsInset: CGFloat {
        chipRow == nil ? 8 : 0
    }

    /// The scrolled parts' height with their insets at the panel's `width`: the quick filters wrap onto more lines in a
    /// narrow panel.
    private func partsHeight(width: CGFloat, limit: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        var height = partsInset
        var complete: CGFloat = 0
        for part in rowsView.subviews {
            height += (part as? SearchPanelChipRow)?.height(forWidth: width) ?? part.frame.height
            if height > limit { return complete > 0 ? complete : limit }
            // Stop at a complete choice. A heading alone would leave
            // the meaning of the group hidden behind the hints.
            if !(part is SearchPanelHeaderView) { complete = height }
        }
        return min(height + 10, limit)
    }

    /// A typed search opens a compact viewport while the query actions and grouped matches remain scrollable.
    package func contentHeight(width: CGFloat, available: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let typing = rowViews.contains { view in
            if case .query = view.row { true } else { false }
        }
        let cap = typing ? SearchSuggestionsSurface.typingHeight : SearchSuggestionsSurface.browsingHeight
        let limit = min(cap, max(available - surface.fixedHeight, 0))
        let rows = partsHeight(width: max(0, width - scrollbarWidth), limit: limit)
        return min(surface.fixedHeight + rows, available)
    }

    // Measure against the same viewport the chips will receive. A legacy scroller can
    // appear while results change and otherwise push the last chip onto a clipped line.
    private var scrollbarWidth: CGFloat {
        scroller.scrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: scroller.verticalScroller?.controlSize ?? .regular, scrollerStyle: .legacy) : 0
    }

    /// The panel's height at its own width.
    package var contentHeight: CGFloat {
        contentHeight(width: bounds.width)
    }

    /// The narrowest the panel may be for what it shows: the quick-filter row in one line (Slack's panel is about 720 pt
    /// wide, `search/008`; 3.6.8.2's 560 pt minimum leaves its six chips clipped).
    package var neededWidth: CGFloat {
        max(SearchPanelMetrics.preferredWidth, (chipRow?.neededWidth ?? 0) + scrollbarWidth + 1)
    }

    /// Shows `content` with `selection`. A row, header, notice or chip row that stays (by its key: the conversation, the
    /// person, the message, the header) keeps its view and its place, and is drawn again only when what it shows changed,
    /// so typing a letter never blanks or redraws what stays (the owner's report of 2026-11-18: the panel flickered with
    /// every letter).
    package func show(_ content: SearchPanelContent, selection: SearchPanelSelection) {
        // Local matches and the directory can return the same rows. Keep their layout and
        // let the field update its completion even when the selection hasn't moved.
        if !isHidden, !content.isHidden, content == self.content {
            select(selection, byPointer: selection == self.selection && selectedByPointer)
            return
        }
        self.content = content
        var keptRows = Dictionary(rowViews.map { (SearchPanelRowView.key(of: $0.row), $0) }, uniquingKeysWith: { first, _ in first })
        var keptHeaders = Dictionary(headerViews.map { ($0.header, $0) }, uniquingKeysWith: { first, _ in first })
        var keptNotices = Dictionary(noticeViews.map { ($0.notice, $0) }, uniquingKeysWith: { first, _ in first })
        let keptChips = chipRow
        var next: [NSView] = []
        rowViews = []
        headerViews = []
        noticeViews = []
        chipRow = nil
        surface.hasFooter = content.footer
        guard !content.isHidden else {
            place(next)
            isHidden = true
            self.selection = .none
            rebuilt()
            selectionChanged()
            return
        }
        if !content.chips.isEmpty {
            let row = keptChips.flatMap { $0.chips == content.chips ? $0 : nil } ?? SearchSuggestionStyle.chips(content.chips)
            row.clicked = { [weak self] chip in self?.chipClicked(chip) }
            chipRow = row
            next.append(row)
        }
        let ambiguous = DisplayNames.ambiguousIDs(content.rows.compactMap { row -> (UserId, String)? in
            switch row {
            case .person(let person, _): return (person.user, person.name)
            default:
                guard let item = row.destinationRoom, case .person(let user) = item.mark else { return nil }
                return (user, item.name)
            }
        })
        let rooms = content.rows.compactMap(\.destinationRoom).filter { room in
            if case .person = room.mark { return false }
            return room.hasKnownName
        }
        let duplicateRooms = DisplayNames.ambiguousIDs(rooms.map { ($0.room, $0.name) })
        let addresses = RoomListItem.addressLabels(RoomListItem.distinguishingAddresses(rooms.compactMap { room in
            duplicateRooms.contains(room.room) ? (room.room, room.addresses.first) : nil
        }))
        for section in content.sections {
            if let header = section.header {
                let view = keptHeaders.removeValue(forKey: header) ?? SearchPanelHeaderView(header)
                view.clear = { [weak self] in self?.clearRecents() }
                view.ruled = !next.isEmpty
                headerViews.append(view)
                next.append(view)
            }
            if let notice = section.notice {
                let view = keptNotices.removeValue(forKey: notice) ?? SearchPanelNoticeView(notice)
                noticeViews.append(view)
                next.append(view)
            }
            for row in section.rows {
                let index = rowViews.count
                let view = keptRows.removeValue(forKey: SearchPanelRowView.key(of: row))
                    ?? SearchPanelRowView(row, label: label, avatars: avatars, displayQuery: displayQuery, queryConversation: queryConversation)
                view.show(row, distinguishing: ambiguous, addresses: addresses)
                view.pressed = { [weak self] in self?.rowClicked(index) }
                view.resumeDraft = { [weak self, weak view] room in
                    guard let self, rowViews.indices.contains(index), rowViews[index] === view else { return }
                    resumeDraft(room)
                }
                view.removePressed = { [weak self] in
                    if case .recentSearch(let query) = row {
                        self?.removeRecent(query)
                    }
                }
                rowViews.append(view)
                next.append(view)
            }
        }
        place(next)
        isHidden = false
        needsLayout = true
        layoutSubtreeIfNeeded()
        select(selection, byPointer: selection == self.selection && selectedByPointer)
        rebuilt()
    }

    /// Moves the keyboard to `selection`, kept within what shows; a row the pointer selected offers its cross, not Enter.
    package func select(_ selection: SearchPanelSelection, byPointer: Bool = false) {
        let kept: SearchPanelSelection =
            switch selection {
            case .chip(let index) where content.chips.indices.contains(index): selection
            case .row(let index) where rowViews.indices.contains(index): selection
            case .none, .chip, .row: .none
            }
        self.selection = kept
        selectedByPointer = byPointer
        for (offset, view) in rowViews.enumerated() {
            view.soft = softSelection
            view.keyed = !byPointer
            view.selected = kept == .row(offset)
        }
        if case .chip(let index) = kept {
            chipRow?.selected = index
            if let chipRow { scrollToVisible(chipRow) }
        } else {
            chipRow?.selected = nil
        }
        if case .row(let index) = kept, !byPointer {
            scrollToVisible(rowViews[index])
        }
        selectionChanged()
    }

    /// Scrolls `view` into the visible rows.
    private func scrollToVisible(_ view: NSView) {
        guard scroller.documentVisibleRect.height > 0, !scroller.documentVisibleRect.contains(view.frame) else {
            return
        }
        revealingSelection = true
        defer { revealingSelection = false }
        view.scrollToVisible(view.bounds)
    }

    /// Decides the hover again for rows just built under a pointer that may not have moved, keeping the keyboard's
    /// selection.
    private func rebuilt() {
        rebuilding = true
        hover.recompute()
        rebuilding = false
    }

    /// The row or chip at `point` (window coordinates).
    private func hoverTarget(at point: CGPoint) -> ObjectIdentifier? {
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
        if let row = rowViews.first(where: { $0.bounds.contains($0.convert(point, from: nil)) }) {
            return ObjectIdentifier(row)
        }
        if let chipRow, let chip = chipRow.chipViews.first(where: { $0.bounds.contains($0.convert(point, from: nil)) }) {
            return ObjectIdentifier(chip)
        }
        return nil
    }

    /// The hover moved to `target`: the hand over a row or a chip, and a row the pointer came over becomes the selected
    /// row (unless rows were just rebuilt under a resting pointer). Nothing opens.
    private func hoverChanged(to target: ObjectIdentifier?) {
        for chip in chipRow?.chipViews ?? [] { chip.hovered = ObjectIdentifier(chip) == target }
        if target == nil {
            pointerCursor.leave()
        } else {
            pointerCursor.follow(.pointingHand)
        }
        guard !rebuilding, !revealingSelection, let id = target else {
            return
        }
        if let index = rowViews.firstIndex(where: { ObjectIdentifier($0) == id }) {
            select(.row(index), byPointer: true)
        }
    }

    /// Stacks the parts and pins the footer.
    override package func layout() {
        super.layout()
        surface.frame = bounds
        surface.layoutSubtreeIfNeeded()
        let width = scroller.contentSize.width
        rowsView.frame = CGRect(x: 0, y: 0, width: width, height: max(partsHeight(width: width), scroller.contentSize.height))
        var y = partsInset
        for part in rowsView.subviews {
            let height = (part as? SearchPanelChipRow)?.height(forWidth: width) ?? part.frame.height
            part.frame = CGRect(x: 0, y: y, width: width, height: height)
            y += height
        }
        hover.install(on: scroller)
    }

    /// Use the same order for layout and accessibility, including when a reused
    /// suggestion moves from the top of the list to a different section.
    private func place(_ next: [NSView]) {
        if !rowsView.subviews.elementsEqual(next, by: { $0 === $1 }) {
            rowsView.subviews = next
        }
    }
}

/// Resolves the app theme and the localized inputs for the suggestions catalogue.
private enum SearchSuggestionStyle {
    /// Text before a row's facts have been projected.
    static let empty = NSAttributedString()

    /// Creates a piece of attributed text in the app's font.
    static func text(_ string: String, font: NSFont) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: font])
    }

    /// Resolves the app roles in the current drawing appearance.
    static func palette() -> SearchSuggestionPalette { palette(forFilters: false) }

    private static func palette(forFilters: Bool) -> SearchSuggestionPalette {
        SearchSuggestionPalette(
            body: FabricColor.color(.bodyText), name: FabricColor.color(.searchControlText), meta: FabricColor.color(.metaText),
            link: FabricColor.color(.link), edge: FabricColor.color(.searchCardEdge), tile: FabricColor.color(forFilters ? .rowHover : .tileFill),
            selection: FabricColor.color(forFilters ? .filterChipChosen : .searchSuggestionSelected),
            selectedInk: FabricColor.color(forFilters ? .filterChipChosenText : .prefsNavSelectedText),
            hint: FabricColor.color(.searchQuietText), heading: FabricColor.color(.searchSecondaryText),
            keycap: FabricColor.color(.searchCardFill), soft: FabricColor.color(.searchCardFill), keycapEdge: FabricColor.color(.searchCardEdge))
    }

    /// Attaches the localized quick-filter names and symbols to the catalogue chip row.
    static func chips(_ filters: [SearchQuickFilter]) -> SearchSuggestionChipRow<SearchQuickFilter> {
        SearchSuggestionChipRow(
            chips: filters.map { filter in
                SearchSuggestionChip(
                    filter, title: SearchPanelWords.chip(filter), image: FabricSymbol.image(SymbolUse(SearchPanelWords.symbol(of: filter), 12)),
                    font: FabricFont.SearchPopover.chip, symbolOnly: filter == .more, palette: { palette(forFilters: true) })
            },
            accessibilityLabel: L10n.searchQuickFiltersLabel())
    }
}

/// The typed quick-filter row the search panel reuses across result updates.
package typealias SearchPanelChipRow = SearchSuggestionChipRow<SearchQuickFilter>

/// Supplies a localized section to the catalogue heading.
package final class SearchPanelHeaderView: SearchSuggestionHeader {
    /// The identity used to retain the heading while results change.
    package let header: SearchPanelHeader

    /// Resolves the visible title and the optional clear action.
    init(_ header: SearchPanelHeader) {
        self.header = header
        super.init(
            title: SearchPanelWords.header(header),
            actionTitle: header == .recentSearches ? L10n.searchClearRecentSearches() : nil,
            font: FabricFont.SearchPopover.header, palette: SearchSuggestionStyle.palette)
    }
}

/// Supplies a localized notice to the catalogue line.
package final class SearchPanelNoticeView: SearchSuggestionNotice {
    /// The identity used to retain the notice while results change.
    package let notice: SearchPanelNotice

    /// Resolves the copy and the notice symbol.
    init(_ notice: SearchPanelNotice) {
        self.notice = notice
        super.init(
            title: SearchPanelWords.notice(notice), image: FabricSymbol.image(SymbolUse(.exclamationmarkCircle, 13)),
            font: FabricFont.SearchPopover.title, palette: SearchSuggestionStyle.palette)
    }
}

/// Projects a search result into the library's selectable suggestion.
package final class SearchPanelRowView: SearchSuggestionRow {
    /// The sidebar photo source.
    private weak var avatars: (any RoomAvatarImages)?
    /// The result this row represents.
    package private(set) var row: SearchPanelRow
    /// Counts updates while a result is reused.
    package private(set) var configurationCount = 0
    /// Names a value offer.
    private let label: (SearchValueOffer) -> String
    /// Resolves saved queries into display names.
    private let displayQuery: (String) -> String
    /// Looks up the room named in a query.
    private let queryConversation: (String) -> SearchConversation?
    /// The glyph for a named room.
    package private(set) var conversationGlyph: SymbolName?
    /// The picture drawn for a direct conversation.
    package var conversationAvatar: AvatarContent? { showsAvatar ? avatar.content : nil }
    /// The app's room and person picture adapter.
    private let avatar: AvatarView
    /// The resolved leading glyph.
    private var image: NSImage?
    /// The title with match ranges applied.
    private var text = SearchSuggestionStyle.empty
    /// The context, filter clause or person address.
    private var subtitle = ""
    private var identity: RoomListItem.AddressLabel?
    enum Draft { case none, saved, choice }
    var draft = Draft.none {
        didSet {
            guard draft != oldValue else { return }
            if draft == .choice {
                let link = ContentLinkButton(title: L10n.newMessageResumeDraft(), takesFirstClick: false)
                link.target = self
                link.action = #selector(resume(_:))
                inlineAction = link
            } else {
                inlineAction = nil
            }
            apply()
        }
    }
    var resumeDraft: (SearchConversation) -> Void = { _ in }

    @objc private func resume(_ sender: NSButton) {
        guard sender === inlineAction, !sender.isHiddenOrHasHiddenAncestor, let room = row.destinationRoom else { return }
        resumeDraft(room)
    }
    /// Whether the leading glyph is on a tile.
    private var tiled = false
    /// Whether the leading part is the supplied portrait.
    private var showsAvatar = false

    /// Binds row identity and presentation inputs.
    init(
        _ row: SearchPanelRow, label: @escaping (SearchValueOffer) -> String, avatars: (any RoomAvatarImages)? = nil,
        displayQuery: @escaping (String) -> String = { SearchConversationQuery($0, conversation: { _ in nil }).shown },
        queryConversation: @escaping (String) -> SearchConversation? = { _ in nil }
    ) {
        self.avatars = avatars
        self.row = row
        self.label = label
        self.displayQuery = displayQuery
        self.queryConversation = queryConversation
        let portrait = AvatarView(side: SearchSuggestionRow.leadingSide, surface: .card)
        avatar = portrait
        super.init(
            portrait: portrait, removeImage: FabricSymbol.image(SymbolUse(.xmark, 12)), removeTitle: L10n.searchRemoveRecentSearch(),
            titleFont: FabricFont.SearchPopover.title, subtitleFont: FabricFont.SearchPopover.subtitle,
            keycap: EnterKeycapView(
                title: L10n.composerSuggestionKeycap(), font: FabricFont.font(size: EnterKeycapView.standardSize, weight: .regular, design: .standard)),
            palette: SearchSuggestionStyle.palette)
        apply()
    }

    /// What keeps a row's view while the text changes: the conversation, the person, the message, the recent search; the
    /// search-for row is one row whatever the text.
    package enum Key: Hashable {
        /// "Search for …", whatever the text.
        case query
        /// "Search in …", whatever the text.
        case queryIn
        /// A recent search.
        case recentSearch(String)
        /// A recent conversation.
        case recentConversation(RoomId)
        /// A conversation.
        case conversation(RoomId)
        /// A person.
        case person(UserId)
        /// Any other row, by itself.
        case other(SearchPanelRow)
    }

    /// The key of `row`.
    package static func key(of row: SearchPanelRow) -> Key {
        switch row {
        case .query: .query
        case .queryIn: .queryIn
        case .recentSearch(let query): .recentSearch(query)
        case .recentConversation(let conversation): .recentConversation(conversation.room)
        case .conversation(let conversation, _): .conversation(conversation.room)
        case .person(let person, _): .person(person.user)
        case .address, .filter, .modifier, .value, .page: .other(row)
        }
    }

    /// Shows `row` in this view: its parts are set again only when it differs from the row shown.
    func show(_ row: SearchPanelRow, distinguishing ambiguous: Set<UserId> = [], addresses: [RoomId: RoomListItem.AddressLabel] = [:]) {
        var handle: RoomListItem.AddressLabel?
        if let conversation = row.destinationRoom {
            if let address = addresses[conversation.room], address.full != conversation.name {
                handle = address
            } else if case .person(let user) = conversation.mark, conversation.name != user.rawValue {
                let address = RoomListItem.AddressLabel(full: user.rawValue)
                switch row {
                case .recentConversation: handle = address
                case .conversation(_, let query) where query.hasPrefix("@"): handle = address
                default: if ambiguous.contains(user) { handle = address }
                }
            }
        }
        guard row != self.row || identity != handle else { return }
        identity = handle
        self.row = row
        apply()
    }

    /// Only these rows use the lookup of a previously stored query.
    func refreshQueryName() {
        switch row {
        case .recentSearch, .query: apply()
        default: break
        }
    }

    /// Below this width the two actions would both read "Show resul…". The query is already in the field.
    private var compactActions: Bool { bounds.width < 320 }

    /// Update the wording only when crossing the width boundary. Moving the Enter keycap on hover
    /// should never change the action under the pointer.
    override package func setFrameSize(_ newSize: NSSize) {
        let wasCompact = compactActions
        super.setFrameSize(newSize)
        guard wasCompact != compactActions else { return }
        switch row {
        case .query, .queryIn: apply()
        default: break
        }
    }

    /// Sets every part from the row: what a row of another kind set is cleared first.
    private func apply() {
        configurationCount += 1
        tiled = false
        showsAvatar = false
        conversationGlyph = nil
        image = nil
        text = SearchSuggestionStyle.empty
        subtitle = ""
        configure(label: label)
        let inlineSubtitle: Bool
        var spokenIdentity = identity?.full
        toolTip = identity.flatMap { $0.text == $0.full ? nil : $0.full }
        switch row {
        case .person, .value(_, .person), .page: inlineSubtitle = true
        case .value(_, .conversation):
            if let identity { subtitle = identity.text }
            inlineSubtitle = identity != nil
        case .recentConversation(let conversation), .conversation(let conversation, _):
            if let space = SearchPanelWords.spaceLabel(conversation) {
                subtitle = subtitle.isEmpty ? space : space + " · " + subtitle
            }
            if let identity {
                subtitle = identity.text
                if identity.full.hasPrefix("!") {
                    let count = switch conversation.line {
                    case .members(let n), .notEncrypted(let n), .remote(let n, _): n
                    default: 0
                    }
                    if count > 0 {
                        let members = L10n.headerMemberCount(count: count)
                        subtitle = members + " · " + identity.text
                        spokenIdentity = members + ", " + identity.full
                    }
                }
            }
            if identity == nil, conversation.hasKnownName, case .conversation(_, let query) = row {
                spokenIdentity = conversation.matchedAddress(for: query)
            }
            if draft == .saved {
                subtitle = subtitle.isEmpty ? L10n.searchConversationDraft() : subtitle + " · " + L10n.searchConversationDraft()
            }
            inlineAction?.setVoiceOverLabel([L10n.newMessageResumeDraft(), conversation.name, spokenIdentity].compactMap { $0 }.joined(separator: ", "))
            inlineSubtitle = conversation.mark == .space || identity != nil || draft != .none
        default: inlineSubtitle = false
        }
        show(
            title: text, subtitle: subtitle, symbol: image, tiled: tiled,
            showsPortrait: showsAvatar, inlineSubtitle: inlineSubtitle, removable: isRecentSearch,
            accessibilityKind: SearchPanelWords.kind(of: row),
            accessibilityTitle: SearchPanelWords.spoken(row, label: label, displayQuery: displayQuery) + (spokenIdentity.map { ", " + $0 } ?? "")
                + (draft != .none ? ", " + L10n.searchConversationDraft() : ""))
    }

    /// Whether the row is a recent search.
    private var isRecentSearch: Bool {
        if case .recentSearch = row { true } else { false }
    }

    /// The row's parts.
    private func configure(label: (SearchValueOffer) -> String) {
        let regular = FabricFont.SearchPopover.title
        let semibold = FabricFont.SearchPopover.highlight
        func plain(_ string: String) -> NSAttributedString {
            SearchSuggestionStyle.text(string, font: regular)
        }
        switch row {
        case .recentSearch(let query):
            image = FabricSymbol.image(SymbolUse(.clock, 13))
            if let room = queryConversation(query) { conversationLead(room) }
            text = plain(displayQuery(query))
        case .page(let page):
            image = page.glyph.image(width: SearchSuggestionRow.glyphSide, label: "")
            text = plain(page.title)
            subtitle = L10n.railHome()
        case .recentConversation(let conversation):
            conversationLead(conversation)
            text = plain(conversation.hasKnownName ? conversation.name : L10n.roomTitleUnnamed())
            if !conversation.hasKnownName { subtitle = conversation.addresses.first ?? conversation.room.rawValue }
        case .conversation(let conversation, let query):
            conversationLead(conversation)
            if conversation.hasKnownName, identity != nil {
                text = SearchMarking.marked(conversation.name, marks: [query], rule: .name, attributes: [.font: regular], bold: semibold, fills: false)
            } else if conversation.hasKnownName {
                text = SearchMarking.conversationName(
                    conversation, query: query, attributes: [.font: regular], bold: semibold, addressColour: FabricColor.color(.metaText), fills: false)
            } else {
                text = plain(L10n.roomTitleUnnamed())
                subtitle = conversation.addresses.first ?? conversation.room.rawValue
            }
        case .address(.openLink(let link)):
            image = FabricSymbol.image(SymbolUse(.link, 14, .semibold))
            text = plain(SearchWords.goTo(link))
        case .address(.openRoom(let alias)):
            image = FabricSymbol.image(SymbolUse(.number, 14, .semibold))
            text = plain(L10n.searchOpenAddress(address: alias.rawValue))
        case .address(.message(let user)):
            image = FabricSymbol.image(SymbolUse(.bubbleLeft, 14))
            text = plain(L10n.searchMessagePerson(user: user.rawValue))
        case .query(let query):
            image = IconOutline.entityShowResults.image(side: SearchSuggestionRow.glyphSide)
            let room = queryConversation(query)
            if let room { conversationLead(room) }
            if compactActions {
                text = plain(room == nil ? L10n.searchScopeEverywhere() : L10n.toolbarSearch())
                return
            }
            let shown = displayQuery(query)
            text = Self.emphasised(L10n.searchForQuery(query: UserText(shown)), part: shown, regular: regular, bold: semibold)
        case .queryIn(let query, let open):
            image = IconOutline.entityInChannel.image(side: SearchSuggestionRow.glyphSide)
            if compactActions {
                text = plain(SearchWords.scope(open.conversation.conversation))
                return
            }
            let shown = displayQuery(query)
            text = Self.emphasised(Self.inThis(open.conversation.conversation, query: shown), part: shown, regular: regular, bold: semibold)
        case .filter(let offer):
            switch offer {
            case .from(let person):
                image = FabricSymbol.image(SymbolUse(.personFill, 13))
                text = plain(L10n.searchFilterFromPerson(person: UserText(person.name)))
                subtitle = offer.clause
            case .inConversation(let conversation):
                conversationLead(conversation.conversation)
                let name = SearchWords.conversationName(conversation.conversation)
                text = plain(L10n.searchFilterInConversation(conversation: UserText(name)))
                subtitle = "in:\(name)"
            }
        case .person(let person, let query):
            showsAvatar = true
            avatar.show(person: person.user, photo: person.photo, from: avatars)
            text = SearchMarking.marked(person.name, marks: [query], rule: .name, attributes: [.font: regular], bold: semibold, fills: false)
            subtitle = person.user.rawValue
        case .modifier(let modifier):
            image = FabricSymbol.image(SymbolUse(SearchPanelWords.symbol(of: modifier), 13))
            text = plain(SearchPanelWords.meaning(of: modifier))
            subtitle = modifier.syntax
        case .value(let modifier, let offer):
            switch offer {
            case .person(let person):
                showsAvatar = true
                avatar.show(person: person.user, photo: person.photo, from: avatars)
                text = SearchSuggestionStyle.text(person.name, font: semibold)
                subtitle = person.user.rawValue
            case .conversation(let conversation):
                conversationLead(conversation.conversation)
                text = plain(SearchWords.conversationName(conversation.conversation))
                if !conversation.conversation.hasKnownName {
                    subtitle = conversation.alias?.rawValue ?? conversation.conversation.addresses.first ?? conversation.conversation.room.rawValue
                }
            case .me, .date, .fixed:
                image = FabricSymbol.image(SymbolUse(SearchPanelWords.symbol(of: modifier), 13))
                text = plain(label(offer))
            }
        }
    }

    /// A conversation's leading part: its `number` or `lock` on a tile, or the person's or space's avatar.
    private func conversationLead(_ conversation: SearchConversation) {
        switch conversation.mark {
        case .publicRoom, .privateRoom:
            tiled = true
            let symbol: SymbolName = conversation.mark == .privateRoom ? .lock : .number
            conversationGlyph = symbol
            image = FabricSymbol.image(SymbolUse(symbol, 11, .semibold))
        case .person(let user), .group(let user):
            showsAvatar = true
            avatar.show(person: user, photo: conversation.photo, from: avatars)
        case .personNotKnown:
            showsAvatar = true
            avatar.show(.personNotKnown)
        case .space:
            showsAvatar = true
            avatar.show(.roomMonogram(roomID: conversation.room.rawValue, name: conversation.name))
        }
    }

    /// The visible and spoken action name the actual conversation, including for a DM.
    static func inThis(_ conversation: SearchConversation, query: String) -> String {
        if let name = SearchWords.directName(conversation) {
            if query.isEmpty { return L10n.searchInDirect(conversation: name) }
            return L10n.searchWordsInDirect(query: UserText(query), conversation: name)
        }
        let name = UserText(SearchWords.conversationName(conversation))
        if query.isEmpty { return L10n.searchInNamedRoom(conversation: name) }
        return L10n.searchWordsInRoom(query: UserText(query), conversation: name)
    }

    /// `text` with `part` in `bold`, the rest in `regular`.
    static func emphasised(_ text: String, part: String, regular: NSFont, bold: NSFont) -> NSAttributedString {
        let shown = NSMutableAttributedString(string: text, attributes: [.font: regular])
        guard !part.isEmpty else { return shown }
        // The room's display name can contain the same word. Prefer the complete
        // localized query argument over a substring of the room's name.
        let argument = (text as NSString).range(of: "\u{2068}\(part)\u{2069}")
        let range = argument.location == NSNotFound ? (text as NSString).range(of: part, options: .backwards) : argument
        if range.location != NSNotFound {
            shown.addAttribute(.font, value: bold, range: range)
        }
        return shown
    }
}

/// The words of the new panel.
package enum SearchPanelWords {
    /// A chip's words.
    package static func chip(_ chip: SearchQuickFilter) -> String {
        switch chip {
        case .inConversation: L10n.searchQuickInConversation()
        case .fromMe: L10n.searchQuickFromMe()
        case .mentionsMe: L10n.searchPageMentionsMe()
        case .hasLink: L10n.searchPageHasLink()
        case .inThread: L10n.searchPageInThread()
        case .more: L10n.searchQuickMore()
        }
    }

    /// A chip's symbol.
    static func symbol(of chip: SearchQuickFilter) -> SymbolName {
        switch chip {
        case .inConversation: .number
        case .fromMe: .personFill
        case .mentionsMe: .at
        case .hasLink: .link
        case .inThread: .textBubble
        case .more: .plus
        }
    }

    /// A modifier's symbol.
    static func symbol(of modifier: SearchModifier) -> SymbolName {
        switch modifier {
        case .from: .personFill
        case .mentions: .at
        case .with: .person2
        case .in: .number
        case .has: .link
        case .is: .textBubble
        case .before, .after, .on, .during: .calendar
        case .type: .doc
        case .hasmy: .fabricFaceSmiling
        }
    }

    /// A modifier's meaning in the filter list.
    package static func meaning(of modifier: SearchModifier) -> String {
        switch modifier {
        case .from: L10n.searchModifierFrom()
        case .mentions: L10n.searchModifierMentions()
        case .with: L10n.searchModifierWith()
        case .in: L10n.searchModifierIn()
        case .has: L10n.searchModifierHas()
        case .is: L10n.searchModifierIs()
        case .before: L10n.searchModifierBefore()
        case .after: L10n.searchModifierAfter()
        case .on: L10n.searchModifierOn()
        case .during: L10n.searchModifierDuring()
        case .type: L10n.searchModifierType()
        case .hasmy: L10n.searchModifierHasmy()
        }
    }

    /// A section header's title.
    package static func header(_ header: SearchPanelHeader) -> String {
        switch header {
        case .draftDestination: L10n.searchDraftDestination()
        case .recentSearches: L10n.searchRecentSearches()
        case .recentConversations: L10n.searchRecentConversations()
        case .filters, .filterList: L10n.searchFiltersHeader()
        case .conversations: L10n.searchConversationsHeader()
        case .people: L10n.searchPeopleHeader()
        }
    }

    /// A notice's sentence.
    package static func notice(_ notice: SearchPanelNotice) -> String {
        switch notice {
        case .noPerson(let name): L10n.searchNoPersonNamed(name: UserText(name))
        case .noConversation(let name): L10n.searchNoConversationNamed(name: UserText(name.hasPrefix("!") ? L10n.searchUnnamedConversation() : name))
        case .unreadableDate(let date): L10n.searchUnreadableDate(date: UserText(date))
        case .severalPeople(let name): L10n.searchSeveralPeople(name: UserText(name))
        case .missing(.to): L10n.searchMissingTo()
        case .missing(.isSaved), .missing(.hasStar): L10n.searchMissingSaved()
        case .missing(.creator): L10n.searchMissingCreator()
        case .prefixTooShort: L10n.searchPrefixTooShort()
        }
    }

    /// A value's words.
    package static func value(_ offer: SearchValueOffer) -> String {
        switch offer {
        case .me: L10n.searchValueMe()
        case .person(let person): person.name
        case .conversation(let conversation): SearchWords.conversationName(conversation.conversation.name, mark: conversation.conversation.mark)
        case .date(.today): L10n.searchDateToday()
        case .date(.yesterday): L10n.searchDateYesterday()
        case .date(.lastSevenDays): L10n.searchDateLastSevenDays()
        case .date(.lastThirtyDays): L10n.searchDateLastThirtyDays()
        case .date(.month(let year, let month)): monthName(year: year, month: month)
        case .date(.typed(let text)): text
        case .fixed(let value): fixed(value)
        }
    }

    /// A month's name in the person's language, with its year when it is not this year's.
    static func monthName(year: Int, month: Int) -> String {
        var calendar = Calendar.autoupdatingCurrent
        calendar.locale = .autoupdatingCurrent
        let names = calendar.standaloneMonthSymbols
        let name = names.indices.contains(month - 1) ? names[month - 1] : String(month)
        return calendar.component(.year, from: Date()) == year ? name : "\(name) \(year)"
    }

    /// A fixed value's words.
    static func fixed(_ value: SearchFixedOffer) -> String {
        switch value {
        case .link: L10n.searchHasLink()
        case .file: L10n.searchHasFile()
        case .image: L10n.searchHasImage()
        case .video: L10n.searchHasVideo()
        case .audio: L10n.searchHasAudio()
        case .poll: L10n.searchHasPoll()
        case .location: L10n.searchHasLocation()
        case .pin: L10n.searchHasPinned()
        case .reaction: L10n.searchHasReaction()
        case .thread: L10n.searchIsThread()
        case .dm: L10n.searchIsDirect()
        case .images: L10n.searchTypeImages()
        case .videos: L10n.searchTypeVideos()
        case .audioFiles: L10n.searchTypeAudio()
        case .documents: L10n.searchTypeDocuments()
        case .pdfs: L10n.searchTypePDFs()
        case .spreadsheets: L10n.searchTypeSpreadsheets()
        case .presentations: L10n.searchTypePresentations()
        case .archives: L10n.searchTypeArchives()
        case .code: L10n.searchTypeCode()
        }
    }

    /// Keep spaces distinct from chat destinations before Return and in the recents list.
    static func spaceLabel(_ conversation: SearchConversation) -> String? {
        guard conversation.mark == .space else { return nil }
        if case .space(let count) = conversation.line { return L10n.searchSpaceConversations(count: count) }
        return L10n.createMenuSpace()
    }

    /// The kind VoiceOver reads after a row's words.
    package static func kind(of row: SearchPanelRow) -> String {
        switch row {
        case .recentSearch: L10n.searchKindRecentSearch()
        case .page: L10n.railHome()
        case .recentConversation(let item), .conversation(let item, _):
            item.mark == .space ? L10n.createMenuSpace() : L10n.searchKindConversation()
        case .address: L10n.searchKindAddress()
        case .query, .queryIn: L10n.searchKindSearch()
        case .filter, .modifier, .value: L10n.searchKindFilter()
        case .person: L10n.searchKindPerson()
        }
    }

    /// What VoiceOver reads for a row.
    package static func spoken(
        _ row: SearchPanelRow, label: (SearchValueOffer) -> String,
        displayQuery: (String) -> String = { SearchConversationQuery($0, conversation: { _ in nil }).shown }
    ) -> String {
        switch row {
        case .recentSearch(let query): displayQuery(query)
        case .page(let page): page.title
        case .recentConversation(let conversation), .conversation(let conversation, _):
            if let space = spaceLabel(conversation) { SearchWords.conversationName(conversation) + ", " + space }
            else if conversation.hasKnownName { SearchWords.conversationName(conversation) }
            else { "\(L10n.roomTitleUnnamed()), \(conversation.addresses.first ?? conversation.room.rawValue)" }
        case .address(.openLink(let link)): SearchWords.goTo(link)
        case .address(.openRoom(let alias)): L10n.searchOpenAddress(address: alias.rawValue)
        case .address(.message(let user)): L10n.searchMessagePerson(user: user.rawValue)
        case .query(let query): L10n.searchForQuery(query: UserText(displayQuery(query)))
        case .queryIn(let query, let open): SearchPanelRowView.inThis(open.conversation.conversation, query: displayQuery(query))
        case .filter(.from(let person)): L10n.searchFilterFromPerson(person: UserText(person.name))
        case .filter(.inConversation(let conversation)):
            L10n.searchFilterInConversation(conversation: UserText(SearchWords.conversationName(conversation.conversation)))
        case .person(let person, _): "\(person.name), \(person.user.rawValue)"
        case .modifier(let modifier): "\(meaning(of: modifier)), \(modifier.syntax)"
        case .value(_, let offer): label(offer)
        }
    }
}
