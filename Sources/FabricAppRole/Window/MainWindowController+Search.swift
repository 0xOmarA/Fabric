internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
package import FabricPresentation
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import FabricUI
internal import Foundation

/// One account's search in the main window (DESIGN.md 3.6): the model, the results card and where the card sits.
///
/// ```swift
/// let search = try #require(window.search)
/// search.search(for: "budget")
/// ```
@MainActor
package final class WindowSearch {
    /// The search model: the local index first, then server pages, merged by event ID. It is replaced when the
    /// account's server search availability changes (a guest upgrading to a full account).
    package internal(set) var model: SearchModel
    /// The server search availability the model was built for.
    var availability: ActionAvailability
    /// The results card.
    package let results: SearchResultsViewController
    /// Where the results card sits in the split view.
    package let presenter: SearchCardPresenter
    /// What the search surfaces read beyond the hits.
    package let describer: StoreSearchDescriber
    /// Searches `text` everywhere and opens the results card.
    private let open: (String) -> Void
    /// What the content area showed when the results opened, which Escape shows again.
    var origin: SearchOrigin?
    /// Where focus was before the field took it, which Escape gives it back to. It is kept while the results are open,
    /// so focus taken by the field again to refine the query (from the results list) is not where Escape returns.
    var returnFocus = SearchReturnFocus.none
    /// The results Back or Forward shows again while they are closed (3.6.3, 3.6.5).
    package internal(set) var parked: ParkedSearch?
    /// While results Back reopened after Return are open: what Forward makes the window's conversation again.
    package internal(set) var recommit: Destination?
    /// Whether a chosen result is being shown beside the results: such a preview is no visit of Back's history.
    var previewing = false
    /// Results that gave way to a navigation the person asked for (`searchGivesWay()`), parked again at the history
    /// entry that navigation lands on, so Back from there shows them; the person's next navigation drops it.
    var landing: ((HistoryEntry?) -> ParkedSearch)?
    /// The close circle of the card beside the results, in the conversation header while that card is beside them.
    package let besideClose = SearchBesideCloseView()
    /// The new results page, once `useSearchResultsPage` put it in the results card in place of `results`.
    package internal(set) var page: SearchResultsPageController?

    /// A search of these parts.
    init(
        model: SearchModel, availability: ActionAvailability, results: SearchResultsViewController, presenter: SearchCardPresenter,
        describer: StoreSearchDescriber, open: @escaping (String) -> Void
    ) {
        self.model = model
        self.availability = availability
        self.results = results
        self.presenter = presenter
        self.describer = describer
        self.open = open
    }

    /// Searches `text` in every conversation of the account, as Return on the field's query row does.
    package func search(for text: String) {
        open(text)
    }

    /// Whether the results card is open.
    package var isOpen: Bool {
        presenter.isOpen
    }
}

/// What the content area showed when the results opened (3.6.6): the account and its conversation, the timeline (main
/// or a thread) and where it was read, and whether a result has been opened since, which changed what shows.
struct SearchOrigin {
    /// The account searched.
    let account: AccountKey
    /// The conversation shown, if any.
    let room: RoomId?
    /// Its timeline: the main timeline or a thread's view.
    let thread: ThreadSelection
    /// Where it was read: the live end when pinned there, else the event at the middle of the visible rows.
    let anchor: TimelineAnchor
    /// Whether a result was opened since, so the conversation shown is no longer the one above.
    var navigated = false
}

/// Results kept while they are closed, which Back or Forward shows again as they were (3.6.3, 3.6.5): Return on a result
/// parks them for Back, and Back from the open results parks them for Forward. The results card keeps its own state while
/// it is out of the window (the query's results, the tab, the chosen row); the parked record keeps what the window
/// needs to show them again: the field's text and scope, where they opened from, focus, and the list's scroll.
package struct ParkedSearch {
    /// Which step shows them again.
    package let way: HistoryDirection
    /// The account searched.
    let account: AccountKey
    /// The history entry current when they were parked: another one (the user went elsewhere) makes them stale.
    let at: HistoryEntry?
    /// The query as typed.
    package let query: String
    /// Where it looked.
    package let scope: SearchScopeChoice
    /// The scoped conversation's name, while scoped.
    let scopeName: SearchScopeName?
    /// What the content area showed before search opened, which Escape shows again.
    let origin: SearchOrigin?
    /// Where focus was before search opened.
    let returnFocus: SearchReturnFocus
    /// Whether a chosen result showed beside the results.
    let chosenShown: Bool
    /// The results list's scroll.
    let scroll: CGPoint
    /// What Return made the window's conversation (Back's parking only), which Forward makes it again.
    let committed: Destination?
}

/// Where focus was before the search field took it (3.6.6), named so that it survives the conversation being shown
/// again: the composer and the timeline are rebuilt when a conversation is shown.
enum SearchReturnFocus {
    /// Nowhere known.
    case none
    /// The conversation's composer.
    case composer
    /// The conversation's timeline.
    case timeline
    /// The room list.
    case roomList
    /// Another view of the window.
    case view(WeakView)
}

/// A view held weakly.
final class WeakView {
    /// The view, while it lives.
    weak var view: NSView?

    /// A weak hold of `view`.
    init(_ view: NSView) {
        self.view = view
    }
}

extension MainWindowController {
    /// Builds `session`'s search: the model over its message index and server search, the results card and its place,
    /// and the field's sources and actions.
    ///
    /// The window's session is already the new account's when this runs, so the old account's results close without
    /// showing anything again, and the field forgets the old account's text and scope: nothing of the old account's
    /// search reaches the new one (its room, its history or its selection).
    func configureSearch(for session: AccountSession) {
        dropSearch()
        let surface = session.surface
        let locale = parts.locale
        let census = ResourceCensus(activity: parts.time.activity)
        let own = OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key)
        let describer = StoreSearchDescriber(
            readers: surface.readers, own: own, directory: surface.searches.directory,
            formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale), locale: locale
        ) { title in
            RoomListText.title(title, locale: locale)
        }
        let availability = session.capabilities.availability(of: .serverSearch)
        let (model, reach) = searchModel(of: session, availability: availability, census: census)
        let key = surface.key
        let results = SearchResultsViewController(account: key, scheduler: scheduler, describer: describer, census: census) { [weak self] destination in
            self?.openSearchResult(destination)
        }
        results.avatars = session.avatars
        results.server = reach
        results.poster = parts.poster
        results.screenReader = parts.screenReader
        results.clock = parts.clock
        results.online = { [weak session] in
            session?.listModel.freshness != .offline
        }
        results.show(model)
        results.files = surface.media.repository
        results.downloadLimit = downloadLimit.bytes
        results.committed = { [weak self] destination in
            self?.commitSearchResult(destination)
        }
        results.escaped = { [weak self] in
            self?.searchField.clear()
            self?.escapeSearch()
        }
        results.spaceChosen = { [weak self] space in
            self?.chooseSpaceResult(space)
        }
        results.quickLook = { [weak self] media, index in
            self?.openQuickLook(media, at: index, account: key)
        }
        results.openViewer = { [weak self] media, room in
            self?.openSearchResult(media, room: room, account: key) ?? false
        }
        let presenter = SearchCardPresenter(split: split, results: results, options: parts.displayOptions)
        let search = WindowSearch(model: model, availability: availability, results: results, presenter: presenter, describer: describer) { [weak self] text in
            self?.searchField.show(text: text)
            self?.openSearch(text, scope: .everywhere)
        }
        self.search = search
        presenter.arranged = { [weak self] in
            self?.followBesideClose()
        }
        search.besideClose.onClose = { [weak self] in
            self?.closeBesideCard()
        }
        results.scopeChanged = { [weak self] choice, name in
            self?.searchField.choose(choice, name: name)
        }
        let field = searchField
        field.describer = describer
        field.avatars = session.avatars
        field.canMessage = { [weak session] _ in
            session?.capabilities.offers(.startDirectChat) ?? false
        }
        let links = surface.links
        field.directConversationExists = { user in
            if case .existing = await links.directChat(with: user) { true } else { false }
        }
        field.focusEntered = { [weak self] previous in
            self?.noteSearchFocus(from: previous)
        }
        field.recents = { [weak self] in
            self?.recentRooms(of: key) ?? []
        }
        field.recentPhotos = SearchRecentPhotos(
            reader: surface.readers, own: own, formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale))
        field.files = surface.media.repository
        field.downloadLimit = downloadLimit.bytes
        field.onOpenPhotos = { [weak self] photos, index in
            let openable = photos.filter { $0.media != nil }
            guard let start = openable.firstIndex(where: { $0.event == photos[index].event }) else {
                return
            }
            self?.searchField.clear()
            self?.openQuickLook(openable.compactMap(\.media), at: start, account: key)
        }
        field.onSubmit = { [weak self] text, scope in
            self?.openSearch(text, scope: scope)
        }
        field.onOpenConversation = { [weak self] room in
            self?.closeSearch(restore: false)
            self?.navigate(to: .room(key, .room(room), via: []))
        }
        field.onOpenLink = { [weak self] link in
            self?.closeSearch(restore: false)
            self?.openPastedLink(link)
        }
        field.onOpenAddress = { [weak self] alias in
            self?.closeSearch(restore: false)
            self?.navigate(to: .room(key, .alias(alias), via: []))
        }
        field.onMessage = { [weak self] user in
            self?.closeSearch(restore: false)
            self?.navigate(to: .chat(key, user))
        }
        field.onEscape = { [weak self] in
            self?.escapeSearch()
        }
        field.onOpenProfile = { [weak self] user in
            self?.showProfile(user, of: key, click: nil)
        }
        field.onOpenMessage = { [weak self] text, preview in
            self?.openSearch(text, scope: .everywhere)
            self?.search?.results.choose(preview.event)
        }
        field.driver.feeds = panelFeeds(of: session, describer: describer)
        field.people = peopleLookup(of: session, census: census)
        nameSearchField(for: session)
        followServerSearch(of: session, census: census)
        if parts.searchResultsPage {
            useSearchResultsPage(source: seamResultsSource(of: session))
        }
    }

    /// The results page's source for `session`'s account: its message search through the seam, whichever engine the
    /// switch and the move let answer, and its directories for names, conversations and people.
    package func seamResultsSource(of session: AccountSession) -> SeamResultsSource {
        let surface = session.surface
        let locale = parts.locale
        let echo = parts.echoClock
        let now: @Sendable () -> Date = { TimeFormatter.date(of: echo.now()) }
        let resolver = surface.searches.valueResolver(use: NoSearchUse(), visibility: .everyConversation, now: now)
        return SeamResultsSource(
            search: surface.messageSearch, resolver: resolver, directory: surface.searches.directory, readers: surface.readers,
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), locale: locale,
            title: { RoomListText.title($0, locale: locale) },
            dates: { QueryDateContext(now: now(), timeZone: .autoupdatingCurrent) })
    }

    /// What the owner's order's suggestions panel reads for `session` (3.6.2): today's directories and index behind the
    /// panel's protocols, the open conversation, the recents; recent searches in memory and no use signals until the
    /// store step that keeps them.
    private func panelFeeds(of session: AccountSession, describer: StoreSearchDescriber) -> SearchPanelFeeds {
        let surface = session.surface
        let key = surface.key
        var feeds = SearchPanelFeeds()
        feeds.directory = StoreSearchPanelDirectory(describer: describer, directory: surface.searches.directory)
        feeds.recents = recentSearches(of: key)
        let echo = parts.echoClock
        let resolver = surface.searches.valueResolver(use: NoSearchUse(), visibility: .everyConversation, now: { TimeFormatter.date(of: echo.now()) })
        feeds.resolveConversation = { value in
            let kind: ConversationValue = value.hasPrefix("#") ? .alias(value) : .name(value)
            guard case .conversations(let matches) = await resolver.resolve(conversation: kind), matches.count == 1 else { return nil }
            return await describer.conversations(of: matches.map(\.roomID)).first
        }
        // The text is read by the query language, with dates read as the results page reads them (3.6.2).
        feeds.reader = SearchPanelQueryReader { QueryDateContext(now: TimeFormatter.date(of: echo.now()), timeZone: .autoupdatingCurrent) }
        feeds.previews = IndexSearchPreviews(session: surface.messageSearch.view(), describer: describer)
        feeds.supportsMentions = {
            await surface.messageSearch.abilities(.account, visible: .everything).contains(.mentions)
        }
        feeds.now = { [clock = parts.echoClock] in
            Date(timeIntervalSince1970: TimeInterval(clock.now().milliseconds) / 1_000)
        }
        feeds.recentRooms = { [weak self] in
            self?.recentRooms(of: key) ?? []
        }
        feeds.open = { [weak self, weak session] in
            self?.openPanelConversation(in: session)
        }
        feeds.conversation = { [weak self, weak session] room in
            guard let self, let session, session.list.displayed.contains(where: { $0.id == room }) else {
                return nil
            }
            return self.panelConversation(of: room, in: session).conversation
        }
        return feeds
    }

    /// The people the search field lists for `session`: its local people directory, and its homeserver's user directory
    /// unless the account may not ask it (a guest), asked once typing rests for 300 ms on the window's clock.
    private func peopleLookup(of session: AccountSession, census: ResourceCensus) -> SearchPeopleLookup {
        let clock = OpenedClock.continuous(of: parts.time)
        return SearchPeopleLookup(source: searchPeople(of: session), pause: Self.peoplePause, census: census) {
            try await clock.sleep(for: $0)
        }
    }

    /// The one people source of search for `session` (the panel's and the results page's People kind): its local people
    /// directory, and its homeserver's user directory unless the account may not ask it (a guest).
    func searchPeople(of session: AccountSession) -> AccountSearchPeople {
        let searches = session.surface.searches
        let server: (any PeopleDirectorySource)? =
            switch session.capabilities.availability(of: .searchUsers) {
            case .offered: searches.profiles
            case .needsFullAccount, .notOfferedByServer: nil
            }
        return AccountSearchPeople(directory: searches.directory, server: server)
    }

    /// How long typing rests before the homeserver's user directory is asked.
    static let peoplePause = Duration.milliseconds(300)

    /// The conversation `session` shows, as the panel's In This Conversation and ⌥⌘F write it.
    private func openPanelConversation(in session: AccountSession?) -> SearchOpenConversation? {
        guard let session, let room = session.shownRoom else {
            return nil
        }
        return SearchOpenConversation(panelConversation(of: room, in: session))
    }

    /// `room` as the list shows it, with its ID for a selected filter.
    private func panelConversation(of room: RoomId, in session: AccountSession) -> SearchPanelConversation {
        let name = scopeName(of: room, in: session)
        let item = session.list.displayed.first { $0.id == room }
        // Whose conversation it is, as the sidebar's row read it (`ConversationFaces`).
        let mark: SearchRoomMark =
            switch item?.face {
            case .person(let person)?: .person(person)
            case .group(let lead, _)?: .group(lead)
            case .personNotKnown?: .personNotKnown
            case .room?, nil: name.isPrivate ? .privateRoom : .publicRoom
            }
        let conversation = SearchConversation(
            room: room, name: name.name, mark: mark, line: .members(0), membership: .joined, encrypted: nil, photo: item?.personAvatar)
        return SearchPanelConversation(conversation, alias: nil)
    }

    /// The account's recent searches, kept in memory while the account is signed in, until the store step keeps them (O6,
    /// V4); signing out empties and drops them (`forget(_:)`).
    private func recentSearches(of account: AccountKey) -> InMemoryRecentSearches {
        if let kept = panelRecentSearches[account] {
            return kept
        }
        let kept = InMemoryRecentSearches()
        panelRecentSearches[account] = kept
        return kept
    }

    /// Takes the search of the account shown down (another account is shown, or none: the account left, a status or the
    /// sign-in shows in its place): its results card closes without showing anything again, its parked results and its
    /// close circle go, and the toolbar's field forgets the query, scope, placeholder and everything it read of the
    /// account (its describer, recents, recent photos and thumbnails, and any read still on its way). Nothing of the
    /// account's search stays on screen or answers the field.
    func dropSearch() {
        if search != nil {
            closeSearch(restore: false)
        }
        search?.besideClose.removeFromSuperview()
        header.trailingReserve = 0
        search = nil
        searchNamings += 1
        searchField.clear()
        searchField.forgetAccount()
    }

    /// The search model of `session` for its server search `availability`, and how the results card names the server:
    /// a full account searches its server's history (unless the server does not), a guest never does (DC 9.10).
    private func searchModel(of session: AccountSession, availability: ActionAvailability, census: ResourceCensus) -> (SearchModel, SearchServerReach) {
        let surface = session.surface
        let server: SearchServerSide
        let reach: SearchServerReach
        switch availability {
        case .offered:
            server = .available(ServerSearchSession(readers: surface.readers, source: surface.serverSearch, plaintext: DecryptedPayloadSearchSource()))
            reach = .full(server: surface.account.userId.server.rawValue)
        case .notOfferedByServer:
            server = .localOnly
            reach = .full(server: surface.account.userId.server.rawValue)
        case .needsFullAccount:
            server = .localOnly
            reach = .guest
        }
        let model = SearchModel(session: surface.messageSearch.view(), server: server, support: session.serverSearchSupport, census: census)
        return (model, reach)
    }

    /// Follows `session`'s server search availability, which changes without the window being rebuilt (a guest
    /// upgrading to a full account, ES 1.4.7): the search takes a model for the new availability, and open results
    /// search again with it, so the server row and footnote follow at once. Closed results Back or Forward would show
    /// are no longer shown: they were the old model's.
    private func followServerSearch(of session: AccountSession, census: ResourceCensus) {
        let availability = withObservationTracking {
            session.capabilities.availability(of: .serverSearch)
        } onChange: { [weak self, weak session] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak session] in
                    guard let self, let session, self.session === session else {
                        return
                    }
                    self.followServerSearch(of: session, census: census)
                }
            }
        }
        guard let search, search.availability != availability else {
            return
        }
        let (model, reach) = searchModel(of: session, availability: availability, census: census)
        search.model = model
        search.availability = availability
        search.parked = nil
        search.results.server = reach
        search.results.show(model)
        if search.isOpen {
            search.results.search(search.results.query, scope: search.results.scope)
        }
        refreshNavigation()
    }

    /// Names the window's account in the field's placeholder: its server, or its full user ID when another signed-in
    /// account shares that server (3.6.1, 3.19, DIR §4.3). It names it at once by the signed-in accounts the window
    /// holds (the registry's rows, which the composition sets before it shows an account and again whenever the registry
    /// changes), then by the registry's signed-in accounts as read now, not by the sessions opened so far (at launch only
    /// the shown account's is). Only the latest naming's read may name it, so a read that a later change overtook never
    /// puts back an older list's name, and a registry that cannot be read keeps the name given by the accounts held. The composition names it again whenever the registry changes (`accountsChanged()`).
    func nameSearchField(for session: AccountSession) {
        let user = session.surface.account.userId
        let key = session.surface.key
        let held = signedInAccounts.map(\.userId)
        searchField.name(server: user.server.rawValue, user: SearchPlaceholderRule.sharesServer(user, among: held) ? user.rawValue : nil)
        searchNamings += 1
        let naming = searchNamings
        let signedIn = signedInUsers
        tasks.spawn { [weak self] in
            let users = await signedIn()
            guard let users, let self, self.session?.surface.key == key, self.searchNamings == naming else {
                return
            }
            let shared = SearchPlaceholderRule.sharesServer(user, among: users)
            self.searchField.name(server: user.server.rawValue, user: shared ? user.rawValue : nil)
        }
    }

    /// The registry changed (an account signed in or out): the placeholder names the account again.
    package func accountsChanged() {
        guard let session else {
            return
        }
        nameSearchField(for: session)
    }

    /// Opens the results card for `text` in `scope`, beside the conversation shown. A search scoped to a conversation
    /// (Find in Conversation, also while the results are open) offers that conversation in the scope control, so the
    /// control shows the scope searched.
    func openSearch(_ text: String, scope: SearchScopeChoice) {
        guard let session, let search else {
            return
        }
        if !search.isOpen {
            search.parked = nil
            search.landing = nil
            search.origin = SearchOrigin(account: session.surface.key, room: session.shownRoom, thread: session.shownThread ?? .main, anchor: readingAnchor())
            search.results.offerScope(scopeConversation(in: session))
            search.presenter.open(windowWidth: window?.frame.width ?? 0)
        } else {
            search.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
        }
        if case .conversation(let room) = scope, search.results.scopeConversation?.room != room {
            search.results.offerScope((room, searchField.scopeName ?? scopeName(of: room, in: session)))
        }
        search.recommit = nil
        if let page = search.page {
            page.model.search(text)
        } else {
            search.results.search(text, scope: scope)
        }
        refreshNavigation()
    }

    /// Escape in the field or the results: the results close, and the content area and focus are as they were before
    /// search opened (3.6.6).
    func escapeSearch() {
        search?.parked = nil
        search?.landing = nil
        closeSearch()
        restoreFocus()
        refreshNavigation()
    }

    /// Closes the results card; unless `restore` is false, what the content area showed when it opened shows again:
    /// the same conversation and timeline, read where it was. Nothing is shown again when no result was opened, so the
    /// cards keep their scroll and focus; nothing of another account is ever shown.
    func closeSearch(restore: Bool = true) {
        guard let search, search.isOpen else {
            return
        }
        search.presenter.close()
        search.recommit = nil
        publisher.showsSearchPreview = false
        let origin = search.origin
        search.origin = nil
        defer { refreshNavigation() }
        guard restore, let session, let origin, origin.account == session.surface.key, origin.navigated else {
            return
        }
        if let room = origin.room {
            session.show(room, anchor: origin.anchor, thread: origin.thread)
        } else if session.shownRoom != nil {
            session.showNoRoom()
        }
    }

    /// Gives focus back to where it was before the field took it.
    private func restoreFocus() {
        guard let search, let window else {
            return
        }
        let room = session?.shownRoom
        switch search.returnFocus {
        case .none:
            return
        case .composer:
            if let room {
                focus.focus(.mainComposer(room))
            }
        case .timeline:
            if let room {
                focus.focus(.timeline(room))
            }
        case .roomList:
            focus.focus(.roomList)
        case .view(let view):
            if let view = view.view, let content = window.contentView, view.isDescendant(of: content) {
                window.makeFirstResponder(view)
            }
        }
    }

    /// Focus entered the field from `previous`: remembers where it was, by what it was, since the composer and the
    /// timeline are rebuilt when their conversation shows again.
    private func noteSearchFocus(from previous: NSResponder?) {
        guard let search, !search.isOpen else {
            return
        }
        let view = previous as? NSView
        if let view, view === pane.composer?.textView || view.isDescendant(of: pane.composer?.textView ?? NSView()) {
            search.returnFocus = .composer
        } else if let view, view === timeline.table || view.isDescendant(of: timeline.table) {
            search.returnFocus = .timeline
        } else if let view, let list = session?.list.table, view === list || view.isDescendant(of: list) {
            search.returnFocus = .roomList
        } else if let view {
            search.returnFocus = .view(WeakView(view))
        } else {
            search.returnFocus = .none
        }
    }

    /// Where the shown timeline is read: its live end when pinned there (or nothing shows), else the event nearest
    /// the middle of the visible rows, which a timeline opened around it centres again.
    private func readingAnchor() -> TimelineAnchor {
        let table = timeline.table
        let rows = timeline.displayed
        guard !rows.isEmpty, let clip = table.enclosingScrollView?.contentView else {
            return .liveEnd
        }
        let visible = clip.documentVisibleRect
        guard visible.maxY < table.bounds.height - TimelineViewController.liveEdgeSlack else {
            return .liveEnd
        }
        let middle = table.row(at: NSPoint(x: visible.midX, y: visible.midY))
        let start = middle >= 0 ? middle : rows.count - 1
        let order = (0..<rows.count).sorted { abs($0 - start) < abs($1 - start) }
        for index in order {
            if let event = rows[index].shownEvent {
                return .around(event)
            }
        }
        return .liveEnd
    }

    /// Whether Back returns to the results: below 980 pt a chosen result's conversation replaced them (DIR §4.4).
    var backReturnsToResults: Bool {
        search?.isOpen == true && search?.presenter.arrangement == .conversationOnly
    }

    /// Whether search holds Back and Forward: while the results are open, no step walks the room history behind them,
    /// which would change the conversation beside them (3.6.3, 3.6.6).
    var searchHoldsHistory: Bool {
        search?.isOpen == true
    }

    /// Whether a step in `direction` belongs to search (3.6.3, 3.6.5): Back while the results are open (it returns to
    /// them below 980 pt, else it leaves them as Escape does); Forward while results Back or Forward reopened over the
    /// result Return opened are open (that result is the window's conversation again); and either step to results
    /// parked for it, while the history is where they were parked.
    func searchCanStep(_ direction: HistoryDirection) -> Bool {
        guard let search, let session else {
            return false
        }
        if search.isOpen {
            return direction == .back || search.recommit != nil
        }
        guard let parked = search.parked, parked.account == session.surface.key, parked.at == history.current else {
            return false
        }
        return parked.way == direction
    }

    /// Takes a step in `direction` when it belongs to search; false when the history takes it. While the results are
    /// open every step is search's: one search cannot take does nothing.
    func stepSearch(_ direction: HistoryDirection) -> Bool {
        guard let search, searchHoldsHistory || searchCanStep(direction) else {
            return false
        }
        if search.isOpen {
            switch direction {
            case .back where backReturnsToResults:
                returnToResults()
            case .back:
                leaveSearch()
            case .forward:
                if let destination = search.recommit {
                    commitSearchResult(destination)
                }
            }
        } else if let parked = search.parked {
            reopenSearch(parked)
        }
        refreshNavigation()
        return true
    }

    /// The toolbar's Back and Forward follow what the commands would do now, search's steps included.
    func refreshNavigation() {
        toolbar.history(ToolbarNavigation(back: canPerform(.back) ? .enabled : .disabled, forward: canPerform(.forward) ? .enabled : .disabled))
    }

    /// Records that the window shows `entry`, unless it shows beside the results as a chosen result's preview; the entry
    /// it leaves keeps `leaving`, where the person was reading it, which Back returns to. Results that gave way to the
    /// navigation showing it are parked at it, for Back.
    func visit(_ entry: HistoryEntry, leaving: LeftPlaces = LeftPlaces(main: nil)) {
        guard search?.previewing != true else {
            return
        }
        if let step = stepping, step.account == entry.account, step.room == entry.room {
            stepping = nil
            return
        }
        stepping = nil
        if histories[entry.account]?.current?.shows(entry) != true {
            histories[entry.account, default: NavigationHistory()].keepPlace(leaving)
        }
        histories[entry.account, default: NavigationHistory()].visit(entry)
        if let search, let landing = search.landing {
            search.landing = nil
            search.parked = landing(history.current)
            refreshNavigation()
        }
    }

    /// The person asked for a navigation while the results are open: the rail's Home, DMs or Mentions, a space tile or
    /// Go › Space, the View menu, a conversation in the list, a go-to command, a link, a notification
    /// (`startNavigation()`, which every one of them starts with). The results give way, as Slack's do: they close, what
    /// the content area showed before a result was previewed beside them shows again, and the navigation goes where it
    /// says; Back from where it lands shows the results again as they were (the field's text and scope, the tab, the
    /// list's scroll; the results card keeps its own results and tab while it is out of the window). A result previewed
    /// beside them is no such navigation (`previewing`), and search's own Return and space results close them first.
    func searchGivesWay() {
        guard let search else {
            return
        }
        search.landing = nil
        guard search.isOpen, !search.previewing, let session else {
            return
        }
        let parked = park(search, way: .back, committed: nil, account: session.surface.key, chosenShown: false)
        searchField.clear()
        closeSearch()
        search.parked = parked(history.current)
        search.landing = parked
        refreshNavigation()
    }

    /// Shows the close circle in the conversation header, after its buttons, exactly while the conversation
    /// card is beside the results (3.6.5). The circle sits at the header's trailing end, where the header keeps room for
    /// it: the right end, or the left end in a right-to-left language (DESIGN.md 3.0), and it stays at that end as the
    /// header's width changes.
    func followBesideClose() {
        guard let search else {
            return
        }
        let shows = search.isOpen && search.presenter.arrangement == .beside
        let circle = search.besideClose
        header.trailingReserve = shows ? SearchBesideCloseView.side + SearchBesideCloseView.gap : 0
        guard shows else {
            circle.removeFromSuperview()
            return
        }
        if !header.subviews.contains(circle) {
            header.addSubview(circle)
        }
        let side = SearchBesideCloseView.side
        let mirror = LayoutMirror(header)
        circle.frame = mirror(
            CGRect(
                x: header.bounds.width - FabricMetric[.headerTrailing] - side, y: ((ConversationHeaderView.titleRow - side) / 2).rounded(), width: side,
                height: side))
        circle.autoresizingMask = mirror.rightToLeft ? [.maxXMargin] : [.minXMargin]
    }

    /// The close circle: the card beside the results closes and the results card widens to the content area; the
    /// chosen result, if any, opens again when chosen.
    func closeBesideCard() {
        guard let search, search.isOpen else {
            return
        }
        search.results.resultsReturned()
        search.presenter.closeBeside(windowWidth: window?.frame.width ?? 0)
        window?.makeFirstResponder(search.results.table)
        refreshNavigation()
    }

    /// Back below 980 pt: the results show again in place of the chosen result's conversation, and choosing it again
    /// opens it again.
    func returnToResults() {
        search?.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
        search?.results.resultsReturned()
        refreshNavigation()
    }

    /// Back while the results are open: they close as Escape closes them, and Forward shows them again as they were.
    /// Results Back reopened over the result Return opened are a step of the history of their own, between the
    /// conversation search started from and that result: while the history stands on that result, Back from them is
    /// the history's Back to the conversation before, never a new visit of it, so Forward shows the results again and
    /// Forward again the result.
    private func leaveSearch() {
        guard let search, let session else {
            return
        }
        let committed = search.recommit
        let parked = park(search, way: .forward, committed: committed, account: session.surface.key)
        searchField.clear()
        if let committed, let room = Self.room(of: committed), history.current?.room == room, history.canStep(.back) {
            search.parked = nil
            closeSearch(restore: false)
            step(.back)
            restoreFocus()
            refreshNavigation()
        } else {
            escapeSearch()
        }
        search.parked = parked(history.current)
    }

    /// The conversation a result's destination opens.
    private static func room(of destination: Destination) -> RoomId? {
        switch destination {
        case .event(_, let room, _, _), .room(_, .room(let room), _): room
        default: nil
        }
    }

    /// The parts of the open results that showing them again needs; the history entry is given once it is current.
    /// `chosenShown` false shows them again without the result chosen beside them (it is no longer what the window shows).
    private func park(
        _ search: WindowSearch, way: HistoryDirection, committed: Destination?, account: AccountKey, chosenShown: Bool? = nil
    ) -> (HistoryEntry?) -> ParkedSearch {
        let results = search.results
        let query = search.page?.model.text.text ?? results.query
        let scope = results.scope
        let scopeName = searchField.scopeName
        let origin = search.origin
        let focus = search.returnFocus
        let shown = chosenShown ?? search.page?.chosenShown ?? results.chosenShown
        let scroll = search.page?.scrollOffset ?? results.scrollOffset
        return { at in
            ParkedSearch(
                way: way, account: account, at: at, query: query, scope: scope, scopeName: scopeName, origin: origin, returnFocus: focus,
                chosenShown: shown, scroll: scroll, committed: committed)
        }
    }

    /// Shows parked results again as they were: the field's text and scope, the tab, the chosen result (beside them
    /// when the window is wide enough, else the results alone, as Back below 980 pt shows them), the scroll and focus in
    /// the list. Escape then shows what the content area showed before search first opened.
    private func reopenSearch(_ parked: ParkedSearch) {
        guard let search else {
            return
        }
        search.parked = nil
        search.origin = parked.origin
        search.returnFocus = parked.returnFocus
        searchField.choose(parked.scope, name: parked.scopeName)
        searchField.show(text: parked.query)
        let width = window?.frame.width ?? 0
        search.presenter.open(windowWidth: width)
        let wide = width >= SearchLayout.stackBelow
        switch parked.way {
        case .back:
            search.recommit = parked.committed
            if wide, parked.chosenShown {
                search.presenter.chose(true, windowWidth: width)
            } else {
                search.results.resultsReturned()
            }
        case .forward:
            search.recommit = parked.committed
            if wide, parked.chosenShown {
                if let page = search.page {
                    page.reopenChosen()
                } else {
                    search.results.reopenChosen()
                }
            } else {
                search.results.resultsReturned()
            }
        }
        if let page = search.page {
            // The new page keeps its own results, cards and choice while closed: only its scroll is put back.
            page.view.layoutSubtreeIfNeeded()
            page.scrollOffset = parked.scroll
            window?.makeFirstResponder(page.document)
            return
        }
        search.results.view.layoutSubtreeIfNeeded()
        search.results.scrollOffset = parked.scroll
        window?.makeFirstResponder(search.results.table)
    }

    /// A result was chosen: its conversation shows beside the results, which is no visit of Back's history, and no
    /// choice of the list pane: its selected row and the selection kept for the next launch stay the conversation's
    /// search started from until Return makes the result the window's conversation (3.6.5, 3.6.6). It is a preview
    /// until then: nothing another person sees follows from it (`AttentionPublisher.showsSearchPreview`).
    func openSearchResult(_ destination: Destination) {
        guard let search else {
            return
        }
        search.origin?.navigated = true
        search.previewing = true
        // A preview until Return or a double click opens it for real: no read receipt, read marker or typing notice.
        publisher.showsSearchPreview = true
        session?.showsPreview = true
        showSearchResult(destination, beside: true)
        session?.showsPreview = false
        search.previewing = false
        search.presenter.chose(true, windowWidth: window?.frame.width ?? 0)
        if case .event(_, _, let event, _) = destination {
            timeline.flashSearchResult(event, marks: search.marks(of: event))
        }
        refreshNavigation()
    }

    /// Shows a result's `destination` at once. A result knows its thread, so nothing is looked up in the store, as
    /// `showEvent` does for an event whose thread its sender did not know: a result in the main timeline shows its
    /// conversation around it. A thread reply shows its thread beside the results (`beside`), since the thread card is
    /// closed while they are open (3.6.6); once chosen with Return it opens as every jump to a thread reply does, the
    /// conversation around the root with the thread card at the reply (3.8). Each shows before this returns, so the
    /// preview's flags, the flash and the history entry Back parks the results at all see the result shown.
    private func showSearchResult(_ destination: Destination, beside: Bool) {
        guard case .event(let account, let room, let event, let thread) = destination else {
            navigate(to: destination)
            return
        }
        if case .thread = thread, !beside {
            navigate(to: destination)
            return
        }
        statistics.navigations += 1
        show(room, of: account, anchor: .around(event), thread: thread, record: .event(account, room, event))
    }

    /// Return or a double-click on a result: it becomes the window's conversation and search closes; Back shows the
    /// results again as they were.
    func commitSearchResult(_ destination: Destination) {
        guard let search, let session else {
            return
        }
        let parked = park(search, way: .back, committed: destination, account: session.surface.key)
        searchField.clear()
        closeSearch(restore: false)
        showSearchResult(destination, beside: false)
        search.parked = parked(history.current)
        refreshNavigation()
    }

    /// A space result: search closes and the space's rail tile is chosen, the list showing its conversations (3.6.5).
    private func chooseSpaceResult(_ space: RoomId) {
        searchField.clear()
        closeSearch(restore: false)
        session?.chooseFilter(.space(space))
    }

    /// The conversation the scope control offers: the one shown, with its name as the composer writes it.
    private func scopeConversation(in session: AccountSession) -> (room: RoomId, name: SearchScopeName)? {
        guard let room = session.shownRoom else {
            return nil
        }
        return (room, scopeName(of: room, in: session))
    }

    /// `room`'s name as the composer's placeholder writes it: "#name" for a room anyone may join, the padlock and the
    /// name for a private room, the person's name for a direct conversation.
    func scopeName(of room: RoomId, in session: AccountSession) -> SearchScopeName {
        guard let item = session.list.displayed.first(where: { $0.id == room }) else {
            return SearchScopeName(name: L10n.searchUnnamedConversation(), glyph: nil)
        }
        let name = RoomListText.title(item.title, locale: parts.locale)
        guard item.directness != .direct else {
            return SearchScopeName(name: name, glyph: nil)
        }
        return SearchScopeName(name: name, glyph: item.access == .closed ? .lock : .number)
    }

    /// Find in Conversation: the field scoped to the shown conversation, focused.
    package func findInConversation() {
        guard let session, let room = session.shownRoom else {
            return
        }
        searchField.scope(to: room, name: scopeName(of: room, in: session))
    }

    /// The account's most recently opened conversations, newest first.
    private func recentRooms(of account: AccountKey) -> [RoomId] {
        var seen: Set<RoomId> = []
        var rooms: [RoomId] = []
        for entry in history.entries.reversed() where entry.account == account && !seen.contains(entry.room) {
            seen.insert(entry.room)
            rooms.append(entry.room)
        }
        return rooms
    }
}

/// The placeholder's naming rule (3.6.1, 3.19, DIR §4.3): the field names the account's server, or its full user ID
/// when another signed-in account is on the same server.
enum SearchPlaceholderRule {
    /// Whether another of the signed-in accounts is on `user`'s server: `users` lists each signed-in account's user once,
    /// the shown account's among them, so a second account of another user, or of the same user, on that server counts.
    /// An empty list (none read yet) names the server.
    static func sharesServer(_ user: UserId, among users: [UserId]) -> Bool {
        users.filter { $0.server == user.server }.count >= 2
    }
}
