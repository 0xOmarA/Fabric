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
    /// The only browser controller mounted in the card.
    let page: Page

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

        /// Whether the page is a destination of its own, which Escape does not leave and Back never returns to a directory from.
        var isDestination: Bool {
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
    func presentDirectory(tab: DirectoriesPageController.Tab? = nil) {
        guard let session, session.drawsInWindow else { return }
        if let directoryPage {
            if let tab { directoryPage.show(tab) }
            directoryPage.focus()
            return
        }
        let page = session.directoryPage ?? makeDirectoriesPage(in: session)
        session.directoryPage = page
        // A new page starts its own read in viewDidLoad. A cached one needs the current scope before it mounts.
        if page.isViewLoaded { page.refreshMembership() }
        if let tab { page.show(tab) }
        mountRoomBrowser(.directory(page), in: session)
    }

    /// Every joined room but one-to-one conversations and spaces, as Rooms lists them; nil when the store is unreadable.
    nonisolated static func joinedDirectoryRooms(of user: UserId, readers: ReaderPool, locale: Locale) async -> [PublicRoomSummary]? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> [PublicRoomSummary] in
                let facts = RoomFacts(account: user)
                var rooms: [PublicRoomSummary] = []
                for room in try ConversationMenuReads.joinedRooms(in: snapshot) {
                    guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot), summary.kind != .space,
                        summary.directness != .direct
                    else { continue }
                    let name = RoomListText.title(RoomTitle(summary.displayName, locale: locale), locale: locale)
                    rooms.append(PublicRoomSummary(
                        id: room, name: UserText(name), topic: try stateText("m.room.topic", "topic", of: room, facts: facts, in: snapshot).map { UserText($0) },
                        alias: try stateText("m.room.canonical_alias", "alias", of: room, facts: facts, in: snapshot).flatMap { try? RoomAlias($0) },
                        memberCount: try ConversationMenuReads.joinedCount(of: room, in: snapshot), worldReadable: false,
                        joinRule: JoinRule(wireValue: try stateText("m.room.join_rules", "join_rule", of: room, facts: facts, in: snapshot) ?? "invite")))
                }
                return rooms
            }.value
        } catch {
            return nil
        }
    }

    /// The rooms of `space` at every depth, as its sidebar sections list them, its subspaces left out as Slack's Browse
    /// lists channels alone; empty when the store is unreadable.
    nonisolated static func rooms(of space: RoomId, readers: ReaderPool) async -> Set<RoomId> {
        let read = try? await readers.read { snapshot throws(StoreFailure) -> Set<RoomId> in
            let all = Set(try SpaceChildren.ordered(of: space, in: snapshot)).union(try SpaceChildren.descendants(of: space, in: snapshot))
            return try all.filter { room throws(StoreFailure) in
                guard case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) else { return true }
                return summary.kind != .space
            }
        }.value
        return read ?? []
    }

    /// The people joined to `space` or to any room or subspace under it, as Slack's People lists a workspace's members;
    /// empty when the store is unreadable.
    nonisolated static func members(of space: RoomId, account: UserId, readers: ReaderPool) async -> Set<UserId> {
        let read = try? await readers.read { snapshot throws(StoreFailure) -> Set<UserId> in
            let rooms = Set(try SpaceChildren.ordered(of: space, in: snapshot)).union(try SpaceChildren.descendants(of: space, in: snapshot))
            let facts = RoomFacts(account: account)
            var joined: Set<UserId> = []
            for room in rooms.union([space]) {
                joined.formUnion(try facts.members(of: room, in: snapshot).members.lazy.filter { $0.membership == .join }.map(\.user))
            }
            return joined
        }.value
        return read ?? []
    }

    /// The non-empty string at `key` of `room`'s current `type` state.
    private nonisolated static func stateText(
        _ type: String, _ key: JSONKey, of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> String? {
        guard case .content(let content) = try facts.state(type, of: room, in: snapshot) else { return nil }
        return (try? content[key]?.string()).flatMap { $0.isEmpty ? nil : $0 }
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
        let echo = parts.echoClock
        let resolver = session.surface.searches.valueResolver(use: NoSearchUse(), visibility: .everyConversation, now: { TimeFormatter.date(of: echo.now()) })
        let readers = session.surface.readers
        return { text in
            do throws(StoreFailure) {
                let known = try await resolver.people(beginning: text, limit: 200)
                guard !known.isEmpty else { return [] }
                return try await readers.read { snapshot throws(StoreFailure) in
                    var people: [SearchPerson] = []
                    for person in known {
                        let profile = try StoredMemberNames.profile(of: person.userID, preferring: nil, in: snapshot)
                        people.append(SearchPerson(user: person.userID, name: person.displayName, photo: profile.photo.uri))
                    }
                    return people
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
            joinedRooms: { [readers = surface.readers, locale = parts.locale] in
                await Self.joinedDirectoryRooms(of: own, readers: readers, locale: locale) ?? []
            },
            presence: Self.memberPresence(in: session), photos: session.profilePhotos,
            sleep: { try await clock.sleep(for: $0) }, tasks: tasks, bannerClosed: parts.preferences.roomsBannerDismissed,
            space: { [weak session] in
                guard let session, case .space(let space) = session.listModel.filter else { return nil }
                return space
            },
            spaceRooms: { [readers = surface.readers] in await Self.rooms(of: $0, readers: readers) },
            spaceMembers: { [readers = surface.readers] in await Self.members(of: $0, account: own, readers: readers) })
        weak var page: DirectoriesPageController?
        let actions = DirectoriesPageController.Actions(
            openRoom: { [weak self] link in
                guard let self, let page, directoryPage === page else { return }
                openLink(link, of: account, keepingRoomBrowser: true)
            },
            previewRoom: mayPreview(in: session) ? { [weak self, weak session] room in
                guard let self, let session, let page, directoryPage === page else { return }
                let via = page.model.state.query?.server.map { [$0] } ?? []
                presentRoomPreview(.room(room.id), via: via, in: session, listed: room)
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
            close: { [weak self] in self?.leaveRoomBrowserPage() },
            closeBanner: { [weak self] in self?.parts.preferences.roomsBannerDismissed = true })
        let made = DirectoriesPageController(model: model, sources: sources, actions: actions)
        page = made
        return made
    }

    /// Replaces the conversation card’s overlay while leaving the sidebar interactive.
    func mountRoomBrowser(_ page: RoomBrowserPresence.Page, in session: AccountSession) {
        guard self.session === session, session.drawsInWindow else { return }
        let before = roomBrowser
        let sectionBefore = before?.previousSection ?? session.list.selectedSection
        let focusBefore = before?.previousFocus ?? (window?.firstResponder as? NSView).map(WeakView.init)
        if before == nil {
            _ = startNavigation()
            closeSearch()
            closeNewMessage(restoring: false)
            closeDetailsOrRightCard()
            if split.isRightCardShown { closeRightCard() }
            liftPaneCurtain()
            session.composing.releaseAll()
        }
        keepPagePlace()
        directoryPage?.leaveDirectory()
        roomPreviewPage?.model.close()
        threadsPage?.threads.letGoOfReply()
        if let draftsPage { session.heldSent = draftsPage.leavePage() }
        // The Threads and Drafts & sent pages are destinations: Back from one never returns to a directory shown before it.
        let returnToDirectory = before?.fromDirectory == true && !page.isDestination
        roomBrowser = RoomBrowserPresence(
            session: session, previousFocus: focusBefore, previousSection: sectionBefore, returnToDirectory: returnToDirectory, page: page)
        session.list.select(nil)
        session.list.currentLink = roomBrowser?.link
        pane.setConversationCover(true)
        conversationCard.overlayReach = .inPlaceOfHeader(0)
        switch page {
        case .directory(let page):
            page.followMembership(in: session.surface.feed)
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .preview(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .space(let page):
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .threads(let page):
            recordPage(.threads(page.threads.pagePlace))
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        case .drafts(let page):
            recordPage(.drafts(page.pagePlace))
            conversationCard.slots.fill(.overlay, with: page)
            page.focus()
        }
        if before?.page.isDestination == true || page.isDestination { refreshShell() }
    }

    /// Records a new page visit once and preserves the place the reader is leaving.
    private func recordPage(_ page: HistoryPage) {
        guard let current = history.current, current.page?.link != page.link else { return }
        history.keepPlace(readingPlaces())
        history.visit(HistoryEntry(account: current.account, room: current.room, target: .page(page)))
    }

    /// Capture the active editor before detaching its card, not the room covered by it.
    func keepPagePlace() {
        guard roomBrowser?.session === session else { return }
        if let threadsPage { history.keepPage(.threads(threadsPage.threads.pagePlace)) }
        if let draftsPage { history.keepPage(.drafts(draftsPage.pagePlace)) }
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
