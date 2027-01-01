internal import AppKit
internal import FabricAPI
internal import FabricAccount
internal import FabricComponents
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
    /// The account's results page.
    package var page: SearchResultsPageController {
        presenter.host.page
    }
    /// Where the results card sits in the split view.
    package let presenter: SearchCardPresenter
    /// Searches `text` everywhere and opens the results card.
    private let open: (String) -> Void
    /// What the content area showed when the results opened, which Escape shows again.
    var origin: SearchOrigin?
    /// Keep the reading order through a temporary search. The live reply
    /// still resigns and saves when the page leaves the window.
    var coveredThreads: ThreadsPageController?
    /// Where focus was before the field took it, which Escape gives it back to. It is kept while the results are open,
    /// so focus taken by the field again to refine the query (from the results list) is not where Escape returns.
    var returnFocus = SearchReturnFocus.none
    /// The results Back or Forward shows again while they are closed (3.6.3, 3.6.5).
    package internal(set) var parked: ParkedSearch?
    /// While results Back reopened after Return are open: what Forward makes the window's conversation again.
    package internal(set) var recommit: Destination?
    /// Whether a chosen result is being shown beside the results: such a preview is no visit of Back's history.
    var previewing = false
    /// Watches the index for this account until its search is torn down.
    fileprivate let indexChanges: ModelTasks
    /// Results that gave way to a navigation the person asked for (`searchGivesWay()`), parked again at the history
    /// entry that navigation lands on, so Back from there shows them; the person's next navigation drops it.
    var landing: ((HistoryEntry?) -> ParkedSearch)?
    var previewPreparation: ModelTask? {
        didSet { if previewPreparation == nil { page.openingPreview = nil } }
    }

    /// Search over an account's results page and window presentation.
    init(
        presenter: SearchCardPresenter, taskActivity: Activity, open: @escaping (String) -> Void
    ) {
        self.presenter = presenter
        indexChanges = ModelTasks(taskActivity: taskActivity)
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

    /// Keep edits and withdrawals out of the saved cards. Give an empty page one
    /// chance to pick up a first hit, without polling for it throughout a busy sync.
    fileprivate func prepareWhileAway(_ commits: [CommitRecord]) -> Bool {
        guard parked != nil, case .shown(let shown) = page.model.state else { return false }
        if shown.items.isEmpty {
            guard parked?.checkedEmpty == false else { return false }
            parked?.checkedEmpty = true
            return true
        }
        return commits.contains { commit in
            if !commit.changes.scopes(of: .redactions).isEmpty { return true }
            let updated = commit.changes.scopes(of: .relations)
            return !updated.isEmpty && shown.items.contains { item in
                switch item {
                case .message(let hit): updated.contains(.event(hit.record.room, hit.record.event))
                case .file(let hit): updated.contains(.event(hit.room, hit.event))
                case .conversation, .person: false
                }
            }
        }
    }
}

/// What the content area showed when the results opened (3.6.6): the account and its conversation, the timeline (main
/// or a thread) and where it was read, and whether a result has been opened since, which changed what shows.
struct SearchOrigin {
    /// The account searched.
    let account: AccountKey
    /// The place the reader left, including a reply or a scrolled Sent list.
    var page: HistoryPage?
    /// The conversation shown, if any.
    let room: RoomId?
    /// Its timeline: the main timeline or a thread's view.
    let thread: ThreadSelection
    /// The same reading place as Back, including the offset within a row.
    let place: ReadingPlace?
    /// A preview can scroll the original transcript without replacing its composer or subscriptions.
    weak var original: TimelineModel?
    /// Previewing another result can replace the editor without changing its saved note.
    var keepsDraftAside = false
    /// Whether a result was opened since, so the conversation shown is no longer the one above.
    var navigated = false

    /// A return to the original room within search can change the choice again.
    mutating func rememberDraftChoice(in composer: ComposerController?) {
        guard let room, thread == .main, let composer, composer.draftKey == TimelineKey(account: account, room: room, thread: thread) else { return }
        keepsDraftAside = composer.keepsDraftAside
    }
}

/// Results kept while they are closed, which Back or Forward shows again as they were (3.6.3, 3.6.5): Return on a result
/// parks them for Back, and Back from the open results parks them for Forward. The results card keeps its own state while
/// it is out of the window (the query's results, kind, sort and selected card); the parked record keeps what the window
/// needs to show them again: the field's query, where they opened from, focus, and the list's scroll.
package struct ParkedSearch {
    /// Which step shows them again.
    package let way: HistoryDirection
    /// The account searched.
    let account: AccountKey
    /// The history entry current when they were parked: another one (the user went elsewhere) makes them stale.
    var at: HistoryEntry?
    fileprivate var checkedEmpty = false
    /// The query as typed.
    package let query: String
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
    /// New Message can replace the editor while these results are away.
    case interruptedThread(HistoryEntry)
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
    /// Builds `session`'s search: the model over its message index, the results card and its place,
    /// and the field's sources and actions.
    ///
    /// The window's session is already the new account's when this runs, so the old account's results close without
    /// showing anything again, and the field forgets the old account's text and scope: nothing of the old account's
    /// search reaches the new one (its room, its history or its selection).
    func configureSearch(for session: AccountSession) {
        dropSearch()
        let surface = session.surface
        let locale = parts.locale
        let taskActivity = parts.time.activity
        let directory = StoreSearchPanelDirectory(
            readers: surface.readers, user: surface.account.userId, directory: surface.searches.directory, locale: locale
        ) { title in
            RoomListText.title(title, locale: locale)
        }
        let key = surface.key
        let page = makeSearchResultsPage(for: session, source: seamResultsSource(of: session))
        let presenter = SearchCardPresenter(split: split, results: page, options: parts.displayOptions)
        let search = WindowSearch(presenter: presenter, taskActivity: surface.feed.taskActivity) { [weak self] text in
            self?.searchField.show(text: text)
            self?.openSearch(text)
        }
        self.search = search
        let indexed = surface.feed.subscribe([.timeline, .decryption, .redactions, .relations, .searchCoverage])
        let clock = OpenedClock.continuous(of: parts.time)
        search.indexChanges.spawn { [weak search] in
            defer { indexed.cancel() }
            var nextRead = clock.now
            for await _ in indexed.wakeups {
                guard search != nil else { return }
                var commits = indexed.drain()
                guard !commits.isEmpty, search?.isOpen == true || search?.parked != nil else { continue }
                // The first page catches up with the writer itself. Read the first commit now.
                // Only group the following commits in a burst, including any received during the wait.
                if search?.isOpen == true, clock.now < nextRead {
                    do { try await clock.sleep(until: nextRead) } catch { return }
                    commits.append(contentsOf: indexed.drain())
                }
                guard let search, search.isOpen || search.parked != nil else { continue }
                var related: Set<EventId> = []
                for commit in commits {
                    for case .event(_, let id) in commit.changes.scopes(of: .relations) { related.insert(id) }
                }
                search.page.model.noteIndexChange(related: related)
                guard search.isOpen || search.prepareWhileAway(commits) else { continue }
                nextRead = clock.now.advanced(by: .milliseconds(120))
                await search.page.model.refreshIfReady()
            }
        }
        presenter.keepsConversation = { [weak self, weak session, weak search] in
            guard let self, let session, let search, self.session === session, self.search === search,
                let origin = search.origin, origin.account == session.surface.key, origin.page == nil, let room = session.shownRoom,
                (room == origin.room || origin.navigated), origin.thread == .main, timeline.model?.key.room == room,
                timeline.model?.key.thread == .main, header.selectedTab == .messages, !pane.showsTabContent,
                !paneCurtainShows, lockedSlots.state == .active, newMessage == nil, !activitySourceShown
            else { return false }
            // A message search replaces the sidebar. Keep the conversation the reader
            // has in view until they choose a match, including while refining a query.
            let scope = search.page.model.text.values(of: .in)
            return scope == [room.rawValue] || (scope.isEmpty && search.page.model.kind == .messages)
        }
        search.page.matchesChanged = { [weak self, weak search] in
            guard let self, let search, self.search === search else { return }
            let beside = search.isOpen && search.presenter.arrangement == .beside && search.presenter.keepsConversation()
            self.timeline.showFindMatches(from: beside ? search.page : nil)
        }
        presenter.arranged = { [weak self, weak presenter, weak search] in
            // Only mark the parent while its separate panel is actually beside it.
            if let self, let root = self.threadCard.content?.root {
                self.timeline.openThreadRoot = self.split.isRightCardShown ? root : nil
            }
            // Reading alongside a query must not mark newly exposed rows read.
            if let presenter, presenter.isOpen, presenter.arrangement == .beside {
                self?.publisher.showsSearchPreview = true
            }
            search?.page.matchesChanged()
            self?.followBesideClose()
        }
        let field = searchField
        field.avatars = session.avatars
        field.canMessage = { [weak session] _ in
            session?.capabilities.offers(.startDirectChat) ?? false
        }
        let links = surface.links
        field.directConversationExists = { user in
            if case .existing = await links.directChat(with: user) { true } else { false }
        }
        field.focusEntered = { [weak self] previous in
            guard let self else { return }
            if MediaViewer.showing(in: window) != nil {
                giveSearchTheWindowFromTheViewer()
                return
            }
            if let search = self.search, search.isOpen { search.page.closePopover() }
            let origin = dismissMessagePickers(restoringFocus: false)
            noteSearchFocus(from: origin ?? previous)
        }
        field.onTextEdit = { [weak self] in
            guard let search = self?.search, search.isOpen else { return }
            search.page.cancelPendingStep()
            search.page.closePopover()
        }
        field.driver.unreadableDateDraftChanged = { [weak self] unreadable in
            self?.search?.page.showUnreadableDateDraft(unreadable)
        }
        field.driver.resultsQuery = { [weak search] in
            guard let search, search.isOpen else { return nil }
            return search.page.model.text.text
        }
        field.onSubmit = { [weak self] text in
            self?.openSearch(text)
        }
        field.driver.enterResults = { [weak self] in
            guard let self, let search = self.search, search.isOpen, search.page.canEnterResults,
                self.window?.makeFirstResponder(search.page.document) == true
            else { return false }
            search.page.step(1)
            return true
        }
        field.onOpenConversation = { [weak self] conversation, following, resumeDraft in
            guard let self, let current = self.session, current.surface.key == key else { return }
            if conversation.mark == .space, conversation.membership == .joined {
                closeSearch()
                // Let the browser remember the editor that opened the switcher.
                restoreFocus()
                presentSpaceExplorer(of: conversation.room, titled: SearchWords.conversationName(conversation))
            } else if conversation.membership == .joined {
                closeSearch(restore: false)
                openPickedRoom(conversation.room, mark: conversation.mark, in: current, following: following, resumeDraft: resumeDraft)
            } else {
                closeSearch(restore: false)
                navigate(to: .room(key, .room(conversation.room), via: []))
            }
        }
        field.onOpenPage = { [weak self] page, moves, following in
            guard let self, let current = self.session, current.surface.key == key, current.drawsInWindow else { return }
            closeSearch()
            restoreFocus()
            switch page {
            case .threads:
                presentThreadsPage()
                if let table = threadsPage?.threads.table { table.openingSelection.move(moves, in: table, following: following) }
            case .directories:
                presentDirectory()
                directoryPage?.moveIntoResults(moves)
            case .drafts, .sent:
                presentDraftsPage(selecting: page == .sent ? .sent : .drafts)
                if let target = draftsPage {
                    let table = target.tab == .sent ? target.sent.table : target.drafts.table
                    table.openingSelection.move(moves, in: table, following: following)
                }
            }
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
        field.dismissResultsFacet = { [weak self] in
            guard let search = self?.search, search.isOpen else { return false }
            return search.page.dismissFacetByEscape()
        }
        field.onEscape = { [weak self] in
            guard let self else { return }
            guard let search = self.search, search.isOpen, self.session != nil else {
                escapeSearch()
                return
            }
            // B-70: Escape closes the results as Back does and keeps them, so Forward shows them again as they were.
            searchField.driver.remember(search.page.model.text.text)
            leaveSearch()
        }
        field.onOpenProfile = { [weak self] user in
            self?.showProfile(user, of: key, click: nil)
        }
        field.driver.feeds = panelFeeds(of: session, directory: directory)
        field.people = peopleLookup(of: session, taskActivity: taskActivity)
        nameSearchField(for: session)
    }

    /// The results page's source for `session`'s account: its message search through the seam, whichever engine the
    /// switch and the move let answer, and its directories for names, conversations and people.
    package func seamResultsSource(of session: AccountSession) -> SeamResultsSource {
        let surface = session.surface
        let locale = parts.locale
        let echo = parts.echoClock
        let now: @Sendable () -> Date = { TimeFormatter.date(of: echo.now()) }
        let resolver = surface.searches.valueResolver
        return SeamResultsSource(
            search: surface.messageSearch, resolver: resolver, people: searchPeople(of: session), readers: surface.readers,
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), locale: locale,
            title: { RoomListText.title($0, locale: locale) },
            dates: { QueryDateContext(now: now(), timeZone: .autoupdatingCurrent) })
    }

    /// The active account supplies the directory, history and clock for the suggestions panel.
    private func panelFeeds(of session: AccountSession, directory: StoreSearchPanelDirectory) -> SearchPanelFeeds {
        let surface = session.surface
        let key = surface.key
        var feeds = SearchPanelFeeds()
        feeds.directory = directory
        feeds.recents = recentSearches(of: key)
        let echo = parts.echoClock
        let resolver = surface.searches.valueResolver
        feeds.directConversation = { [links = surface.links] handle in
            // A short handle can name several people on different servers.
            // Reuse only the one-to-one chat this account already has open to them.
            guard case .person(let person) = await resolver.resolve(person: .localpart(String(handle.dropFirst()))),
                person.userID.rawValue.utf8.starts(with: (handle + ":").utf8),
                case .existing(let room) = await links.directChat(with: person.userID),
                let chat = await directory.conversations(of: [room]).first,
                chat.membership == .joined, chat.mark == .person(person.userID) else { return nil }
            return chat
        }
        feeds.resolveConversation = { value in
            let kind: ConversationValue = value.hasPrefix("#") ? .alias(value) : .name(value)
            guard case .conversations(let matches) = await resolver.resolve(conversation: kind), matches.count == 1 else { return nil }
            return await directory.conversations(of: matches.map(\.roomID)).first
        }
        feeds.abilities = {
            await surface.messageSearch.abilities(.account, visible: .everything)
        }
        feeds.now = { TimeFormatter.date(of: echo.now()) }
        feeds.recentRooms = { [weak self] in
            self?.histories[key]?.recent ?? []
        }
        feeds.keepMessage = { [weak self, weak session] room, words in
            guard let self, let session, self.session === session, session.ui.isLive else { return }
            let draft = ComposerController.FirstDraft.unaddressed(words)
            session.ui.spawn { [weak session, weak self] _ in
                guard let session, session.ui.isLive else { return }
                if let room, let keeper = self?.draftKeeper {
                    let target = TimelineKey(account: key, room: room, thread: .main)
                    if let opening = await keeper.opening(for: target), session.ui.isLive, room != session.shownRoom,
                       draft.keepIfEmpty(in: keeper, key: target, opening: opening, time: session.surface.time) { return }
                }
                self?.keepUnaddressed(draft, in: session)
            }
        }
        feeds.hasDraft = { [weak session] room in
            session?.draftCounts[TimelineKey(account: key, room: room, thread: .main)] != nil
        }
        feeds.startsMessage = { [weak self, weak session] room in
            guard let self, let session, self.session === session else { return false }
            return session.startsMessage(in: room.room, from: coversConversation ? nil : session.shownRoom, mark: room.mark)
        }
        feeds.prepareJump = { [weak session] room in
            session?.prepareConversationJump(to: room)
        }
        feeds.open = { [weak self, weak session] in
            self?.openPanelConversation(in: session)
        }
        feeds.conversation = { [weak self, weak session] room in
            guard let self, let session, self.session === session else { return nil }
            let result = self.panelConversation(of: room, in: session).conversation
            return result.hasKnownName ? result : nil
        }
        return feeds
    }

    /// The people the search field lists for `session`: its local people directory, and its homeserver's user directory
    /// unless the account may not ask it (a guest), asked once typing rests for 300 ms on the window's clock.
    private func peopleLookup(of session: AccountSession, taskActivity: Activity) -> SearchPeopleLookup {
        let clock = OpenedClock.continuous(of: parts.time)
        return SearchPeopleLookup(source: searchPeople(of: session), pause: Self.peoplePause, taskActivity: taskActivity) {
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

    /// Return may beat the speculative local read. Keep the outgoing conversation intact
    /// and route subsequent typing only to this account, room and editor.
    func openPickedRoom(
        _ room: RoomId, mark: SearchRoomMark? = nil, in session: AccountSession, at event: EventId? = nil,
        following text: String = "", resumeDraft: Bool = false, fromPage page: DraftsPageController? = nil,
        choice: ReturningComposer.Intent = .resume
    ) {
        guard let shell = window as? ShellWindow, session.drawsInWindow else { return }
        // A conversation covered by Drafts & sent or Activity isn't being
        // read. Only choosing a draft asks to continue the saved message.
        let previous = coversConversation ? nil : session.shownRoom
        let answering = !resumeDraft && session.startsMessage(in: room, from: previous, mark: mark)
        let anchor = event.map(TimelineAnchor.around) ?? (page == nil ? .liveEnd : session.openingAnchor(for: room))
        let tab = page?.tab
        let typing = keyboardList?.typingAfterReturn ?? []
        let ticket = startNavigation(keepingRoomBrowser: page != nil)
        let key = TimelineKey(account: session.surface.key, room: room, thread: .main)
        shell.makeFirstResponder(nil)
        let intent: ReturningComposer.Intent
        if case .draftCard = choice { intent = choice }
        else if page == nil { intent = .jump(following: text, answering: answering) }
        else { intent = answering ? .answer : choice }
        let input = ReturningComposer(navigation: ticket, draft: key, edit: timeline.returningEdit(for: key), intent: intent, typingAfterReturn: typing)
        shell.returningComposer = input
        let land: (PreparedTimelineOpening?) -> Void = { [weak self, weak session, weak shell, weak input, weak page] opening in
            guard let self, let session, let input, shell?.returningComposer === input,
                isLatestNavigation(ticket), self.session === session, session.drawsInWindow else { return }
            input.openEditor = nil
            if let tab, draftsPage !== page || page?.tab != tab {
                shell?.returningComposer = nil
                return
            }
            // Keep the feed over the previous room throughout the local read.
            leaveActivityForConversation(in: session)
            // A picked unread message can move the list beside its room.
            // Change widths only when that room is ready to appear.
            if event != nil, page == nil {
                session.revealResultOutsideDMs(room, keepingUnreads: true)
            } else if session.listView.showsUnreads {
                // A destination picked outside the queue belongs to the normal
                // sidebar. Keep Unreads only when following one of its rows.
                session.listView.showsUnreads = false
                followListScope()
            }
            let leavesDMs = session.listView.tab == .directMessages && (mark == .privateRoom || mark == .publicRoom)
            let record = event.map { NavigationRecord.event(key.account, room, $0) } ?? .room(key.account, room)
            if case .draftCard = choice { page?.rememberEditor(for: key) }
            show(room, of: key.account, anchor: anchor, thread: .main, record: record,
                 navigation: ticket, interactive: true, prepared: opening, revealingIn: leavesDMs ? .all : nil)
            if let event, timeline.model?.key == key { timeline.flashSearchResult(event, marks: []) }
            resumeHistoryTyping(ticket, in: pane.composer)
        }
        let ready = session.readyForJump(to: key, at: anchor)
        session.list.prepareJump(to: room)
        if ready { land(nil) }
        else {
            // Find or another jump can arrive before the first page. Commit
            // the chosen room before the search field takes the keyboard.
            input.openEditor = { land(nil) }
            tasks.spawn { [weak input] in
                let opening = await session.prepareHistoryReturn(to: room, at: anchor)
                guard input?.openEditor != nil else { return }
                land(opening)
            }
        }
    }

    /// The conversation `session` shows, as the panel's In This Conversation and ⌥⌘F write it.
    private func openPanelConversation(in session: AccountSession?) -> SearchOpenConversation? {
        guard !coversConversation, search?.origin?.page == nil, let session else { return nil }
        // Returning to a room with a thread can require both local pages.
        // Until they arrive the visible conversation belongs to the previous visit.
        if let stepping, stepping.account == session.surface.key, history.current == stepping {
            return SearchOpenConversation(panelConversation(of: stepping.room, in: session))
        }
        guard let room = session.selectedConversation else { return nil }
        return SearchOpenConversation(panelConversation(of: room, in: session))
    }

    /// `room` as the list shows it, with its ID for a selected filter.
    private func panelConversation(of room: RoomId, in session: AccountSession) -> SearchPanelConversation {
        let item = session.list.displayed.first { $0.id == room }
        // Find works in the current conversation even when a sidebar filter or
        // the first page of a long room list leaves it out. Use the header's facts.
        let shown = self.session === session && session.shownRoom == room && shownFacts?.room == room
            ? shownFacts : (item == nil ? session.preparedHeader(for: room) : nil)
        let title = item?.title ?? shown?.name.map { RoomTitle($0, locale: parts.locale) }
        let name = title.map { RoomListText.title($0, locale: parts.locale) } ?? L10n.searchUnnamedConversation()
        let mark: SearchRoomMark =
            switch item?.face ?? shown?.face {
            case .person(let person)?: .person(person)
            case .group(let lead, _)?: .group(lead)
            case .personNotKnown?: .personNotKnown
            case .room?, nil:
                if let item { item.directness != .direct && item.access == .closed ? .privateRoom : .publicRoom }
                else { shown?.header?.access == .publicRoom ? .publicRoom : .privateRoom }
            }
        let hasKnownName: Bool = switch title {
        case .none, .sentence(.unnamed): false
        default: true
        }
        var conversation = SearchConversation(
            room: room, name: name, mark: mark, line: .members(0), membership: .joined, encrypted: nil, photo: item?.personAvatar ?? shown?.faceProfile?.avatar, hasKnownName: hasKnownName)
        conversation.addressLabel = item?.addressLabel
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
    /// account (suggestions, recents and any read still on its way). Nothing of the
    /// account's search stays on screen or answers the field.
    func dropSearch() {
        search?.indexChanges.cancelAll()
        if search != nil {
            closeSearch(restore: false)
        }
        search = nil
        followBesideClose()
        searchNamings += 1
        searchField.clear()
        searchField.forgetAccount()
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
        let address = Self.accountAddress(of: key, among: signedInAccounts) ?? user.rawValue
        searchField.name(server: user.server.rawValue, user: SearchPlaceholderRule.sharesServer(user, among: held) ? address : nil)
        searchNamings += 1
        let naming = searchNamings
        let signedIn = signedInUsers
        tasks.spawn { [weak self] in
            let users = await signedIn()
            guard let users, let self, self.session?.surface.key == key, self.searchNamings == naming else {
                return
            }
            let shared = SearchPlaceholderRule.sharesServer(user, among: users)
            self.searchField.name(server: user.server.rawValue, user: shared ? address : nil)
        }
    }

    /// The registry changed (an account signed in or out): the placeholder names the account again.
    package func accountsChanged() {
        guard let session else {
            return
        }
        nameSearchField(for: session)
    }

    /// Opens the results page for `text`, using the conversation and other filters written into the query.
    func openSearch(_ text: String, showing kind: SearchResultKind? = nil) {
        let page = visiblePagePlace
        if search?.isOpen == false { search?.coveredThreads = threadsPage }
        closeRoomBrowser()
        guard let session, let search else {
            return
        }
        leaveResultEditor(search)
        search.page.closePopover()
        search.previewPreparation?.cancel()
        search.previewPreparation = nil
        search.recommit = nil
        if search.presenter.chosen { timeline.cancelMessageLanding() }
        search.page.startSearch(text, showing: kind, opening: !search.isOpen)
        if !search.isOpen {
            search.parked = nil
            search.landing = nil
            saveHistoryPlace()
            search.origin = SearchOrigin(account: session.surface.key, page: page, room: session.shownRoom, thread: session.shownThread ?? .main,
                                         place: timeline.readingPlace(), original: timeline.model)
            search.presenter.open(windowWidth: window?.frame.width ?? 0)
            shell.rail.litsChosenTab = false
        } else {
            search.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
        }
        searchField.showsResultsPrefix(true)
        refreshWindowTitle()
        refreshNavigation()
    }

    /// Escape in the field or the results: the results close, and the content area and focus are as they were before
    /// search opened (3.6.6). Escape on open results parks them first (the field's `onEscape`), so Forward shows them
    /// again.
    func escapeSearch() {
        let origin = search?.origin
        let covered = search?.coveredThreads
        search?.parked = nil
        search?.landing = nil
        closeSearch()
        if let origin, let page = origin.page, let session, origin.account == session.surface.key, lockedSlots.state == .active {
            if case .threads(let place) = page, let covered, session.drawsInWindow {
                covered.threads.showReplyDrafts(session.replyDrafts)
                mountRoomBrowser(.threads(covered), in: session)
                covered.threads.returningTo = place
                covered.threads.restorePage()
            } else {
                restoreSidebarPage(page)
            }
        } else {
            restoreFocus()
        }
        refreshNavigation()
    }

    /// Closes the results card; unless `restore` is false, what the content area showed when it opened shows again:
    /// the same conversation and timeline, read where it was. Nothing is shown again when no result was opened, so the
    /// cards keep their scroll and focus; nothing of another account is ever shown.
    func closeSearch(restore: Bool = true) {
        guard let search, search.isOpen else {
            return
        }
        if split.isRightCardShown, case .thread = inspector.content { leaveResultEditor(search) }
        // A thread opened from a result can reuse the inspector that was
        // hidden under search. Resume the saved visit if its view is gone.
        if restore, search.presenter.rightCardWasShown, inspector.content == .empty,
            let entry = history.current, entry.threadPlace != nil, entry.room == search.origin?.room {
            search.returnFocus = .interruptedThread(entry)
        }
        search.previewPreparation?.cancel()
        search.previewPreparation = nil
        search.page.cancelPendingStep()
        searchField.showsResultsPrefix(false)
        search.presenter.close(restoringRightCard: inspector.content != .empty)
        shell.rail.litsChosenTab = true
        search.page.showUnreadableDateDraft(false)
        search.recommit = nil
        publisher.showsSearchPreview = false
        search.origin?.rememberDraftChoice(in: pane.composer)
        let origin = search.origin
        search.origin = nil
        search.coveredThreads = nil
        defer {
            refreshWindowTitle()
            refreshNavigation()
        }
        guard restore, let session, let origin, origin.account == session.surface.key, origin.navigated else {
            // Accepting a preview can keep the same shown room, without
            // another room-change callback to retire the old side card.
            if !restore {
                closeDetailsOfAnotherConversation()
                closeThreadOutsideShownRoom()
            }
            return
        }
        if let room = origin.room {
            let place = origin.place
            if let place, let original = origin.original, timeline.model === original, session.shownRoom == room,
                timeline.restoreAfterPreview(place) {
                return
            }
            let anchor = place?.pinned == false ? place?.event.map(TimelineAnchor.around) : nil
            // Removing a preview uncovers an existing visit. Inserting a new
            // room visit here would put it between the page and its Back step.
            session.show(room, anchor: anchor ?? .liveEnd, thread: origin.thread, interactive: true, resuming: place, recordingVisit: false)
            if origin.keepsDraftAside { pane.composer?.prepareForReply() }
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
            break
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
        case .interruptedThread(let entry):
            guard entry.account == session?.surface.key, entry.room == room, history.current?.room == room,
                entry.threadPlace != nil else { break }
            window.makeFirstResponder(nil)
            showHistoryEntry(entry, direction: .back, resumingInput: true)
            return
        case .view(let view):
            if let view = view.view, let content = window.contentView, view.isDescendant(of: content),
                !view.isHiddenOrHasHiddenAncestor
            {
                window.makeFirstResponder(view)
            }
        }
        // On a restored window the search field may be the first editor used.
        // A view from before a result preview may also have gone away. Never
        // leave the next keystroke in the dismissed search field.
        guard focus.hasKeyboard(.searchField) else { return }
        if let room, focus.focus(.mainComposer(room)) == .focused { return }
        if focus.focus(.roomList) == .notRegistered { window.makeFirstResponder(nil) }
    }

    /// The search field took the keyboard while the media viewer showed (a click into it): search never stacks over the
    /// viewer, so the viewer closes, as it does for ⌘F, and the field takes the keyboard back from the conversation the
    /// viewer hands it to (B-120). One Escape then closes only the suggestions.
    private func giveSearchTheWindowFromTheViewer() {
        tasks.onNextTurn { [weak self] in
            guard let self, let window = self.window, MediaViewer.showing(in: window) != nil else {
                return
            }
            self.closeViewer()
            window.makeFirstResponder(self.searchField.field)
            self.searchField.noteFocus()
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

    /// Whether Back returns to the results: below 980 pt a chosen result's conversation replaced them (DIR §4.4).
    var backReturnsToResults: Bool {
        guard let search, search.isOpen else {
            return false
        }
        return search.presenter.arrangement == .conversationOnly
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

    /// Jump to Latest leaves an explicit message landing. Back first recovers the passage
    /// and can then reopen the same results, even though the landing now has a viewport.
    func keepSearchLanding(beforeLeaving key: TimelineKey) {
        guard key.thread == .main, search?.isOpen != true, let current = history.current,
            current.account == key.account, current.room == key.room, case .message = current.target else { return }
        saveHistoryPlace()
        history.visit(HistoryEntry(account: key.account, room: key.room))
        refreshNavigation()
    }

    /// Updating the viewport doesn't change the visit between which two search
    /// steps were parked. Keep Forward working after a further step back.
    func saveHistoryPlace() {
        let current = history.current
        history.keepPlace(readingPlaces())
        if search?.parked?.at == current { search?.parked?.at = history.current }
    }

    /// The toolbar's Back and Forward follow what the commands would do now, search's steps included.
    func refreshNavigation() {
        toolbar.history(ToolbarNavigation(back: canPerform(.back) ? .enabled : .disabled, forward: canPerform(.forward) ? .enabled : .disabled))
    }

    /// Records that the window shows `entry`, unless it shows beside the results as a chosen result's preview; the entry
    /// it leaves keeps `leaving`, where the person was reading it, which Back returns to. Results that gave way to the
    /// navigation showing it are parked at it, for Back.
    func visit(_ destination: HistoryEntry, leaving: LeftPlaces = LeftPlaces(main: nil)) {
        guard search?.previewing != true else {
            return
        }
        if let search, !search.isOpen, searchField.focused, session?.shownRoom == destination.room {
            let writer: NSTextView? = if case .composer = search.returnFocus { pane.composer?.textView } else { nil }
            searchField.conversationChanged(resuming: writer)
        }
        var entry = destination
        if activitySourceShown, let id = activityInbox?.opened, session?.surface.key == entry.account,
            session?.listView.tab == .mentions {
            entry.activity = .source(id, activityReplySource)
        }
        if newMessage == nil, let session, session.surface.key == entry.account {
            let scope = stepping?.room == entry.room ? stepping?.sidebar : entry.sidebar
            session.revealVisit(entry.room, leaving: leaving.main?.timeline.room, returningTo: scope)
            if entry.sidebar == nil { entry.sidebar = session.readingSidebar }
        }
        if let step = stepping, step.account == entry.account, step.room == entry.room {
            // A glance leaves the stored draft untouched. Restore the empty field even
            // when the keyboard went to the list or a reply in the thread beside it.
            if step.keepsDraftAside { pane.composer?.prepareForReply() }
            if let offset = step.sidebarOffset, let session, session.surface.key == step.account, session.readingSidebar == step.sidebar {
                session.list.restoreReadingOffset(offset, of: step.room)
            }
            stepping = nil
            return
        }
        stepping = nil
        if histories[entry.account]?.current?.shows(entry) != true {
            histories[entry.account, default: NavigationHistory()].keepPlace(leaving)
        }
        histories[entry.account, default: NavigationHistory()].visit(entry)
        noteRecentItem(entry.room)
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
    /// says; Back from where it lands shows the results again as they were (the field's query, the tab, the
    /// list's scroll; the results page keeps its own filters, kind and sort while it is out of the window). A result previewed
    /// beside them is no such navigation (`previewing`), and committing a result closes the page first.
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

    /// Search and Activity share the conversation header and its close control.
    func followBesideClose() {
        if let search, search.isOpen {
            header.showsClose = search.presenter.arrangement == .beside
        } else {
            header.showsClose = activitySourceShown || showsDirectMessagesPage
        }
    }

    /// Whether a conversation shows on the DMs page, whose header Slack ends with a close button.
    var showsDirectMessagesPage: Bool {
        session?.listView.tab == .directMessages && session?.shownRoom != nil
    }

    /// Returns to the feed that opened this conversation, or closes the DMs page's conversation.
    func closeBesideCard() {
        guard let search, search.isOpen else {
            if !activitySourceShown, showsDirectMessagesPage, let session, let room = session.shownRoom {
                // The closed editor no longer owns keystrokes, even if
                // its draft is still being restored.
                supersedePendingNavigation()
                session.browseDirectMessages(at: room)
                followBesideClose()
                return
            }
            _ = returnFromActivityDetail()
            return
        }
        leaveResultEditor(search)
        search.previewPreparation?.cancel()
        search.previewPreparation = nil
        search.presenter.closeBeside(windowWidth: window?.frame.width ?? 0)
        window?.makeFirstResponder(search.page.document)
        refreshNavigation()
    }

    /// Back below 980 pt: the results show again in place of the chosen result's conversation, and choosing it again
    /// opens it again.
    func returnToResults() {
        guard let search, search.isOpen else {
            return
        }
        leaveResultEditor(search)
        search.previewPreparation?.cancel()
        search.previewPreparation = nil
        search.presenter.chose(false, windowWidth: window?.frame.width ?? 0)
        window?.makeFirstResponder(search.page.document)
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
            if roomBrowser == nil { restoreFocus() }
        } else {
            escapeSearch()
        }
        search.parked = parked(history.current)
        refreshNavigation()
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
        let query = search.page.model.text.text
        search.origin?.rememberDraftChoice(in: pane.composer)
        let origin = search.origin
        let focus = search.returnFocus
        let shown = chosenShown ?? search.presenter.chosen
        let scroll = search.page.scrollOffset
        return { at in
            ParkedSearch(
                way: way, account: account, at: at, query: query, origin: origin, returnFocus: focus,
                chosenShown: shown, scroll: scroll, committed: committed)
        }
    }

    /// Shows parked results again as they were: the field's query, the tab, the chosen result (beside them
    /// when the window is wide enough, else the results alone, as Back below 980 pt shows them), the scroll and focus in
    /// the list. Escape then shows what the content area showed before search first opened.
    private func reopenSearch(_ parked: ParkedSearch) {
        guard let search else {
            return
        }
        search.parked = nil
        search.origin = parked.origin
        if let page = visiblePagePlace {
            search.origin?.page = page
            search.coveredThreads = threadsPage
            closeRoomBrowser()
        }
        search.returnFocus = parked.returnFocus
        searchField.show(text: parked.query)
        searchField.showsResultsPrefix(true)
        let width = window?.frame.width ?? 0
        search.presenter.open(windowWidth: width)
        refreshWindowTitle()
        shell.rail.litsChosenTab = false
        let wide = width >= SearchLayout.stackBelow
        search.recommit = parked.committed
        if wide, parked.chosenShown {
            switch (parked.way, parked.committed) {
            case (.back, .event(_, _, let event, .thread(let root))) where event != root:
                // The conversation underneath is the parent room. Its editor
                // would address the room instead of the selected reply.
                search.page.reopenChosen()
            case (.back, _): search.presenter.chose(true, windowWidth: width)
            case (.forward, _): search.page.reopenChosen()
            }
        }
        search.page.view.layoutSubtreeIfNeeded()
        search.page.scrollOffset = parked.scroll
        window?.makeFirstResponder(search.page.document)
        search.page.refreshOnReturn()
    }

    /// A thread opened from the preview belongs to that result alone. A thread
    /// covered when search began is already hidden and stays intact for Escape.
    /// Move focus before the next local read, even for a hit in the same room.
    private func leaveResultEditor(_ search: WindowSearch) {
        guard search.isOpen else { return }
        switch focusedRegion {
        case .composer, .conversation, .rightCard: window?.makeFirstResponder(search.page.document)
        default: break
        }
        if split.isRightCardShown, case .thread = inspector.content {
            closeThread(returningToActivity: false)
        } else {
            cancelThreadOpening()
        }
    }

    /// A result was chosen: its conversation shows beside the results, which is no visit of Back's history, and no
    /// choice of the list pane: its selected row and the selection kept for the next launch stay the conversation's
    /// search started from until Return makes the result the window's conversation (3.6.5, 3.6.6). It is a preview
    /// until then: nothing another person sees follows from it (`AttentionPublisher.showsSearchPreview`).
    func openSearchResult(_ destination: Destination, marks: [String]? = nil) {
        guard let search else {
            return
        }
        leaveResultEditor(search)
        search.previewPreparation?.cancel()
        guard case .event(let account, let room, let event, let thread) = destination, let session, session.surface.key == account else {
            search.previewPreparation = nil
            presentSearchResult(destination, marks: marks, prepared: nil)
            return
        }
        if case .thread = thread, let model = threadCard.timeline.model,
           model.key == TimelineKey(account: account, room: room, thread: thread),
           let page = model.threadPreview(at: event) {
            search.previewPreparation = nil
            presentSearchResult(destination, marks: marks, prepared: page)
            return
        }
        // Show the press while preparing a preview. Return can use the same task
        // slot to open an already visible thread without dimming its selection.
        search.page.openingPreview = event
        search.previewPreparation = tasks.spawnCancellable { [weak self, weak search, weak session] in
            guard !Task.isCancelled else { return }
            // A distant hit can already have a row and height in this room,
            // while the words around it have never been drawn at preview width.
            if thread == .main, session?.shownRoom == room, search?.presenter.arrangement == .beside {
                await self?.timeline.prepareLanding(at: event)
                guard !Task.isCancelled, let self, self.search === search, self.session === session else { return }
                if self.previewInPlace(event, in: room, marks: marks) { return }
            }
            let prepared = await session?.prepareOpening(of: room, at: .around(event), thread: thread, showsHeader: true)
            guard !Task.isCancelled, let self, let search, self.search === search, search.isOpen,
                  self.session === session, self.lockedSlots.state == .active else { return }
            search.previewPreparation = nil
            self.presentSearchResult(destination, marks: marks, prepared: prepared)
        }
    }

    /// Recheck the visible transcript after typesetting. A tab, the width or the page of rows may have changed.
    private func previewInPlace(_ event: EventId, in room: RoomId, marks: [String]?) -> Bool {
        guard let search, let session, publisher.showsSearchPreview, search.isOpen, search.presenter.arrangement == .beside,
              lockedSlots.state == .active, isSignedIn(session.surface.key), header.selectedTab == .messages,
              !paneCurtainShows, session.previewLoaded(event, in: room) else { return false }
        search.previewPreparation = nil
        supersedePendingNavigation()
        if !search.presenter.chosen {
            search.origin?.navigated = true
            search.presenter.chose(true, windowWidth: window?.frame.width ?? 0)
            refreshNavigation()
        }
        statistics.navigations += 1
        parts.recording.record(.navigated(.event(session.surface.key, room, event)))
        timeline.flashSearchResult(event, marks: marks ?? search.marks(of: event))
        return true
    }

    private func presentSearchResult(_ destination: Destination, marks: [String]?, prepared: PreparedTimelineOpening?) {
        guard let search else { return }
        search.origin?.rememberDraftChoice(in: pane.composer)
        search.origin?.navigated = true
        search.previewing = true
        // A preview until Return or a double click opens it for real: no read receipt, read marker or typing notice.
        publisher.showsSearchPreview = true
        session?.showsPreview = true
        showPreview(destination, prepared: prepared)
        session?.showsPreview = false
        search.previewing = false
        // The conversation shown again replaced the view that had the keyboard (its composer): the results keep it, so
        // the arrows go on through them and Escape leaves search for the place it started from (rule 5, B-70).
        if let window, window.firstResponder === window || window.firstResponder == nil {
            window.makeFirstResponder(search.page.document)
        }
        search.presenter.chose(true, windowWidth: window?.frame.width ?? 0)
        if case .event(_, _, let event, _) = destination {
            timeline.flashSearchResult(event, marks: marks ?? search.marks(of: event))
        }
        if prepared != nil, timeline.displayed.isEmpty, let model = timeline.model, case .loaded = model.content {
            conversationCard.view.layoutSubtreeIfNeeded()
            timeline.drawNow()
        }
        refreshNavigation()
    }

    /// The same result should open the same editor whether previewed first or opened directly.
    private func startsSearchReply(in room: RoomId, session: AccountSession) -> Bool {
        if let origin = search?.origin, origin.room == room { return origin.keepsDraftAside }
        return session.startsMessage(in: room, from: nil)
    }

    /// A reply preview occupies the conversation pane while the results are open.
    private func showPreview(_ destination: Destination, prepared: PreparedTimelineOpening?) {
        guard case .event(let account, let room, let event, let thread) = destination else {
            navigate(to: destination)
            return
        }
        statistics.navigations += 1
        show(room, of: account, anchor: .around(event), thread: thread, record: .event(account, room, event), interactive: true, prepared: prepared)
        // The preview can become the editor with no further room change.
        // Compare with the conversation under search, not the last preview.
        if thread == .main, let session, session.surface.key == account, startsSearchReply(in: room, session: session),
           pane.composer?.draftKey == TimelineKey(account: account, room: room, thread: .main) {
            pane.composer?.prepareForReply()
        }
    }

    /// Keep results on screen while reading the local page. A thread needs both
    /// its parent and replies. The count opens the latest replies, a hit within
    /// the thread opens at the actual match. Back returns to the same result.
    func commitSearchResult(_ destination: Destination) {
        guard let search, let session else { return }
        leaveResultEditor(search)
        func commit(_ open: () -> Void) {
            let parked = park(search, way: .back, committed: destination, account: session.surface.key)
            searchField.clear()
            closeSearch(restore: false)
            if let room = Self.room(of: destination) { session.revealResultOutsideDMs(room) }
            leaveActivityForConversation(in: session)
            threadCard.timeline.cancelMessageLanding()
            open()
            search.parked = parked(history.current)
            refreshNavigation()
        }
        guard case .event(let account, let room, let event, let thread) = destination,
              account == session.surface.key, search.isOpen, let shell = window as? ShellWindow else {
            commit { navigate(to: destination) }
            return
        }
        // Take the words from the chosen card before closing search or changing
        // the query. A fast Return need not have opened a preview first.
        let marks = search.marks(of: event)
        if thread == .main, search.presenter.chosen, publisher.showsSearchPreview, timeline.searchJump?.event == event,
            session.shownRoom == room, header.selectedTab == .messages, !paneCurtainShows,
            lockedSlots.state == .active, isSignedIn(account) {
            commit {
                let ticket = startNavigation()
                statistics.navigations += 1
                if session.acceptPreview(event, in: room) {
                    parts.recording.record(.navigated(.event(account, room, event)))
                } else {
                    show(room, of: account, anchor: .around(event), thread: .main, record: .event(account, room, event),
                         navigation: ticket, interactive: true)
                }
                timeline.flashSearchResult(event, marks: marks)
            }
            return
        }
        search.previewPreparation?.cancel()
        supersedePendingNavigation()
        let ticket = navigationTicket
        let draft = TimelineKey(account: account, room: room, thread: thread)
        let editor = thread == .main ? timeline : threadCard.timeline
        search.origin?.rememberDraftChoice(in: pane.composer)
        let answering = thread == .main && startsSearchReply(in: room, session: session)
        let pending = ReturningComposer(navigation: ticket, draft: draft, reply: pane.composer?.textView, edit: editor.returningEdit(for: draft),
                                        intent: answering ? .answer : .resume)
        shell.makeFirstResponder(search.page.document)
        shell.returningComposer = pending
        search.previewPreparation = tasks.spawnCancellable {
            let parent: PreparedTimelineOpening?
            var replies: PreparedTimelineOpening?
            let anchor: TimelineAnchor
            switch thread {
            case .main:
                anchor = .around(event)
                parent = await session.prepareOpening(of: room, at: anchor, speculative: true)
            case .thread(let root):
                anchor = .around(root)
                (parent, replies) = await Self.threadOpenings(
                    in: session, room: room, root: root, parent: anchor, replies: root == event ? .liveEnd : .around(event))
            }
            guard !Task.isCancelled, self.isCurrentNavigation(ticket), self.session === session, session.drawsInWindow,
                  self.search === search, search.isOpen, self.lockedSlots.state == .active, self.isSignedIn(account),
                  shell.returningComposer === pending else {
                if shell.returningComposer === pending { shell.returningComposer = nil }
                return
            }
            search.previewPreparation = nil
            commit {
                self.statistics.navigations += 1
                self.show(room, of: account, anchor: anchor, thread: .main, record: .event(account, room, event),
                          navigation: ticket, interactive: true, prepared: parent)
                if case .thread(let root) = thread {
                    let jump = root == event ? nil : ThreadCardJump(event: event, landing: .flash, focusConversation: true, marks: marks)
                    let key = TimelineKey(account: account, room: room, thread: .main)
                    self.openThread(root, in: key, jump: jump, navigation: ticket, openings: (parent, replies))
                    if root == event { self.timeline.flashSearchResult(event, marks: marks) }
                } else {
                    self.timeline.flashSearchResult(event, marks: marks)
                    self.resumeHistoryTyping(ticket, in: self.pane.composer)
                }
            }
        }
    }

    /// Find in Conversation: the field scoped to the shown conversation, focused.
    package func findInConversation() {
        guard session?.selectedConversation != nil else {
            return
        }
        searchField.findInConversation()
    }

    /// Scopes the search field to `room` of `session`, as ⌘F scopes it to the open conversation.
    func search(in room: RoomId, of session: AccountSession) {
        guard session === self.session else {
            return
        }
        searchField.find(in: SearchOpenConversation(panelConversation(of: room, in: session)))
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
