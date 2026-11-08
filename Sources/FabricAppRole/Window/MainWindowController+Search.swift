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
    /// The conversation shown when the results opened, which Escape shows again.
    var before: RoomId?
    /// Follows the window's width for the narrow-window stack.
    var resize: (any NSObjectProtocol)?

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

extension MainWindowController {
    /// Builds `session`'s search: the model over its message index and server search, the results card and its place,
    /// and the field's sources and actions.
    func configureSearch(for session: AccountSession) {
        if let previous = search {
            closeSearch()
            previous.resize.map(NotificationCenter.default.removeObserver)
        }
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
        let model = SearchModel(session: surface.searches.messageSession(), server: server, census: census)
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
            self?.closeSearch()
        }
        results.spaceChosen = { [weak self] _ in
            self?.closeSearch(restore: false)
        }
        let presenter = SearchCardPresenter(split: split, results: results, options: .shared)
        let search = WindowSearch(model: model, results: results, presenter: presenter, describer: describer) { [weak self] text in
            self?.searchField.field.stringValue = text
            self?.openSearch(text, scope: .everywhere)
        }
        search.resize = NotificationCenter.default.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let search = self.search, search.isOpen else {
                    return
                }
                search.presenter.arrange(windowWidth: self.window?.frame.width ?? 0)
            }
        }
        self.search = search
        results.scopeChanged = { [weak self] choice in
            self?.searchField.choose(choice, name: self?.scopeName())
        }
        let field = searchField
        field.describer = describer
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
            self?.closeSearch()
        }
        nameSearchField(for: session)
    }

    /// Names the window's account in the field's placeholder: its server, or its full user ID when another signed-in
    /// account shares that server (3.6.1, DIR §4.3).
    func nameSearchField(for session: AccountSession) {
        let user = session.surface.account.userId
        let shared = openedSessions().contains { $0.surface.key != session.surface.key && $0.surface.account.userId.server == user.server }
        searchField.name(server: user.server.rawValue, user: shared ? user.rawValue : nil)
    }

    /// Opens the results card for `text` in `scope`, beside the conversation shown.
    func openSearch(_ text: String, scope: SearchScopeChoice) {
        guard let session, let search else {
            return
        }
        if !search.isOpen {
            search.before = session.shownRoom
            search.results.offerScope(scopeConversation(in: session))
            search.presenter.open(windowWidth: window?.frame.width ?? 0)
        } else {
            search.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
        }
        search.results.search(text, scope: scope)
    }

    /// Closes the results card; unless `restore` is false, the conversation shown when it opened shows again.
    func closeSearch(restore: Bool = true) {
        guard let search, search.isOpen else {
            return
        }
        search.presenter.close()
        guard restore, let session else {
            return
        }
        if let before = search.before {
            if session.shownRoom != before {
                session.show(before, anchor: .liveEnd, thread: .main)
            }
        } else if session.shownRoom != nil {
            session.showNoRoom()
        }
    }

    /// Whether Back returns to the results: below 980 pt a chosen result's conversation replaced them (DIR §4.4).
    var backReturnsToResults: Bool {
        search?.isOpen == true && search?.presenter.arrangement == .conversationOnly
    }

    /// Back below 980 pt: the results show again in place of the chosen result's conversation.
    func returnToResults() {
        search?.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
    }

    /// A result was chosen: its conversation shows beside the results.
    private func openSearchResult(_ destination: Destination) {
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

    /// The shown conversation's name as the scope writes it.
    func scopeName() -> String? {
        guard let session, let room = session.shownRoom else {
            return nil
        }
        return scopeName(of: room, in: session)
    }

    /// `room`'s name as the composer's placeholder writes it: "#name" for a room, the person's name for a direct
    /// conversation.
    private func scopeName(of room: RoomId, in session: AccountSession) -> String {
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
