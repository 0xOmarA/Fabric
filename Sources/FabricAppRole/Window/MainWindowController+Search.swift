internal import AppKit
internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
package import FabricPresentation
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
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
    /// The search model: the local index first, then server pages, merged by event ID.
    package let model: SearchModel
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
    /// Where focus was before the field took it, which Escape gives it back to.
    var returnFocus = SearchReturnFocus.none

    /// A search of these parts.
    init(model: SearchModel, results: SearchResultsViewController, presenter: SearchCardPresenter, describer: StoreSearchDescriber, open: @escaping (String) -> Void) {
        self.model = model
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
        if search != nil {
            closeSearch(restore: false)
        }
        search = nil
        searchField.clear()
        searchField.forgetAccount()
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
        let readers = surface.readers
        let server: SearchServerSide
        let reach: SearchServerReach
        switch session.capabilities.availability(of: .serverSearch) {
        case .offered:
            server = .available(ServerSearchSession(readers: readers, source: surface.serverSearch, plaintext: DecryptedPayloadSearchSource()))
            reach = .full(server: surface.account.userId.server.rawValue)
        case .notOfferedByServer:
            server = .localOnly
            reach = .full(server: surface.account.userId.server.rawValue)
        case .needsFullAccount:
            server = .localOnly
            reach = .guest
        }
        let model = SearchModel(session: surface.searches.messageSession(), server: server, support: session.serverSearchSupport, census: census)
        let key = surface.key
        let results = SearchResultsViewController(account: key, scheduler: scheduler, describer: describer, census: census) { [weak self] destination in
            self?.openSearchResult(destination)
        }
        results.server = reach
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
        results.spaceChosen = { [weak self] _ in
            self?.closeSearch(restore: false)
        }
        let presenter = SearchCardPresenter(split: split, results: results, options: .shared)
        let search = WindowSearch(model: model, results: results, presenter: presenter, describer: describer) { [weak self] text in
            self?.searchField.show(text: text)
            self?.openSearch(text, scope: .everywhere)
        }
        self.search = search
        results.scopeChanged = { [weak self] choice, name in
            self?.searchField.choose(choice, name: name)
        }
        let field = searchField
        field.describer = describer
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
        field.onSubmit = { [weak self] text, scope in
            self?.openSearch(text, scope: scope)
        }
        field.onOpenConversation = { [weak self] room in
            self?.closeSearch(restore: false)
            self?.navigate(to: .room(key, .room(room), via: []))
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
        nameSearchField(for: session)
    }

    /// Names the window's account in the field's placeholder: its server, or its full user ID when another signed-in
    /// account shares that server (3.6.1, DIR §4.3). The server shows at once; the signed-in accounts are read from the
    /// registry, not from the sessions opened so far (at launch only the shown account's is), and the placeholder names
    /// the user once another of them is on the same server. The composition names it again whenever the registry
    /// changes (`accountsChanged()`).
    func nameSearchField(for session: AccountSession) {
        let user = session.surface.account.userId
        let key = session.surface.key
        searchField.name(server: user.server.rawValue, user: nil)
        let signedIn = signedInUsers
        tasks.spawn { [weak self] in
            let users = await signedIn()
            guard let self, self.session?.surface.key == key else {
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
            search.origin = SearchOrigin(account: session.surface.key, room: session.shownRoom, thread: session.shownThread ?? .main, anchor: readingAnchor())
            search.results.offerScope(scopeConversation(in: session))
            search.presenter.open(windowWidth: window?.frame.width ?? 0)
        } else {
            search.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
        }
        if case .conversation(let room) = scope, search.results.scopeConversation?.room != room {
            search.results.offerScope((room, searchField.scopeName ?? scopeName(of: room, in: session)))
        }
        search.results.search(text, scope: scope)
    }

    /// Escape in the field or the results: the results close, and the content area and focus are as they were before
    /// search opened (3.6.6).
    func escapeSearch() {
        closeSearch()
        restoreFocus()
    }

    /// Closes the results card; unless `restore` is false, what the content area showed when it opened shows again:
    /// the same conversation and timeline, read where it was. Nothing is shown again when no result was opened, so the
    /// cards keep their scroll and focus; nothing of another account is ever shown.
    func closeSearch(restore: Bool = true) {
        guard let search, search.isOpen else {
            return
        }
        search.presenter.close()
        let origin = search.origin
        search.origin = nil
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
        guard let search else {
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
            if case .item(.event(let event)) = rows[index].id {
                return .around(event)
            }
        }
        return .liveEnd
    }

    /// Whether Back returns to the results: below 980 pt a chosen result's conversation replaced them (DIR §4.4).
    var backReturnsToResults: Bool {
        search?.isOpen == true && search?.presenter.arrangement == .conversationOnly
    }

    /// Back below 980 pt: the results show again in place of the chosen result's conversation, and choosing it again
    /// opens it again.
    func returnToResults() {
        search?.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
        search?.results.resultsReturned()
    }

    /// A result was chosen: its conversation shows beside the results.
    private func openSearchResult(_ destination: Destination) {
        search?.origin?.navigated = true
        navigate(to: destination)
        search?.presenter.chose(true, windowWidth: window?.frame.width ?? 0)
    }

    /// Return or a double-click on a result: it becomes the window's conversation and search closes.
    private func commitSearchResult(_ destination: Destination) {
        searchField.clear()
        closeSearch(restore: false)
        navigate(to: destination)
    }

    /// The conversation the scope control offers: the one shown, with its name as the composer writes it.
    private func scopeConversation(in session: AccountSession) -> (room: RoomId, name: String)? {
        guard let room = session.shownRoom else {
            return nil
        }
        return (room, scopeName(of: room, in: session))
    }

    /// `room`'s name as the composer's placeholder writes it: "#name" for a room, the person's name for a direct
    /// conversation.
    func scopeName(of room: RoomId, in session: AccountSession) -> String {
        guard let item = session.list.displayed.first(where: { $0.id == room }) else {
            return room.rawValue
        }
        let name = RoomListText.title(item.title, locale: parts.locale)
        return item.directness == .direct ? name : SearchWords.conversationName(name, mark: .publicRoom)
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

/// The placeholder's naming rule (3.6.1, DIR §4.3): the field names the account's server, or its full user ID when
/// another signed-in account is on the same server.
enum SearchPlaceholderRule {
    /// Whether another of `users` (the signed-in accounts' users) is on `user`'s server.
    static func sharesServer(_ user: UserId, among users: [UserId]) -> Bool {
        users.contains { $0 != user && $0.server == user.server }
    }
}
