internal import AppKit
internal import FabricAPI
internal import FabricComponents
internal import FabricCore
internal import FabricAccount
internal import FabricSync
internal import FabricPresentation
internal import FabricJSON
internal import FabricProtocol
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
package import FabricUI

/// A nil filter means the whole account. A space with no rooms or members has an empty filter.
nonisolated struct DirectoryMembership: Sendable {
    let joined: [RoomPreviewSummary]
    let joinedIDs: Set<RoomId>
    let rooms: Set<RoomId>?
    let members: Set<UserId>?

    init(joined: [RoomPreviewSummary] = [], rooms: Set<RoomId>? = nil, members: Set<UserId>? = nil) {
        self.joined = joined
        joinedIDs = Set(joined.map(\.id))
        self.rooms = rooms
        self.members = members
    }

    /// Read only the fields shown in Directories. A partial member list can raise its
    /// count from the server's hint, while a complete list is authoritative.
    nonisolated static func readRooms(in snapshot: borrowing ReadTransaction, locale: Locale) throws(StoreFailure) -> [RoomPreviewSummary] {
        try snapshot.query(listing, NoBindings()).map { row in
            let name = RoomListText.title(RoomTitle(row.name, locale: locale), locale: locale)
            return RoomPreviewSummary(
                id: row.id, name: UserText(name), topic: row.topic, alias: row.alias, joinedMembers: row.members,
                worldReadable: false, joinRule: row.rule)
        }
    }

    private nonisolated static let listing: some StoreQuery<NoBindings, ListedRoom> = SyncModule.query(
        """
        SELECT r.room_id, s.display_name, t.raw, a.raw, j.raw,
               MAX((SELECT COUNT(*) FROM room_member WHERE room_nid = m.room_nid AND membership = 1),
                   CASE WHEN m.member_coverage = 2 THEN 0 ELSE COALESCE(h.joined_count, 0) END)
        FROM room_meta m
        JOIN room_ref r ON r.room_nid = m.room_nid
        JOIN room_summary s ON s.room_nid = m.room_nid
        LEFT JOIN server_hint h ON h.room_nid = m.room_nid
        LEFT JOIN room_state topic ON topic.room_nid = m.room_nid AND topic.type = 'm.room.topic' AND topic.state_key = ''
        LEFT JOIN event t ON t.event_nid = topic.event_nid AND topic.validity = 1
        LEFT JOIN room_state alias ON alias.room_nid = m.room_nid AND alias.type = 'm.room.canonical_alias' AND alias.state_key = ''
        LEFT JOIN event a ON a.event_nid = alias.event_nid AND alias.validity = 1
        LEFT JOIN room_state rule ON rule.room_nid = m.room_nid AND rule.type = 'm.room.join_rules' AND rule.state_key = ''
        LEFT JOIN event j ON j.event_nid = rule.event_nid AND rule.validity = 1
        WHERE m.own_membership = 1 AND s.kind != 2 AND s.directness = 1
        """
    )

    /// The space filter includes displayed children, descendants and the members of
    /// the space itself. A noncanonical parent claim alone never exposes a room.
    private nonisolated static let scope: some StoreQuery<RoomNid, String> = SyncModule.query(
        """
        WITH children(id) AS (
            SELECT child_nid FROM space_edge WHERE parent_nid = ?1 AND origin IN (1, 2, 4)
            UNION SELECT room_nid FROM space_closure WHERE space_nid = ?1
        )
        SELECT r.room_id FROM children c JOIN room_ref r ON r.room_nid = c.id
        LEFT JOIN room_summary s ON s.room_nid = c.id WHERE s.kind IS NOT 2
        UNION
        SELECT u.user_id FROM room_member m
        JOIN room_meta meta ON meta.room_nid = m.room_nid
        JOIN user_ref u ON u.user_nid = m.user_nid
        WHERE m.membership = 1 AND m.room_nid IN (SELECT id FROM children UNION SELECT ?1)
        """
    )

    nonisolated static func scoped(
        to space: RoomId, joined: [RoomPreviewSummary], in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> DirectoryMembership {
        guard case .interned(let id) = try snapshot.lookup(space) else {
            return DirectoryMembership(rooms: [], members: [])
        }
        var rooms: Set<RoomId> = []
        var people: Set<UserId> = []
        for identifier in try snapshot.query(scope, id) {
            if let room = try? RoomId(identifier) { rooms.insert(room) }
            else if let user = try? UserId(identifier) { people.insert(user) }
        }
        return DirectoryMembership(joined: joined, rooms: rooms, members: people)
    }

    private nonisolated struct ListedRoom: SQLRowDecodable, Sendable {
        let id: RoomId
        let name: RoomDisplayName
        let topic: UserText?
        let alias: RoomAlias?
        let rule: JoinRule
        let members: Int64

        init(row: borrowing RowCursor) throws(StoreFailure) {
            guard let id = try? RoomId(try row.text(0)) else { throw row.failure(0, .outOfRange) }
            self.id = id
            name = try EncodedRoomDisplayName(bytes: row.blob(1)).decoded()
            topic = try Self.text(row, 2, "topic").map(UserText.init)
            alias = try Self.text(row, 3, "alias").flatMap { try? RoomAlias($0) }
            rule = try JoinRule(wireValue: Self.text(row, 4, "join_rule") ?? "invite")
            members = try row.int64(5)
        }

        private static func text(_ row: borrowing RowCursor, _ index: Int32, _ key: JSONKey) throws(StoreFailure) -> String? {
            guard let raw = try row.optionalBlob(index) else { return nil }
            guard let root = try? JSONDocument.parse(raw).root else { throw row.failure(index, .undecodableJSON) }
            return (try? root["content"]?[key]?.string()).flatMap { $0.isEmpty ? nil : $0 }
        }
    }
}

/// The editor and list belong to the account; only the page currently mounted belongs to the window.
struct RoomBrowserPresence {
    /// The account whose content the browser is covering.
    let session: AccountSession
    /// The keyboard target to restore when the browser closes.
    let previousFocus: WeakView?
    /// The previously focused copy of a conversation in the sidebar.
    let previousSection: SidebarSectionID?
    /// Whether closing a preview reopens the directory.
    let returnToDirectory: Bool
    /// The page that owns the next interaction, including while its first list is being read.
    let page: Page
    /// Only the mounted space follows live changes. The account keeps its model for the next visit.
    var spaceUpdates: ModelTasks?
    var waiting: ConversationTransitionCover?
    var coveredThread: ConversationTransitionCover?

    /// The types of page the conversation card can show while browsing rooms.
    enum Page {
        /// The account's people and public rooms (the Home list's Directories link, 3.4.3).
        case directory(DirectoriesPageController)
        /// A read-only look at an unjoined room.
        case preview(RoomPreviewPageController)
        /// A space's conversations (Browse Conversations, 3.16.3).
        case space(SpaceBrowserPageController)
        /// The threads the account took part in (the Home list's Threads link, 3.4.3).
        case threads(ThreadsPageController)
        /// The account's unsent drafts and sent messages (the Home list's Drafts & sent link, 3.4.3).
        case drafts(DraftsPageController)

        /// The sidebar links are history destinations. A preview can sit temporarily over one.
        var isDestination: Bool {
            switch self {
            case .directory, .threads, .drafts: true
            case .preview, .space: false
            }
        }

        var waitsForRows: Bool {
            switch self {
            case .threads, .drafts: true
            case .directory, .preview, .space: false
            }
        }
    }

    /// Whether the directory is the destination shown, which the Home list's Directories link marks.
    var fromDirectory: Bool {
        if case .directory = page { return true }
        return returnToDirectory
    }

    /// The Home list's link whose page this is, which the link marks as the current one while it shows.
    var link: SidebarLink? {
        if case .threads = page { return .threads }
        if case .drafts = page { return .draftsAndSent }
        return fromDirectory ? .directories : nil
    }
}

extension MainWindowController {
    /// The mounted directory, while it is the active page.
    package var directoryPage: DirectoriesPageController? {
        if case .directory(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted preview, while it is the active page.
    package var roomPreviewPage: RoomPreviewPageController? {
        if case .preview(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted space browser, while it is the active page.
    package var spaceBrowserPage: SpaceBrowserPageController? {
        if case .space(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted Threads page, while it is the active page.
    package var threadsPage: ThreadsPageController? {
        if case .threads(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// The mounted Drafts & sent page, while it is the active page.
    package var draftsPage: DraftsPageController? {
        if case .drafts(let page)? = roomBrowser?.page { return page }
        return nil
    }

    /// Shows the account's retained Directories page, on `tab` where one is given, else on the tab it showed last.
    func presentDirectory(tab: DirectoriesPageController.Tab? = nil, restoring place: DirectoryPagePlace? = nil) {
        guard let session, session.drawsInWindow else { return }
        if let place {
            let scope: RoomListFilter
            if let space = place.space, session.rail.displayed.contains(where: { $0.id == space }) {
                scope = .space(space)
            } else {
                scope = .all
            }
            if scope != session.listModel.filter { session.chooseScope(scope, restoringConversation: false) }
        }
        if let directoryPage {
            if let place { directoryPage.restore(place); return }
            if let tab { directoryPage.show(tab) }
            directoryPage.focus()
            return
        }
        let page = session.directoryPage ?? makeDirectoriesPage(in: session)
        session.directoryPage = page
        // A new page starts its own read in viewDidLoad. A cached one needs the current scope before it mounts.
        if page.isViewLoaded { page.refreshMembership() }
        if let tab { page.show(tab) }
        mountRoomBrowser(.directory(page), in: session, directoryPlace: place)
    }

    /// Both tabs must use the same room graph at the same store version.
    private nonisolated static func directoryMembership(
        space: RoomId?, readers: ReaderPool, locale: Locale
    ) async -> DirectoryMembership {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in
                let rooms = try DirectoryMembership.readRooms(in: snapshot, locale: locale)
                guard let space else { return DirectoryMembership(joined: rooms) }
                return try DirectoryMembership.scoped(to: space, joined: rooms, in: snapshot)
            }.value
        } catch {
            return space == nil ? DirectoryMembership() : DirectoryMembership(rooms: [], members: [])
        }
    }

    /// Reads the account's known people ahead of Directories' first open, so its People grid mounts filled; while the
    /// account has no rooms yet, it reads again as the room list changes, the first rooms bringing their members.
    func readKnownPeople(of session: AccountSession) {
        let read = knownPeople(of: session)
        tasks.spawn { [weak self, weak session] in
            guard let people = await read(""), let session, session.knownPeople == nil else { return }
            let rooms = withObservationTracking {
                session.listModel.content.items
            } onChange: { [weak self, weak session] in
                MainActor.assumeIsolated {
                    guard let self, let session, session.knownPeople == nil else { return }
                    self.readKnownPeople(of: session)
                }
            }
            if !people.isEmpty || !rooms.isEmpty {
                session.knownPeople = people
            }
        }
    }

    /// The account's known people whose names begin with the words, as People lists them; nil when unreadable.
    private func knownPeople(of session: AccountSession) -> (String) async -> [SearchPerson]? {
        let resolver = session.surface.searches.valueResolver
        let readers = session.surface.readers
        return { text in
            do throws(StoreFailure) {
                let known = try await resolver.people(beginning: text, limit: 200)
                guard !known.isEmpty, !Task.isCancelled else { return [] }
                return try await readers.read { snapshot throws(StoreFailure) in
                    let profiles = try StoredMemberNames.profiles(of: known.map(\.userID), in: snapshot)
                    return known.map { SearchPerson(user: $0.userID, name: $0.displayName, photo: profiles[$0.userID]?.photo.uri) }
                }.value
            } catch {
                return nil
            }
        }
    }

    /// The Directories page of `session`'s account, with the preview and new-room sheet where the account may have them.
    private func makeDirectoriesPage(in session: AccountSession) -> DirectoriesPageController {
        let surface = session.surface
        let account = surface.key
        let own = surface.account.userId
        let model = DirectoryModel(directory: surface.forms.rooms(access: session.capabilities.current.tokenAccess), capabilities: session.capabilities, time: parts.time)
        let people = searchPeople(of: session)
        let clock = OpenedClock.continuous(of: parts.time)
        let sources = DirectoriesPageController.Sources(
            own: own,
            ownPerson: { [weak session] in
                SearchPerson(user: own, name: session?.ownName?.revealForDisplay() ?? own.rawValue, photo: session?.ownPhoto)
            },
            knownPeople: knownPeople(of: session),
            seededPeople: { [weak session] in session?.knownPeople },
            directoryPeople: { text in await people.directory(matching: text) },
            space: { [weak session] in
                guard let session, case .space(let space) = session.listModel.filter else { return nil }
                return space
            },
            membership: { [readers = surface.readers, locale = parts.locale] space in
                await Self.directoryMembership(space: space, readers: readers, locale: locale)
            },
            presence: Self.memberPresence(in: session), photos: session.profilePhotos,
            sleep: { try await clock.sleep(for: $0) }, tasks: tasks)
        weak var page: DirectoriesPageController?
        let actions = DirectoriesPageController.Actions(
            openRoom: { [weak self] link in
                guard let self, let page, directoryPage === page else { return }
                openLink(link, of: account, keepingRoomBrowser: true)
            },
            previewRoom: mayPreview(in: session) ? { [weak self, weak session] room in
                guard let self, let session, let page, directoryPage === page else { return }
                presentRoomPreview(.room(room.id), via: [], in: session, listed: room)
            } : nil,
            openPerson: { [weak self, weak session] person in
                guard let self, let session, let page, directoryPage === page, self.session === session else { return }
                openDirectoryProfile(person, in: session)
            },
            createRoom: offered(.createRoom, in: session) ? { [weak self] in self?.perform(.newRoom) } : nil,
            createAccount: processParts.map(\.guestUpgrades).flatMap { upgrades in
                upgrades.isFilled ? { [weak self] in
                    self?.closeRoomBrowser(restoringFocus: true)
                    upgrades.present(for: account)
                } : nil
            },
            close: { [weak self] in self?.leaveRoomBrowserPage() })
        let made = DirectoriesPageController(model: model, sources: sources, actions: actions)
        page = made
        return made
    }

    /// Replaces the conversation card’s overlay while leaving the sidebar interactive.
    func mountRoomBrowser(_ page: RoomBrowserPresence.Page, in session: AccountSession, directoryPlace: DirectoryPagePlace? = nil) {
        guard self.session === session, session.drawsInWindow else { return }
        endListWait()
        let before = roomBrowser
        let sectionBefore = before?.previousSection ?? session.list.selectedSection
        let focusBefore = before?.previousFocus ?? (window?.firstResponder as? NSView).map(WeakView.init)
        if before == nil {
            _ = startNavigation()
            closeSearch()
            closeNewMessage(restoring: false)
            // Keep the thread and its writer while they are still visible.
            // Closing the inspector removes both from the current reading place.
            saveHistoryPlace()
            closeDetailsOrRightCard()
            if split.isRightCardShown {
                if page.waitsForRows, case .thread = inspector.content, !activitySourceShown, !threadCard.awaitsRoot {
                    // Make the draft available to the new list now, but keep
                    // the outgoing room at its reading width until the swap.
                    threadCard.composer?.keepDraftNow()
                } else {
                    closeRightCard()
                }
            }
            liftPaneCurtain()
            session.composing.releaseAll()
        }
        keepPagePlace()
        directoryPage?.leaveDirectory()
        let preview = roomPreviewPage?.model.state
        roomPreviewPage?.model.close()
        threadsPage?.threads.letGoOfReply()
        if let draftsPage { session.heldSent = draftsPage.leavePage() }
        let returnToDirectory = before?.fromDirectory == true && !page.isDestination
        roomBrowser = RoomBrowserPresence(
            session: session, previousFocus: focusBefore, previousSection: sectionBefore, returnToDirectory: returnToDirectory, page: page)
        session.list.select(nil)
        session.list.currentLink = roomBrowser?.link
        // The destination owns history and input immediately. Keep the entire outgoing
        // surface together until the list can replace it, including a full-width Activity feed.
        switch page {
        case .threads(let page):
            recordPage(.threads(page.threads.pagePlace))
            page.view.frame = conversationCard.view.bounds
            showPersonalList(page.threads, selection: page.threads.table.openingSelection)
            return
        case .drafts(let page):
            recordPage(.drafts(page.pagePlace))
            _ = page.view
            showPersonalList(page, selection: (page.tab == .sent ? page.sent : page.drafts).table.openingSelection)
            return
        default: break
        }
        pane.setConversationCover(true)
        conversationCard.overlayReach = .inPlaceOfHeader(0)
        switch page {
        case .directory(let page):
            recordPage(.directories(page.pagePlace))
            showPageSidebar()
            page.followMembership(in: session.surface.feed)
            conversationCard.slots.fill(.overlay, with: page)
            if let directoryPlace {
                page.restore(directoryPlace)
            } else if before?.returnToDirectory == true, case .showing(let shown) = preview {
                page.focus(returningTo: shown.summary.id)
            } else {
                page.focus()
            }
        case .preview(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .space(let page):
            let feed = session.surface.feed
            let changes = feed.subscribe([.spaceGraph])
            let watch = ModelTasks(taskActivity: feed.taskActivity)
            let clock = OpenedClock.continuous(of: parts.time)
            roomBrowser?.spaceUpdates = watch
            watch.spawn { [weak page] in
                for await _ in changes.wakeups {
                    guard !Task.isCancelled, let page else { return }
                    let space = page.model.space
                    guard changes.drain().contains(where: {
                        $0.changes.touches([.spaceGraph], in: space) || $0.changes.scopes(of: .spaceGraph).contains(.account)
                    }) else { continue }
                    page.linksChanged()
                    // Respond immediately to the first edit. Bulk additions arrive one child per
                    // event, so let the next wakeup drain a batch before asking the server again.
                    try? await clock.sleep(for: .milliseconds(160))
                }
            }
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .threads, .drafts: break
        }
        if before?.page.isDestination == true || page.isDestination { refreshShell() }
        else { refreshWindowTitle() }
    }

    private func showPersonalList(_ list: any TabContentWait, selection: OpeningSelection) {
        if split.isRightCardShown, case .thread = inspector.content {
            let shield = ConversationTransitionCover(frame: sideCard.view.bounds, backing: nil)
            roomBrowser?.coveredThread = shield
            threadCard.timeline.setAttention(.setAside)
            shield.cover(sideCard.view, in: window)
        }
        let card = conversationCard.view
        let cover = ConversationTransitionCover(frame: card.bounds, backing: nil)
        roomBrowser?.waiting = cover
        cover.cover(card, in: window)
        if let shield = roomBrowser?.coveredThread, window?.firstResponder === shield { window?.makeFirstResponder(cover) }
        (window as? ShellWindow)?.conversationCover = cover
        (window as? ShellWindow)?.openingList = selection
        guard list.showsNothingYet else { revealList(); return }
        pane.setConversationCover(true, keepingVisible: !pane.view.isHidden)
        list.mayShowSomething = { [weak self, weak list, weak cover] in
            guard let self, let list, let cover, roomBrowser?.waiting === cover, !list.showsNothingYet else { return }
            revealList()
        }
        // Threads has its own delayed loading cards. Bound the draft read too.
        guard draftsPage != nil else { return }
        let clock = OpenedClock.continuous(of: parts.time)
        tasks.spawn { [weak self, weak cover] in
            guard (try? await clock.sleep(for: MotionToken.loadingDelay.duration)) != nil,
                let self, let cover, roomBrowser?.waiting === cover else { return }
            revealList()
        }
    }

    /// Hold the outgoing view in place through a fast local read. It cannot receive
    /// clicks, Return or accessibility actions intended for the incoming page.
    private func endListWait() {
        guard let cover = roomBrowser?.waiting else { return }
        roomBrowser?.waiting = nil
        threadsPage?.threads.mayShowSomething = nil
        draftsPage?.mayShowSomething = nil
        (window as? ShellWindow)?.openingList = nil
        (window as? ShellWindow)?.conversationCover = nil
        if window?.firstResponder === cover { window?.makeFirstResponder(nil) }
        if let shield = roomBrowser?.coveredThread {
            roomBrowser?.coveredThread = nil
            shield.lift()
            if case .thread = inspector.content {
                releaseThreadForOtherContent()
                inspector.clear()
                focus.unregister(.rightCard)
                timeline.changingPane { split.showRightCard(false) }
            }
        }
        cover.lift()
    }

    private func revealList() {
        let takesFocus = roomBrowser?.waiting == nil || window?.firstResponder === roomBrowser?.waiting
            || (window as? ShellWindow)?.openingList != nil
        pane.setConversationCover(true)
        conversationCard.overlayReach = .inPlaceOfHeader(0)
        showPageSidebar()
        endListWait()
        if let threadsPage {
            conversationCard.slots.fill(.overlay, with: threadsPage)
            if takesFocus { threadsPage.focus() }
        } else if let draftsPage {
            conversationCard.slots.fill(.overlay, with: draftsPage)
            if takesFocus { draftsPage.focus() }
        }
        refreshShell()
    }

    /// Records the page once, including when navigating between account pages.
    private func recordPage(_ page: HistoryPage) {
        if let current = history.current, current.page?.link != page.link {
            history.visit(HistoryEntry(account: current.account, room: current.room, target: .page(page)))
        }
        refreshNavigation()
    }

    /// Leaving Activity uncovers the last conversation. It can only happen in
    /// the same turn that the new page takes over the card.
    private func showPageSidebar() {
        guard let session else { return }
        if session.listView.tab == .mentions {
            leaveActivityForConversation(in: session)
        } else if session.listView.tab == .directMessages || session.listView.showsUnreads {
            let fromDMs = session.listView.tab == .directMessages
            session.chooseView(.home, restoringConversation: false)
            if fromDMs { session.prepareRailList(.directMessages) }
        }
        session.list.revealCurrentLink()
    }

    /// An account page can be open even before the first conversation has a history entry.
    var visiblePagePlace: HistoryPage? {
        guard roomBrowser?.session === session else { return nil }
        if let directoryPage { return .directories(directoryPage.pagePlace) }
        if let threadsPage { return .threads(threadsPage.threads.pagePlace) }
        if let draftsPage { return .drafts(draftsPage.pagePlace) }
        return nil
    }

    func keepPagePlace() {
        if let page = visiblePagePlace { history.keepPage(page) }
    }

    func restoreSidebarPage(_ page: HistoryPage) {
        switch page {
        case .directories(let place): presentDirectory(restoring: place)
        case .threads(let place): presentThreadsPage(restoring: place)
        case .drafts(let place): presentDraftsPage(restoring: place)
        }
    }

    /// Escape and Back cancel a space's Join All question first, and return a result preview (or a space browser opened
    /// over the directory) to its directory. Closing the directory reveals the conversation.
    @discardableResult
    func leaveRoomBrowserPage() -> Bool {
        guard let roomBrowser else { return false }
        if roomBrowser.page.isDestination, history.current?.page != nil, history.canStep(.back) {
            step(.back)
            return true
        }
        if let space = spaceBrowserPage, space.question != nil {
            space.model.cancelJoinAll()
            return true
        }
        if directoryPage == nil, roomBrowser.returnToDirectory {
            presentDirectory()
        } else {
            closeRoomBrowser(restoringFocus: true)
            _ = startNavigation()
            dropLinkSheets()
        }
        return true
    }

    /// Unmounts the browser and reveals the conversation without reopening it.
    func closeRoomBrowser(restoringFocus: Bool = false) {
        guard let browser = roomBrowser else { return }
        endListWait()
        keepPagePlace()
        directoryPage?.leaveDirectory()
        roomPreviewPage?.model.close()
        threadsPage?.threads.letGoOfReply()
        if let draftsPage { browser.session.heldSent = draftsPage.leavePage() }
        roomBrowser = nil
        conversationCard.slots.clear(.overlay)
        conversationCard.overlayReach = .belowHeader
        pane.setConversationCover(false)
        browser.session.list.currentLink = nil
        if browser.page.isDestination { refreshShell() }
        else { refreshWindowTitle() }
        if browser.session.list.selectedRoom == nil {
            browser.session.list.select(browser.session.shownRoom ?? browser.session.keptSelection, in: browser.previousSection)
        }
        if restoringFocus {
            if let view = browser.previousFocus?.view, let window, let content = window.contentView,
               view.isDescendant(of: content), window.makeFirstResponder(view) {
                return
            }
            focus.focus(.roomList)
        }
    }
}
