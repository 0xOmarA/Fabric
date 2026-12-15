package import AppKit
internal import FabricAPI
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricStrings
package import FabricUI

/// The Directories page (DESIGN.md 3.4.3), Slack's Directories view: People's grid of cards and Rooms' card of rows.
package final class DirectoriesPageController: NSViewController {
    /// The page's tabs, in Slack's order.
    package enum Tab: String, CaseIterable {
        /// The people.
        case people
        /// The public rooms.
        case rooms
    }

    /// Where the page reads what it lists.
    package struct Sources {
        /// The account's user.
        let own: UserId
        /// The account's own name and photo, as its profile holds them.
        let ownPerson: () -> SearchPerson
        /// The known people matching the words, nil when they could not be read.
        let knownPeople: (String) async -> [SearchPerson]?
        /// The known people already read for the account, which People shows at once; nil before the read ends.
        let seededPeople: () -> [SearchPerson]?
        /// The homeserver's people matching the words, nil where the account may not ask or the server failed.
        let directoryPeople: (String) async -> [SearchPerson]?
        /// The rooms the account is joined to, private ones included.
        let joinedRooms: () async -> [PublicRoomSummary]
        /// The selected space, known before the first frame. Home shows the entire account.
        let space: @MainActor () -> RoomId?
        /// Rooms and members must be read for the same space, even if the sidebar changes between the reads.
        let spaceRooms: (RoomId) async -> Set<RoomId>
        let spaceMembers: (RoomId) async -> Set<UserId>
        /// Each call reads the people's presence once.
        let presence: @MainActor () -> (UserId) -> DetailsMemberPresence?
        /// The people's pictures.
        let photos: any RoomAvatarImages
        /// Waits on the window's clock.
        let sleep: (Duration) async throws -> Void
        /// The window's tasks.
        let tasks: ModelTasks
        /// Whether the person closed Rooms' banner.
        let bannerClosed: Bool

        /// Sources from their parts.
        package init(
            own: UserId, ownPerson: @escaping () -> SearchPerson, knownPeople: @escaping (String) async -> [SearchPerson]?,
            seededPeople: @escaping () -> [SearchPerson]? = { nil },
            directoryPeople: @escaping (String) async -> [SearchPerson]?, joinedRooms: @escaping () async -> [PublicRoomSummary],
            presence: @escaping @MainActor () -> (UserId) -> DetailsMemberPresence?,
            photos: any RoomAvatarImages, sleep: @escaping (Duration) async throws -> Void, tasks: ModelTasks, bannerClosed: Bool = false,
            space: @escaping @MainActor () -> RoomId?, spaceRooms: @escaping (RoomId) async -> Set<RoomId>,
            spaceMembers: @escaping (RoomId) async -> Set<UserId>
        ) {
            self.space = space
            self.bannerClosed = bannerClosed
            self.spaceRooms = spaceRooms
            self.spaceMembers = spaceMembers
            self.own = own
            self.ownPerson = ownPerson
            self.knownPeople = knownPeople
            self.seededPeople = seededPeople
            self.directoryPeople = directoryPeople
            self.joinedRooms = joinedRooms
            self.presence = presence
            self.photos = photos
            self.sleep = sleep
            self.tasks = tasks
        }
    }

    /// What the page asks the window to do.
    package struct Actions {
        /// Opens a joined room, or the room a typed address names.
        let openRoom: (RoomLink) -> Void
        /// Previews an unjoined room; nil where the account may not preview.
        let previewRoom: ((PublicRoomSummary) -> Void)?
        /// Opens a person's profile.
        let openPerson: (SearchPerson) -> Void
        /// Starts a new room; nil where the account may not make one.
        let createRoom: (() -> Void)?
        /// Offers a guest a full account; nil where the window has no upgrade.
        let createAccount: (() -> Void)?
        /// Leaves the page.
        let close: () -> Void
        /// Keeps Rooms' banner closed.
        let closeBanner: () -> Void

        /// Actions from their parts.
        package init(
            openRoom: @escaping (RoomLink) -> Void, previewRoom: ((PublicRoomSummary) -> Void)?, openPerson: @escaping (SearchPerson) -> Void,
            createRoom: (() -> Void)?, createAccount: (() -> Void)?, close: @escaping () -> Void, closeBanner: @escaping () -> Void = {}
        ) {
            self.closeBanner = closeBanner
            self.openRoom = openRoom
            self.previewRoom = previewRoom
            self.openPerson = openPerson
            self.createRoom = createRoom
            self.createAccount = createAccount
            self.close = close
        }
    }

    /// The public rooms' model.
    package let model: DirectoryModel
    /// The page's header.
    package let header: PageHeaderView = {
        let header = PageHeaderView(title: L10n.directoriesPageTitle())
        header.showsBottomLine = false
        return header
    }()
    /// The People and Rooms tabs.
    package let tabs = TabStripView(
        style: TabStripStyle(
            font: FabricFont.font(size: 13, weight: .bold, design: .standard), spacing: 28, underlineGap: 6.5, underlineHeight: 2, underlineRadius: 0,
            glyphGap: 4)
    ) { appearance in
        let design = DesignAppearance(appearance)
        return TabStripColours(
            rest: FabricColor.resolved(.pageTabText, in: design).color, selected: FabricColor.resolved(.pageTabSelected, in: design).color,
            underline: FabricColor.resolved(.pageTabBar, in: design).color)
    }
    /// People's search field.
    package let peopleField = DirectoriesPageController.searchField(L10n.directoriesPageSearchPeople())
    /// Rooms' search field.
    package let roomsField = DirectoriesPageController.searchField(L10n.directoriesPageSearchRooms())
    /// The rooms.
    package let rooms = DirectoriesRoomList()
    /// The people.
    package let people = DirectoriesPeopleGrid()
    /// The tab shown.
    package private(set) var tab = Tab.people
    /// Rooms' menu choices.
    package private(set) var roomFilter = DirectoriesRoomFilter()
    /// Rooms' membership menu.
    package private(set) lazy var membershipSelect = Self.filterSelect(
        choice: Self.title(of: roomFilter.membership), label: L10n.directoriesPageMembershipFilter(), metrics: .directoryFilter, sort: false)
    /// Rooms' room type menu.
    package private(set) lazy var typeSelect = Self.filterSelect(
        choice: Self.title(of: roomFilter.kind), label: L10n.directoriesPageTypeFilter(), metrics: .directoryFilter, sort: false)
    /// Rooms' sort menu.
    package private(set) lazy var sortSelect = Self.filterSelect(
        choice: Self.title(of: roomFilter.order), label: L10n.directoriesPageSort(), metrics: .directorySort, sort: true)

    /// Where the page reads.
    private let sources: Sources
    /// What the page asks for.
    private let actions: Actions
    /// Follows the rooms' model.
    private var follower: FormFollower?
    /// The subscription lives as long as the mounted page. It is separate from the finite work
    /// of the window command that opened Directories.
    private var membershipChanges: ModelTasks?
    /// The running people search.
    private var peopleSearch: ModelTask?
    /// The text the displayed cards actually match. A quick Return must never open a stale result.
    private var displayedPeopleQuery = ""
    /// A compact profile replaces the grid, so AppKit resigns its first responder.
    private var profileOrigin: UserId?
    /// Counts the people searches, so an older one's answer is dropped.
    private var peopleSearches = 0
    /// The homeserver's people of the last answer, kept where they still match while the next is asked.
    private var serverPeople: [SearchPerson] = []
    /// The words last typed in Rooms' field, which narrow the listed rooms until the server answers them.
    private var typedRooms: String?
    /// Reuse the directory already read while a more specific search is in flight.
    private var roomMatches = DirectoriesRoomMatches()
    /// The words of Rooms' empty state shown.
    private var roomsEmptyKey: String?
    /// The rooms the account is joined to, as last read.
    private var joinedRooms: [PublicRoomSummary] = []
    private var joinedIDs: Set<RoomId> = []
    /// The space both membership lists belong to. A nil list is only valid on Home.
    private var loadedSpace: RoomId?
    /// The shown space's rooms, as last read; nil on Home.
    private var spaceRooms: Set<RoomId>?
    /// The shown space's members, as last read; nil on Home.
    private var spaceMembers: Set<UserId>?
    /// The directory's joined rooms when the joined rooms were last read.
    private var joinedSeen: Set<RoomId> = []
    /// Whether a read of the joined rooms runs.
    private var readingJoined = false
    /// Whether the space changed while a read ran, so another read follows it.
    private var readAgain = false
    /// Create Room, where the account may make one.
    private lazy var createButton: SidebarOutlinedButton? = actions.createRoom.map { _ in
        let button = SidebarOutlinedButton(title: L10n.directoriesPageCreateRoom(), size: .medium)
        button.target = self
        button.action = #selector(createRoomPressed(_:))
        return button
    }

    /// A page over `model` reading `sources` and asking `actions`.
    package init(model: DirectoryModel, sources: Sources, actions: Actions) {
        self.model = model
        self.sources = sources
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The header over the tabs over the field and the list.
    override package func loadView() {
        let root = DirectoriesPageView(
            header: header, tabs: tabs, fields: [peopleField, roomsField], button: createButton, people: people.scroll, rooms: rooms,
            filters: [membershipSelect, typeSelect], sort: sortSelect)
        if !sources.bannerClosed {
            let banner = DirectoriesRoomsBanner(creates: actions.createRoom != nil)
            banner.button?.target = self
            banner.button?.action = #selector(createRoomPressed(_:))
            banner.close.target = self
            banner.close.action = #selector(closeBannerPressed(_:))
            root.banner = banner
        }
        refreshMenus()
        root.joinedWindow = { [weak self] in self?.rooms.installHover() }
        root.laidOut = { [weak self] in self?.people.fit() }
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(L10n.directoriesPageTitle())
        tabs.setAccessibilityLabel(L10n.directoriesPageTabs())
        rooms.open = { [weak self] row in self?.open(row) }
        rooms.act = { [weak self] row in self?.act(row) }
        rooms.loadMore = { [weak self] in self?.model.loadMore() }
        people.photos = sources.photos
        people.open = { [weak self] person in
            guard let self else { return }
            profileOrigin = people.focusedPerson
            actions.openPerson(person)
        }
        people.returnToSearch = { [weak self] in self?.focus() }
        for field in [peopleField, roomsField] {
            field.onEscape = { [weak self] in
                self?.cancelOperation(nil)
                return true
            }
        }
        peopleField.onChange = { [weak self] _ in self?.searchPeople() }
        peopleField.onDown = { [weak self] in self?.enterPeople(openSingleMatch: false) ?? false }
        peopleField.onReturn = { [weak self] in _ = self?.enterPeople(openSingleMatch: true) }
        roomsField.onChange = { [weak self] text in
            self?.typedRooms = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self?.rooms.startAtTop()
            self?.model.typed(text)
            self?.drawRooms()
        }
        roomsField.onReturn = { [weak self] in self?.searchRoomsNow() }
        roomsField.onDown = { [weak self] in self?.rooms.focusFirst() ?? false }
        view = root
        show(tab)
    }

    /// Follows the model and, unless the model already holds a list, lists the account's server's rooms.
    override package func viewDidLoad() {
        super.viewDidLoad()
        follower = FormFollower(host: view) { [weak self] in self?.drawRooms() }
        if model.state.query == nil {
            model.search(text: "", server: nil)
        }
        follower?.update()
        // The people read as the session started fill the grid in the first frame; skeleton cards stand in until a read ends.
        if sources.space() == loadedSpace, let seeded = sources.seededPeople() {
            showPeople(known: seeded, directory: [], text: "")
        } else {
            people.showLoading()
        }
        searchPeople()
        readJoinedRooms()
    }

    /// Applies the model's state in the constraint pass.
    override package func updateViewConstraints() {
        follower?.update()
        super.updateViewConstraints()
    }

    /// Shows `tab`'s field and list.
    package func show(_ tab: Tab) {
        self.tab = tab
        _ = view
        tabs.show(
            Tab.allCases.map { item in
                StripItem(id: item.rawValue, title: Self.title(of: item), image: Self.glyph(of: item, selected: item == tab))
            },
            selected: tab.rawValue
        ) { [weak self] id in
            guard let self else { return }
            show(Tab(rawValue: id) ?? .people)
            focus()
        }
        (view as? DirectoriesPageView)?.showRooms(tab == .rooms)
        if tab == .people {
            people.refreshPresence(sources.presence())
        }
    }

    /// The tab's name.
    private static func title(of tab: Tab) -> String {
        switch tab {
        case .people: L10n.directoriesPageTabPeople()
        case .rooms: L10n.directoriesPageTabRooms()
        }
    }

    /// The tab's glyph: Slack's filled one while it is selected.
    private static func glyph(of tab: Tab, selected: Bool) -> NSImage {
        switch tab {
        case .people: (selected ? SlackComposerGlyph.personFilled : SlackComposerGlyph.person).image(side: 13)
        case .rooms: (selected ? SlackComposerGlyph.roomsFilled : SlackComposerGlyph.rooms).image(side: 13)
        }
    }

    /// The view taking the keyboard: the shown tab's search field.
    package var keyboardTarget: NSView {
        (tab == .people ? peopleField : roomsField).field
    }

    /// Puts the keyboard in the shown tab's search field, on the next turn where the page has no window yet.
    package func focus() {
        _ = view
        guard FormKit.window(of: view)?.makeFirstResponder(keyboardTarget) != true else { return }
        sources.tasks.onNextTurn { [weak self] in
            guard let self, let window = FormKit.window(of: view) else { return }
            window.makeFirstResponder(keyboardTarget)
        }
    }

    /// Reads the account's joined rooms and the shown space's rooms and members again, then lists them; called again
    /// while a read runs, it reads once more after it, so a space chosen meanwhile is the one listed.
    package func readJoinedRooms() {
        let space = sources.space()
        if isViewLoaded, space != loadedSpace {
            // The old cards and rows are also keyboard targets. Retire them before waiting for the new scope.
            peopleSearch?.cancel()
            peopleSearch = nil
            peopleSearches += 1
            rooms.startAtTop()
            rooms.show([], more: false)
            roomsEmptyKey = nil
            (view as? DirectoriesPageView)?.roomsEmpty = nil
            (view as? DirectoriesPageView)?.peopleEmpty = nil
            if !people.showsLoading {
                people.show([], own: sources.own, presence: { _ in nil })
                people.showLoading()
            }
        }
        guard !readingJoined else {
            readAgain = true
            return
        }
        readingJoined = true
        joinedSeen = model.state.joined
        let read = sources.joinedRooms
        let readSpace = sources.spaceRooms
        let readMembers = sources.spaceMembers
        sources.tasks.spawn { [weak self] in
            let rooms = await read()
            let inSpace: Set<RoomId>? = if let space { await readSpace(space) } else { nil }
            let members: Set<UserId>? = if let space { await readMembers(space) } else { nil }
            guard let self else { return }
            readingJoined = false
            guard sources.space() == space else {
                readAgain = false
                readJoinedRooms()
                return
            }
            loadedSpace = space
            joinedRooms = rooms
            joinedIDs = Set(rooms.map(\.id))
            spaceRooms = inSpace
            drawRooms()
            if members != spaceMembers || (people.showsLoading && peopleSearch == nil) {
                spaceMembers = members
                searchPeople()
            }
            if readAgain {
                readAgain = false
                readJoinedRooms()
            }
        }
    }

    /// Whether the account is in `room`.
    private func isJoined(_ room: PublicRoomSummary) -> Bool {
        joinedIDs.contains(room.id) || model.offer(for: room) == .joined
    }

    /// The public listing need not change when another device joins a room or adds one to the current space.
    /// Follow those local changes separately, without refreshing on messages, receipts or typing.
    func followMembership(in feed: ChangeFeed) {
        guard membershipChanges == nil else { return }
        let changes = feed.subscribe([.membership, .spaceGraph])
        let watch = ModelTasks(census: feed.census)
        membershipChanges = watch
        watch.spawn { [weak self] in
            for await _ in changes.wakeups {
                _ = changes.drain()
                guard let self, !Task.isCancelled else { return }
                refreshMembership()
            }
        }
    }

    /// The space read refreshes People when its member list changes. Home has no space list to compare.
    func refreshMembership() {
        readJoinedRooms()
        if sources.space() == nil, loadedSpace == nil { searchPeople() }
    }

    /// Presence reports can arrive without any room, membership or search result changing.
    func presenceChanged() {
        guard tab == .people, membershipChanges != nil else { return }
        people.refreshPresence(sources.presence())
    }

    /// Keep the field contents locally and stop following the store when the page leaves the window.
    func leaveDirectory() {
        profileOrigin = nil
        membershipChanges?.cancelAll()
        membershipChanges = nil
        for box in [peopleField, roomsField] {
            guard let editor = box.field.currentEditor() else { continue }
            let text = editor.string
            FormKit.window(of: view)?.endEditing(for: box.field)
            box.text = text
        }
    }

    /// Escape first clears the visible search. Back and navigation to another pane retain the draft.
    package func clearSearch() -> Bool {
        let box = tab == .people ? peopleField : roomsField
        guard !box.text.isEmpty else { return false }
        box.text = ""
        box.onChange?("")
        focus()
        return true
    }

    override package func cancelOperation(_ sender: Any?) {
        if !clearSearch() { actions.close() }
    }

    // MARK: Rooms

    /// Draws the rooms the model holds, narrowed to the typed words until the server answers them.
    private func drawRooms() {
        guard isViewLoaded else { return }
        let state = model.state
        if state.joined != joinedSeen { readJoinedRooms() }
        guard sources.space() == loadedSpace else { return }
        let typed = roomsField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        (view as? DirectoriesPageView)?.filtering = !typed.isEmpty || roomFilter.narrows
        let directory = roomMatches.results(from: state, typed: typedRooms)
        let joined = DirectoriesRoomText.filtered(joinedRooms, by: typedRooms ?? state.query?.text ?? "")
        var items: [DirectoriesRoomRow.Kind] = []
        if let link = DirectoryAddress.link(typed) {
            items.append(.address(link, typed))
        }
        let listed = DirectoriesRoomText.merged(joined: joined, directory: directory, recentlyJoined: state.joined).filter { spaceRooms?.contains($0.id) ?? true }
        items += roomFilter.apply(to: listed, joined: isJoined).map { .room($0) }
        if !items.isEmpty, let notice = listingNotice(state) {
            items.append(.notice(notice.text, retries: notice.retries))
        }
        let rows = items.enumerated().map { index, kind in row(kind, place: .of(index, in: items.count), state: state) }
        let current = typedRooms == nil || typedRooms == state.query?.text
        rooms.show(rows, more: current && state.hasMore && state.activity == .idle && state.listingRetry == nil)
        let empty = rows.isEmpty ? roomsEmptyState(state, typed: typed) : nil
        if empty?.key != roomsEmptyKey {
            roomsEmptyKey = empty?.key
            (view as? DirectoriesPageView)?.roomsEmpty = empty?.make()
        }
    }

    /// What the directory failed to list, said after the rooms that do show.
    private func listingNotice(_ state: DirectoryState) -> (text: String, retries: Bool)? {
        if case .hiddenFromGuests(let server)? = state.notice { return (GuestCopy.directoryHidden(server), false) }
        if let retry = state.listingRetry { return (RoomCopy.notice(retry.notice), state.activity == .idle) }
        if let notice = state.notice, state.noticeRoom == nil { return (RoomCopy.notice(notice), false) }
        return nil
    }

    /// The row of `kind` at `place`.
    private func row(_ kind: DirectoriesRoomRow.Kind, place: DraftsPageCard.Place, state: DirectoryState) -> DirectoriesRoomRow {
        switch kind {
        case .address(_, let address):
            return DirectoriesRoomRow(
                id: "address", kind: kind, name: L10n.directoriesPageOpenAddress(address: address), locked: false, joined: false,
                detail: L10n.directoriesPageOpenAddressDetail(), action: nil, place: place)
        case .notice(let text, let retries):
            return DirectoriesRoomRow(id: "notice", kind: kind, name: text, locked: false, joined: false, detail: "", action: retries ? .retry : nil, place: place)
        case .room(let room):
            let joined = isJoined(room)
            let offer: DirectoryOffer = joined ? .joined : model.offer(for: room)
            let refusal = state.noticeRoom == room.id ? state.notice.map(RoomCopy.notice) : nil
            let action: DirectoriesRoomRow.Action? =
                switch offer {
                case .joined: nil
                case .join: .join(enabled: state.joiningRoom == nil)
                default: actions.previewRoom == nil ? nil : .view
                }
            return DirectoriesRoomRow(
                id: room.id.rawValue, kind: kind, name: DirectoriesRoomText.name(of: room), locked: JoinRuleGlyph.of(room.joinRule) != .number,
                joined: joined, detail: refusal ?? DirectoriesRoomText.detail(of: room, caption: DirectoryRowsText.caption(offer)), action: action,
                place: place)
        }
    }

    /// What Rooms shows in place of an empty list, by its words, nil while it waits.
    private func roomsEmptyState(_ state: DirectoryState, typed: String) -> (key: String, make: () -> ContentStateView)? {
        let title: String
        var detail: String?
        var button: (title: String, action: Selector)?
        if case .hiddenFromGuests(let server)? = state.notice {
            title = GuestCopy.directoryHidden(server)
            button = actions.createAccount == nil ? nil : (FormsCopy.createAccount, #selector(createAccountPressed(_:)))
        } else if let retry = state.listingRetry {
            title = RoomCopy.notice(retry.notice)
            button = state.activity == .idle ? (FormsCopy.tryAgain, #selector(retryPressed(_:))) : nil
        } else if let notice = state.notice {
            title = RoomCopy.notice(notice)
        } else if state.query != nil, state.activity == .idle, typedRooms == nil || typedRooms == state.query?.text {
            title = FormsCopy.noResults
            detail = typed.isEmpty && !roomFilter.narrows ? nil : FormsCopy.noResultsBody
        } else {
            return nil
        }
        let key = [title, detail ?? "", button?.title ?? ""].joined(separator: "\n")
        return (key, { [weak self] in
            let pressable = button.map { button in
                let view = SidebarOutlinedButton(title: button.title, size: .medium)
                view.target = self
                view.action = button.action
                return view
            }
            return Self.emptyState(title: title, detail: detail, button: pressable)
        })
    }

    /// Return in Rooms' field: the typed address's room opens, other words are searched at once.
    private func searchRoomsNow() {
        let typed = roomsField.text
        if let link = DirectoryAddress.link(typed) {
            actions.openRoom(link)
        } else if model.state.activity != .searching || model.state.query?.text != typed.trimmingCharacters(in: .whitespacesAndNewlines) {
            model.search(text: typed, server: model.state.query?.server)
        }
    }

    /// A click on a row.
    private func open(_ row: DirectoriesRoomRow) {
        switch row.kind {
        case .address(let link, _): actions.openRoom(link)
        case .notice: return
        case .room(let room): open(room: room)
        }
    }

    /// What a click on `room`'s row does: a joined room opens, any other is previewed, or joined where the account may
    /// not preview.
    package func open(room: PublicRoomSummary) {
        if isJoined(room) {
            actions.openRoom(RoomLink(room: .room(room.id), event: nil, via: [], intent: .open))
        } else if let preview = actions.previewRoom {
            preview(room)
        } else if model.offer(for: room) == .join {
            model.join(room)
        }
    }

    /// Does what a click on the row named `name` does, once the rows show the model's state; false where none is.
    @discardableResult
    package func pressRow(named name: String) -> Bool {
        follower?.update()
        guard let row = rooms.rows.first(where: { $0.name == name }) else { return false }
        open(row)
        return true
    }

    /// A row's button: Join joins, View previews, Try Again lists again.
    private func act(_ row: DirectoriesRoomRow) {
        switch (row.action, row.kind) {
        case (.join?, .room(let room)): model.join(room)
        case (.view?, .room(let room)): actions.previewRoom?(room)
        case (.retry?, _): model.retryListing()
        default: return
        }
    }

    /// Try Again.
    @objc private func retryPressed(_ sender: Any?) {
        model.retryListing()
    }

    /// Create Account…, under a guest's refused directory.
    @objc private func createAccountPressed(_ sender: Any?) {
        actions.createAccount?()
    }

    /// Create Room, and the banner's Create a room.
    @objc private func createRoomPressed(_ sender: Any?) {
        actions.createRoom?()
    }

    /// The banner's ×: the banner goes, for good.
    @objc private func closeBannerPressed(_ sender: Any?) {
        actions.closeBanner()
        (view as? DirectoriesPageView)?.banner = nil
    }

    /// Whether Rooms shows its banner.
    package var showsBanner: Bool {
        (view as? DirectoriesPageView)?.banner != nil
    }

    /// Closes Rooms' banner as its × does.
    package func closeBanner() {
        closeBannerPressed(nil)
    }

    /// Narrows or orders Rooms' list as a menu choice does.
    package func choose(_ filter: DirectoriesRoomFilter) {
        roomFilter = filter
        rooms.startAtTop()
        refreshMenus()
        view.needsLayout = true
        drawRooms()
    }

    /// A membership, room type or sort choice from a menu.
    @objc private func menuChosen(_ item: NSMenuItem) {
        guard let choice = item.representedObject as? MenuChoice else { return }
        var filter = roomFilter
        switch choice {
        case .membership(let membership): filter.membership = membership
        case .kind(let kind): filter.kind = kind
        case .order(let order): filter.order = order
        }
        choose(filter)
    }

    /// The menus' titles and ticks after a choice.
    private func refreshMenus() {
        membershipSelect.committedChoice = Self.title(of: roomFilter.membership)
        membershipSelect.commandMenu = menu(DirectoriesRoomFilter.Membership.allCases.map { (Self.title(of: $0), .membership($0), $0 == roomFilter.membership) })
        membershipSelect.setAccessibilityValue(membershipSelect.committedChoice)
        typeSelect.committedChoice = Self.title(of: roomFilter.kind)
        typeSelect.commandMenu = menu(DirectoriesRoomFilter.Kind.allCases.map { (Self.title(of: $0), .kind($0), $0 == roomFilter.kind) })
        typeSelect.setAccessibilityValue(typeSelect.committedChoice)
        sortSelect.committedChoice = Self.title(of: roomFilter.order)
        sortSelect.commandMenu = menu(DirectoriesRoomFilter.Order.allCases.map { (Self.title(of: $0), .order($0), $0 == roomFilter.order) })
        sortSelect.setAccessibilityValue(sortSelect.committedChoice)
        viewIfLoaded?.needsLayout = true
    }

    /// A menu of `choices`, the chosen one marked as Slack marks it.
    private func menu(_ choices: [(title: String, choice: MenuChoice, on: Bool)]) -> NSMenu {
        let menu = NSMenu()
        for choice in choices {
            let item = NSMenuItem(title: choice.title, action: #selector(menuChosen(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = choice.choice
            item.state = choice.on ? .on : .off
            item.identifier = MenuCard.option
            menu.addItem(item)
        }
        return menu
    }

    // MARK: People

    /// Enters only results for the current query. Return can open an unambiguous match directly.
    private func enterPeople(openSingleMatch: Bool) -> Bool {
        let text = peopleField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text == displayedPeopleQuery, !people.showsLoading else { return false }
        if openSingleMatch, !text.isEmpty, people.people.count == 1, let person = people.people.first {
            people.open(person)
            return true
        }
        return people.focusFirst()
    }

    /// Escape leaves the results before it clears the search that produced them.
    func leavePeopleResults() -> Bool {
        guard tab == .people, people.focusedPerson != nil else { return false }
        focus()
        return true
    }

    /// Tries the card that opened the profile before falling back to the search field.
    func resumeAfterProfile() {
        defer { profileOrigin = nil }
        if tab == .people, let profileOrigin, people.focus(profileOrigin) { return }
        focus()
    }

    /// Lists the known people matching People's field at once, and the homeserver's once typing rests.
    private func searchPeople() {
        peopleSearch?.cancel()
        peopleSearch = nil
        peopleSearches += 1
        guard sources.space() == loadedSpace else { return }
        let search = peopleSearches
        let text = peopleField.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = self.sources
        peopleSearch = sources.tasks.spawnCancellable { [weak self] in
            let known = await sources.knownPeople(text)
            guard let self, search == peopleSearches else { return }
            let kept = text.isEmpty ? [] : serverPeople.filter { DirectoriesPeople.matches($0, text: text) }
            showPeople(known: known, directory: kept, text: text)
            guard !text.isEmpty else { return }
            do {
                try await sources.sleep(.milliseconds(300))
            } catch {
                return
            }
            guard let directory = await sources.directoryPeople(text), search == peopleSearches else { return }
            serverPeople = directory
            showPeople(known: known, directory: directory, text: text)
        }
    }

    /// Shows the people found for `text`.
    private func showPeople(known: [SearchPerson]?, directory: [SearchPerson], text: String) {
        guard sources.space() == loadedSpace else { return }
        let members = spaceMembers
        let inScope = { (person: SearchPerson) in members?.contains(person.user) ?? true }
        let found = DirectoriesPeople.merge(own: sources.ownPerson(), known: (known ?? []).filter(inScope), directory: directory.filter(inScope), text: text)
        displayedPeopleQuery = text
        people.show(found, own: sources.own, presence: sources.presence())
        let empty: ContentStateView? =
            if !found.isEmpty { nil } else if known == nil { Self.emptyState(title: L10n.directoriesPagePeopleFailed(), detail: nil) } else if text.isEmpty { nil } else {
                Self.emptyState(title: L10n.directoriesPageNoPeople(), detail: FormsCopy.noResultsBody)
            }
        (view as? DirectoriesPageView)?.peopleEmpty = empty
    }

    // MARK: Parts

    /// What a menu item chooses.
    private enum MenuChoice {
        /// A membership.
        case membership(DirectoriesRoomFilter.Membership)
        /// A room type.
        case kind(DirectoriesRoomFilter.Kind)
        /// An order.
        case order(DirectoriesRoomFilter.Order)
    }

    /// One of Rooms' menus, as Slack's: the bold choice before the caret, on the page's fill for a filter and on the
    /// raised fill for the sort.
    private static func filterSelect(choice: String, label: String, metrics: SelectMetrics, sort: Bool) -> CommandSelectView {
        let edge = InsideEdgeLayer()
        let words = NSTextField(labelWithString: "")
        words.font = FabricFont.font(size: 13, weight: .bold, design: .standard)
        let select = CommandSelectView(
            choice: choice, choices: NSMenu(), label: label, title: words, glyph: SlackComposerGlyph.caretDown.image(side: 16), metrics: metrics,
            edgeLayer: edge,
            placeEdge: { bounds, radius, colour in
                edge.place(in: bounds, radius: radius, width: SelectMetrics.outlineWidth, colour: colour.cgColor)
            },
            colours: { native, _ in
                let appearance = DesignAppearance(native)
                return SelectColours(
                    fill: FabricColor.resolved(sort ? .filterPillFill : .cardBackground, in: appearance).color,
                    edge: FabricColor.resolved(sort ? .listButtonEdge : .directoryFieldEdge, in: appearance).color,
                    ink: FabricColor.resolved(.listButtonText, in: appearance).color)
            })
        // Slack's own menu card, the chosen choice in link ink after its check.
        select.menuPresenter = { menu, _, view in
            MenuCard.show(menu, from: view, placement: sort ? .belowTrailing : .belowLeading)
        }
        return select
    }

    /// A membership choice's words.
    private static func title(of membership: DirectoriesRoomFilter.Membership) -> String {
        switch membership {
        case .all: L10n.directoriesPageFilterAllRooms()
        case .joined: L10n.directoriesPageFilterJoined()
        case .notJoined: L10n.directoriesPageFilterNotJoined()
        }
    }

    /// A room type choice's words.
    private static func title(of kind: DirectoriesRoomFilter.Kind) -> String {
        switch kind {
        case .any: L10n.directoriesPageFilterAnyType()
        case .publicRooms: L10n.directoriesPageFilterPublic()
        case .privateRooms: L10n.directoriesPageFilterPrivate()
        }
    }

    /// An order's words.
    private static func title(of order: DirectoriesRoomFilter.Order) -> String {
        switch order {
        case .recommended: L10n.directoriesPageSortRecommended()
        case .aToZ: L10n.directoriesPageSortAToZ()
        case .zToA: L10n.directoriesPageSortZToA()
        case .mostMembers: L10n.directoriesPageSortMostMembers()
        case .fewestMembers: L10n.directoriesPageSortFewestMembers()
        }
    }

    /// A tab's search field, as Slack's: its magnifier, edge and placeholder.
    private static func searchField(_ placeholder: String) -> FormTextBox {
        let box = FormTextBox(
            placeholder: placeholder, image: SlackComposerGlyph.search.image(side: 20), imageInk: .directoryDetail, imageGap: 16,
            restEdge: .directoryFieldEdge, placeholderInk: .directoryPlaceholder, height: 36)
        box.translatesAutoresizingMaskIntoConstraints = true
        return box
    }

    /// An empty list's state: Slack's title, its words and its button.
    private static func emptyState(title: String, detail: String?, button: NSButton? = nil) -> ContentStateView {
        let heading = ContentStateView.makeLabel(styled(title, font: FabricFont.font(size: 18, weight: .black, design: .standard)))
        let details = detail.map { [ContentStateView.makeLabel(styled(ContentStateView.keepingLastWordsTogether($0), font: FabricFont.font(size: 15, weight: .regular, design: .standard)))] } ?? []
        return ContentStateView(
            placement: .emptyPage, spokenText: ([title] + (detail.map { [$0] } ?? [])).joined(separator: " "), heading: heading, details: details,
            actions: button.map { [$0] } ?? [])
    }

    /// `text` centred on Slack's body lines in `font` and the body ink.
    private static func styled(_ text: String, font: NSFont) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22.5
        paragraph.maximumLineHeight = 22.5
        paragraph.alignment = .center
        return NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: FabricColor.color(.bodyText), .paragraphStyle: paragraph,
            .baselineOffset: max((22.5 - (font.ascender - font.descender)) / 2, 0),
        ])
    }
}

/// Local candidates while the field is ahead of the server. Keep the unfiltered
/// listing for Backspace and the last answer for refinements beyond the first page.
private struct DirectoriesRoomMatches {
    private var full: [PublicRoomSummary] = []
    private var last: [PublicRoomSummary] = []
    private var query: DirectoryQuery?

    mutating func results(from state: DirectoryState, typed: String?) -> [PublicRoomSummary] {
        guard let scope = state.query else { return [] }
        if query?.server != scope.server { self = Self() }
        if state.activity != .searching {
            if state.listingRetry != nil || (state.notice != nil && state.noticeRoom == nil) {
                self = Self()
                return typed == nil || typed == scope.text ? state.rooms : DirectoriesRoomText.filtered(state.rooms, by: typed ?? "")
            }
            query = scope
            last = state.rooms
            if scope.text.isEmpty { full = state.rooms }
            if typed == nil || typed == scope.text { return state.rooms }
        }
        let text = typed ?? scope.text
        let refining = query.map { text.hasPrefix($0.text) } ?? false
        let candidates = refining ? last : DirectoriesRoomText.refresh(full, with: last)
        return DirectoriesRoomText.filtered(candidates, by: text)
    }
}

/// What a Rooms row says: the room's name, and its member count and topic.
nonisolated package enum DirectoriesRoomText {
    /// Between the meta line's parts.
    package static let separator = "  ·  "

    /// The room's name, else its address, else its ID.
    package static func name(of room: PublicRoomSummary) -> String {
        room.name?.revealForDisplay() ?? room.alias?.rawValue ?? room.id.rawValue
    }

    /// The account's standing where it has one ("Your request to join wasn't accepted"), "N members", then the topic on
    /// one line where the room has one.
    package static func detail(of room: PublicRoomSummary, caption: String? = nil) -> String {
        let topic = room.topic?.revealForDisplay().split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces) ?? ""
        return ([caption].compactMap { $0 } + [FormsCopy.members(room.memberCount)] + (topic.isEmpty ? [] : [topic])).joined(separator: separator)
    }

    /// The joined rooms first, by name, as the directory lists them where it does, then the directory's others in order.
    package static func merged(joined: [PublicRoomSummary], directory: [PublicRoomSummary], recentlyJoined: Set<RoomId> = []) -> [PublicRoomSummary] {
        let listed = Dictionary(directory.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let joinedIDs = Set(joined.map(\.id))
        // The page fetched before a join still counts the room without us.
        let first = joined.map { recentlyJoined.contains($0.id) ? $0 : listed[$0.id] ?? $0 }
            .sorted { name(of: $0).localizedStandardCompare(name(of: $1)) == .orderedAscending }
        return first + directory.filter { !joinedIDs.contains($0.id) }
    }

    /// Restore the order of the broader listing on Backspace, keeping newer room details
    /// and any additional rooms learned through search.
    static func refresh(_ listing: [PublicRoomSummary], with recent: [PublicRoomSummary]) -> [PublicRoomSummary] {
        var updates = Dictionary(recent.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let listed = listing.map { updates.removeValue(forKey: $0.id) ?? $0 }
        return listed + recent.filter { updates[$0.id] != nil }
    }

    /// The rooms whose name, address or topic holds each typed word, case and accents aside, in their order.
    package static func filtered(_ rooms: [PublicRoomSummary], by text: String) -> [PublicRoomSummary] {
        let words = text.split(whereSeparator: \.isWhitespace).map { SearchPanelRules.fold(String($0)) }
        guard !words.isEmpty else { return rooms }
        return rooms.filter { room in
            let haystack = SearchPanelRules.fold(
                [room.name?.revealForDisplay(), room.alias?.rawValue, room.topic?.revealForDisplay()].compactMap { $0 }.joined(separator: "\n"))
            return words.allSatisfy { haystack.contains($0) }
        }
    }
}

/// The Rooms tab's membership and room type menus and its sort, as Slack's Channels tab narrows and orders its list.
nonisolated package struct DirectoriesRoomFilter: Equatable, Sendable {
    /// Which rooms by the account's membership.
    package enum Membership: CaseIterable, Sendable {
        /// Every room.
        case all
        /// The rooms the account is in.
        case joined
        /// The rooms the account is not in.
        case notJoined
    }

    /// Which rooms by how they are joined.
    package enum Kind: CaseIterable, Sendable {
        /// Every room.
        case any
        /// The rooms anyone can join.
        case publicRooms
        /// The rooms that need an invitation or a request.
        case privateRooms
    }

    /// The list's order.
    package enum Order: CaseIterable, Sendable {
        /// The joined rooms first, then the server's order.
        case recommended
        /// By name.
        case aToZ
        /// By name, backwards.
        case zToA
        /// By member count, largest first.
        case mostMembers
        /// By member count, smallest first.
        case fewestMembers
    }

    /// The membership menu's choice.
    package var membership = Membership.all
    /// The room type menu's choice.
    package var kind = Kind.any
    /// The sort menu's choice.
    package var order = Order.recommended

    /// Every room, in the recommended order.
    package init() {}

    /// Whether any choice narrows the list.
    package var narrows: Bool {
        membership != .all || kind != .any
    }

    /// `rooms`, given in the recommended order, narrowed to the menus' choices and put in the sort's order; equal ones
    /// keep their order.
    package func apply(to rooms: [PublicRoomSummary], joined: (PublicRoomSummary) -> Bool) -> [PublicRoomSummary] {
        let kept = rooms.filter { room in
            let locked = JoinRuleGlyph.of(room.joinRule) != .number
            let member =
                switch membership {
                case .all: true
                case .joined: joined(room)
                case .notJoined: !joined(room)
                }
            let type =
                switch kind {
                case .any: true
                case .publicRooms: !locked
                case .privateRooms: locked
                }
            return member && type
        }
        guard order != .recommended else { return kept }
        let ranked = Array(kept.enumerated())
        let name = { (room: PublicRoomSummary) in DirectoriesRoomText.name(of: room) }
        let before: (PublicRoomSummary, PublicRoomSummary) -> Bool? =
            switch order {
            case .recommended: { _, _ in nil }
            case .aToZ: { name($0).localizedStandardCompare(name($1)).ordered(ascending: true) }
            case .zToA: { name($0).localizedStandardCompare(name($1)).ordered(ascending: false) }
            case .mostMembers: { $0.memberCount == $1.memberCount ? nil : $0.memberCount > $1.memberCount }
            case .fewestMembers: { $0.memberCount == $1.memberCount ? nil : $0.memberCount < $1.memberCount }
            }
        return ranked.sorted { before($0.element, $1.element) ?? ($0.offset < $1.offset) }.map(\.element)
    }
}

/// A comparison as an order between two items.
nonisolated extension ComparisonResult {
    /// Whether the first item goes first, nil when the two are equal.
    fileprivate func ordered(ascending: Bool) -> Bool? {
        switch self {
        case .orderedSame: nil
        case .orderedAscending: ascending
        case .orderedDescending: !ascending
        }
    }
}

/// The people People lists.
nonisolated package enum DirectoriesPeople {
    /// The account's own card first where it matches, then the known people, then the homeserver's others; one card a
    /// person, a known one taking the homeserver's photo where the store has none.
    package static func merge(own: SearchPerson, known: [SearchPerson], directory: [SearchPerson], text: String) -> [SearchPerson] {
        let photos = Dictionary(directory.compactMap { person in person.photo.map { (person.user, $0) } }, uniquingKeysWith: { first, _ in first })
        let ownListed = known.first { $0.user == own.user } ?? directory.first { $0.user == own.user }
        let ownShown = ownListed ?? (matches(own, text: text) ? own : nil)
        var seen: Set<UserId> = []
        return ([ownShown].compactMap { $0 } + known + directory).compactMap { person in
            guard seen.insert(person.user).inserted else { return nil }
            let ownPhoto = person.user == own.user ? own.photo : nil
            return SearchPerson(user: person.user, name: person.name, photo: ownPhoto ?? person.photo ?? photos[person.user])
        }
    }

    /// Whether each typed word begins a word of the person's name or of their user ID's local part.
    package static func matches(_ person: SearchPerson, text: String) -> Bool {
        let local = String(person.user.rawValue.dropFirst().prefix { $0 != ":" })
        return text.split(whereSeparator: \.isWhitespace).allSatisfy { word in
            SearchPanelRules.beginsAWord(of: person.name, with: String(word)) || SearchPanelRules.beginsAWord(of: local, with: String(word))
        }
    }
}

/// One row of Rooms' card.
package struct DirectoriesRoomRow: Equatable {
    /// What the row stands for.
    package enum Kind: Equatable {
        /// A public room.
        case room(PublicRoomSummary)
        /// The room a typed address names, with the words typed.
        case address(RoomLink, String)
        /// A failed read of more rooms; `retries` offers Try Again.
        case notice(String, retries: Bool)
    }

    /// The button the hovered row shows.
    package enum Action: Equatable {
        /// Join, dimmed while the join runs.
        case join(enabled: Bool)
        /// View, which previews.
        case view
        /// Try Again, always shown.
        case retry
    }

    /// The row's identity.
    package let id: String
    /// What it stands for.
    package let kind: Kind
    /// The name line's words.
    package let name: String
    /// Whether the room needs an invitation or a request: the padlock in the hash's place.
    package let locked: Bool
    /// Whether the account is in it.
    package let joined: Bool
    /// The meta line after Joined.
    package let detail: String
    /// The button.
    package let action: Action?
    /// Where the row stands in the card.
    package let place: DraftsPageCard.Place
}

/// The page's content column: as wide as the pane allows up to Slack's widest, centred.
enum DirectoriesPageLayout {
    /// The column in a view `width` wide.
    static func column(in width: CGFloat) -> (x: CGFloat, width: CGFloat) {
        let column = max(min(968, width - 32), 0)
        return ((width - column) / 2, column)
    }
}

/// Rooms' list: its table, rows and hover.
@MainActor
package final class DirectoriesRoomList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    /// The list's table.
    package let table = MentionsTable()
    /// Its scroll view.
    package let scroll = ListScrollView()
    /// What scrolls over the rows with them: the banner and the filter row.
    let lead = FlippedContainerView()
    /// The lead's height.
    var leadHeight: CGFloat {
        get { document.leadHeight }
        set { document.leadHeight = newValue }
    }
    /// Fits the scrolled column to the scroll view's width.
    func fit() {
        document.fit()
    }
    /// The scrolled column: the lead, then the table.
    private lazy var document = DirectoriesRoomsDocument(lead: lead, table: table, endInset: 16)
    /// The rows shown.
    package private(set) var rows: [DirectoriesRoomRow] = []
    /// Opens a row's room.
    var open: (DirectoriesRoomRow) -> Void = { _ in }
    /// Presses a row's button.
    var act: (DirectoriesRoomRow) -> Void = { _ in }
    /// Asks for more rooms.
    var loadMore: () -> Void = {}
    /// Whether the server holds more rooms.
    private var more = false
    /// The rows' one hover.
    private let hover = HoverTracker<String>(container: .directory, clock: TimeSourceInstantClock(.system))
    /// The scrolls the hover follows.
    private var scrolled: NotificationObservation?

    /// An empty list.
    override package init() {
        super.init()
        table.dataSource = self
        table.delegate = self
        table.selectionHighlightStyle = .regular
        table.target = self
        table.action = #selector(clicked(_:))
        table.onReturn = { [weak self] row in self?.press(row) }
        table.setAccessibilityLabel(L10n.directoriesPageRooms())
        scroll.show(document)
        hover.element = { [weak self] point in self?.row(at: point) }
        hover.elementKind = { $0 == nil ? .none : .row }
        hover.changed = { [weak self] old, new in self?.showHover(old, new) }
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolled = NotificationObservation(center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost) {
            [weak self] in self?.hover.recompute(.scroll)
        }
    }

    /// Puts the hover on the list's scroll view, in its window.
    func installHover() {
        hover.install(on: scroll)
        hover.recompute(.layout)
    }

    /// Shows `rows`; `more` says the server holds more.
    func show(_ rows: [DirectoriesRoomRow], more: Bool) {
        self.more = more
        guard rows != self.rows else { return }
        let selected = self.rows.indices.contains(table.selectedRow) ? self.rows[table.selectedRow].id : nil
        self.rows = rows
        hover.forget()
        table.reloadData()
        if let selected {
            if let next = rows.firstIndex(where: { $0.id == selected }) {
                table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
            } else {
                table.deselectAll(nil)
            }
        }
        document.fit()
        hover.install(on: scroll)
        hover.recompute(.layout)
    }

    /// A new search or menu choice starts at the first result, not the old scroll offset or row number.
    func startAtTop() {
        table.deselectAll(nil)
        scroll.contentView.scroll(to: .zero)
        scroll.reflectScrolledClipView(scroll.contentView)
    }

    /// The view of the row at `index`, made if need be.
    package func rowView(at index: Int) -> NSTableRowView? {
        guard rows.indices.contains(index) else { return nil }
        return table.rowView(atRow: index, makeIfNecessary: true)
    }

    /// Puts the keyboard on the first row; false where there is none.
    func focusFirst() -> Bool {
        guard !rows.isEmpty, let window = FormKit.window(of: table) else { return false }
        window.makeFirstResponder(table)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        table.scrollRowToVisible(0)
        return true
    }

    /// The row under `point` (window coordinates), by its identity.
    private func row(at point: CGPoint) -> String? {
        let index = table.row(at: table.convert(point, from: nil))
        guard rows.indices.contains(index), let view = table.rowView(atRow: index, makeIfNecessary: false) as? DirectoriesRoomRowView,
            view.cardFrame.contains(view.convert(point, from: nil))
        else {
            return nil
        }
        return rows[index].id
    }

    /// Moves the hover look from `old`'s row to `new`'s.
    private func showHover(_ old: String?, _ new: String?) {
        for id in [old, new].compactMap({ $0 }) {
            guard let index = rows.firstIndex(where: { $0.id == id }),
                let view = table.rowView(atRow: index, makeIfNecessary: false) as? DirectoriesRoomRowView
            else { continue }
            view.showHover(id == new)
        }
    }

    /// The rows.
    package func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    /// A row's height: a joined room's meta line is taller, and the card's last row carries its bottom edge.
    package func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        DirectoriesRoomRowView.height(of: rows[row])
    }

    /// The row's view, asking for more rows near the end.
    package func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if more, row >= rows.count - 10 {
            loadMore()
        }
        let item = rows[row]
        let view = tableView.makeView(withIdentifier: DirectoriesRoomRowView.reuse, owner: nil) as? DirectoriesRoomRowView ?? DirectoriesRoomRowView()
        view.show(item)
        view.showHover(hover.current == item.id)
        view.onPress = { [weak self] in self?.open(item) }
        view.onAction = { [weak self] in self?.act(item) }
        return view
    }

    /// The rows draw everything; no cell views.
    package func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        nil
    }

    /// A click on a row opens it.
    @objc private func clicked(_ sender: Any?) {
        press(table.clickedRow)
    }

    /// Opens the row at `index`.
    private func press(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        open(rows[index])
    }
}

/// Rooms' scrolled column, as Slack's browse page scrolls its banner and filter row with the cards: the lead on top,
/// the table under it at its rows' height, and room after the last row; as wide as the scroll view.
private final class DirectoriesRoomsDocument: NSView {
    /// The banner and filter row.
    private let lead: NSView
    /// The rows.
    private let table: NSTableView
    /// Room after the last row.
    private let endInset: CGFloat
    /// The lead's height.
    var leadHeight: CGFloat = 0 {
        didSet {
            guard leadHeight != oldValue else { return }
            fit()
        }
    }

    /// A column of `lead` over `table`.
    init(lead: NSView, table: NSTableView, endInset: CGFloat) {
        self.lead = lead
        self.table = table
        self.endInset = endInset
        super.init(frame: .zero)
        addSubview(lead)
        addSubview(table)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The scroll view's width followed.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        fit()
    }

    /// Sizes the column to the scroll view's width and its parts' heights.
    func fit() {
        let width = enclosingScrollView?.contentSize.width ?? frame.width
        let rows = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        let height = leadHeight + rows + (rows > 0 ? endInset : 0)
        if frame.size != CGSize(width: width, height: height) { setFrameSize(CGSize(width: width, height: height)) }
        lead.frame = NSRect(x: 0, y: 0, width: width, height: leadHeight)
        table.frame = NSRect(x: 0, y: leadHeight, width: width, height: rows)
    }
}

/// People's grid of cards, in its scroll view.
@MainActor
package final class DirectoriesPeopleGrid {
    /// The scroll view.
    package let scroll = ListScrollView()
    /// The people shown.
    package private(set) var people: [SearchPerson] = []
    /// Opens a person.
    var open: (SearchPerson) -> Void = { _ in }
    /// Hands the keyboard back to the field above the grid.
    var returnToSearch: () -> Void = {}
    /// The people's pictures.
    var photos: (any RoomAvatarImages)?
    /// The cards' document.
    private let document = DirectoriesPeopleGridView()
    /// Photo demand follows the clip view as the user scrolls.
    private let scrolled: NotificationObservation

    /// An empty grid.
    init() {
        scroll.show(document)
        document.setAccessibilityElement(true)
        document.setAccessibilityRole(.list)
        document.setAccessibilityLabel(L10n.directoriesPagePeople())
        scroll.contentView.postsBoundsChangedNotifications = true
        scrolled = NotificationObservation(
            center: .default, names: [NSView.boundsDidChangeNotification], object: scroll.contentView, delivery: .duringPost
        ) { [weak document] in
            document?.refreshPhotoInterest()
        }
        document.returnToSearch = { [weak self] in self?.returnToSearch() }
    }

    /// Shows `people`, `own` marked as the account's, with each one's presence.
    func show(_ people: [SearchPerson], own: UserId, presence: (UserId) -> DetailsMemberPresence?) {
        let selected = document.focusedPerson
        self.people = people
        document.showLoading(false)
        document.show(people, own: own, presence: presence, photos: photos) { [weak self] person in self?.open(person) }
        fit()
        // The directory can finish a search or update membership while a card holds the keyboard.
        // Never silently move Return to the person who took the old card's slot.
        if let selected, document.focusedPerson != selected, !focus(selected) {
            returnToSearch()
        }
    }

    /// The person to return to after a profile closes, independent of the current sort order.
    var focusedPerson: UserId? { document.focusedPerson }

    /// Finds the same person even if the grid has rearranged since the last search.
    func focus(_ user: UserId) -> Bool {
        guard let index = people.firstIndex(where: { $0.user == user }) else { return false }
        return document.focusCard(at: index)
    }

    /// Enters the results without opening a profile.
    func focusFirst() -> Bool { document.focusCard(at: 0) }

    /// Whether skeleton cards stand in the grid's place (tests and diagnostics).
    var showsLoading: Bool {
        document.showsLoading
    }

    /// Shows skeleton cards in the grid's place until the first people arrive.
    func showLoading() {
        document.showLoading(true)
        fit()
    }

    /// Reads the shown people's presence again.
    func refreshPresence(_ presence: (UserId) -> DetailsMemberPresence?) {
        document.refreshPresence(presence)
    }

    /// Sizes the document to the scroll view's width and the cards' rows.
    func fit() {
        let width = scroll.contentSize.width
        let size = NSSize(width: width, height: max(document.height(in: width), scroll.contentSize.height))
        if size != document.frame.size {
            document.setFrameSize(size)
            document.needsLayout = true
        }
        document.refreshPhotoInterest()
    }
}

/// The page's view: the header, the tabs, the field and button, and the shown list or empty state.
private final class DirectoriesPageView: NSView {
    /// The tab strip's band.
    static let stripHeight: CGFloat = 32.5
    /// The first tab from the leading edge.
    static let stripInset: CGFloat = 24
    /// The room above and below the field.
    static let bandGap: CGFloat = 16
    /// The field's height.
    static let fieldHeight: CGFloat = 36
    /// Space between the banner and the filter row.
    static let bannerGap: CGFloat = 20
    /// The filter row's height.
    static let filterHeight: CGFloat = 28
    /// Space between the filters, and under their row.
    static let filterGap: CGFloat = 8

    /// The page's header.
    private let header: PageHeaderView
    /// The tabs.
    private let tabs: TabStripView
    /// People's and Rooms' fields.
    private let fields: [FormTextBox]
    /// Create Room.
    private let button: NSView?
    /// People's and Rooms' scroll views.
    private let lists: [NSView]
    /// Rooms' membership and room type menus, in their order.
    private let filters: [CommandSelectView]
    /// Rooms' sort menu.
    private let sort: CommandSelectView
    /// Whether Rooms shows.
    private var showsRooms = false
    /// Rooms' list, whose lead holds the banner and the filter row so they scroll away with its rows.
    private let rooms: DirectoriesRoomList
    /// Keep search results and restricted lists above the fold without dismissing the banner permanently.
    var filtering = false {
        didSet { if oldValue != filtering { needsLayout = true } }
    }
    /// Rooms' closable banner, nil once closed.
    var banner: DirectoriesRoomsBanner? {
        didSet {
            guard banner !== oldValue else { return }
            oldValue?.removeFromSuperview()
            if let banner { rooms.lead.addSubview(banner) }
            showRooms(showsRooms)
        }
    }
    /// Hears the page join a window.
    var joinedWindow: () -> Void = {}
    /// Hears the page lay out its parts.
    var laidOut: () -> Void = {}
    /// People's empty state.
    var peopleEmpty: NSView? {
        didSet { replace(oldValue, with: peopleEmpty) }
    }
    /// Rooms' empty state.
    var roomsEmpty: NSView? {
        didSet { replace(oldValue, with: roomsEmpty) }
    }

    /// A page of these parts.
    init(
        header: PageHeaderView, tabs: TabStripView, fields: [FormTextBox], button: NSView?, people: NSView, rooms: DirectoriesRoomList,
        filters: [CommandSelectView], sort: CommandSelectView
    ) {
        self.rooms = rooms
        let lists = [people, rooms.scroll]
        self.header = header
        self.tabs = tabs
        self.fields = fields
        self.button = button
        self.lists = lists
        self.filters = filters
        self.sort = sort
        super.init(frame: .zero)
        for view in lists + fields + [header, tabs] + [button].compactMap({ $0 }) {
            addSubview(view)
        }
        for view in filters + [sort] {
            rooms.lead.addSubview(view)
        }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The rooms' hover follows the new window.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if FormKit.window(of: self) != nil { joinedWindow() }
    }

    /// Shows Rooms' parts, or People's.
    func showRooms(_ rooms: Bool) {
        showsRooms = rooms
        fields[0].isHidden = rooms
        fields[1].isHidden = !rooms
        button?.isHidden = !rooms
        lists[0].isHidden = rooms || peopleEmpty != nil
        lists[1].isHidden = !rooms
        peopleEmpty?.isHidden = rooms
        roomsEmpty?.isHidden = !rooms
        needsLayout = true
    }

    /// Puts `new` in `old`'s place.
    private func replace(_ old: NSView?, with new: NSView?) {
        guard old !== new else { return }
        old?.removeFromSuperview()
        if let new { addSubview(new) }
        showRooms(showsRooms)
    }

    /// The header and the strip along the top, the field under them, the lists and empty states in the rest.
    override func layout() {
        super.layout()
        let top = min(PageHeaderView.height, bounds.height)
        header.frame = NSRect(x: 0, y: 0, width: bounds.width, height: top)
        let tabsSize = tabs.intrinsicContentSize
        tabs.frame = NSRect(x: Self.stripInset, y: ((top + Self.stripHeight - tabsSize.height) * 2).rounded() / 2, width: tabsSize.width, height: tabsSize.height)
        let column = DirectoriesPageLayout.column(in: bounds.width)
        let band = top + Self.stripHeight + Self.bandGap
        var fieldWidth = column.width
        if let button {
            let width = max(button.intrinsicContentSize.width, 80)
            button.frame = NSRect(x: column.x + column.width - width, y: band, width: width, height: Self.fieldHeight)
            fieldWidth = max(column.width - width - Self.bandGap, 0)
        }
        fields[0].frame = fields[0].frame(forAlignmentRect: NSRect(x: column.x, y: band, width: column.width, height: Self.fieldHeight))
        fields[1].frame = fields[1].frame(forAlignmentRect: NSRect(x: column.x, y: band, width: fieldWidth, height: Self.fieldHeight))
        let listTop = band + Self.fieldHeight + Self.bandGap
        let people = NSRect(x: 0, y: listTop, width: bounds.width, height: max(bounds.height - listTop, 0))
        var filterTop: CGFloat = 0
        if let banner {
            let height = banner.height(in: bounds.width, column: column)
            let required = height + Self.bannerGap + Self.filterHeight + Self.filterGap + 112
            banner.isHidden = filtering || people.height < required || !banner.titleFits(in: column.width)
            if !banner.isHidden {
                banner.frame = NSRect(x: 0, y: 0, width: bounds.width, height: height)
                banner.column = column
                filterTop = height + Self.bannerGap
            }
        }
        var x = column.x
        for filter in filters {
            let width = filter.measuredWidth
            filter.frame = NSRect(x: x, y: filterTop, width: width, height: Self.filterHeight)
            x += width + Self.filterGap
        }
        let sortWidth = min(sort.measuredWidth, column.width)
        let trailing = column.x + column.width - sortWidth
        let wrap = trailing < x
        let sortTop = filterTop + (wrap ? Self.filterHeight + Self.filterGap : 0)
        sort.frame = NSRect(x: wrap ? column.x : trailing, y: sortTop, width: sortWidth, height: Self.filterHeight)
        let leadHeight = sortTop + Self.filterHeight + Self.filterGap
        lists[0].frame = people
        lists[1].frame = people
        rooms.leadHeight = leadHeight
        rooms.fit()
        peopleEmpty?.frame = people
        roomsEmpty?.frame = NSRect(x: 0, y: listTop + leadHeight, width: bounds.width, height: max(bounds.height - listTop - leadHeight, 0))
        laidOut()
    }

    /// The page's fill and the strip's bottom line.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.cardBackground).setFill()
        bounds.fill()
        let top = min(PageHeaderView.height, bounds.height)
        FabricColor.color(.paneDivider).setFill()
        NSRect(x: 0, y: top + Self.stripHeight - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Slack's closable Channels banner over Rooms' list: a navy band across the page with its title, paragraph and button,
/// and the × that closes it for good.
private final class DirectoriesRoomsBanner: NSView {
    /// Slack's banner measurements.
    enum Metrics {
        /// The words' inset from the column's leading edge.
        static let textInset: CGFloat = 32
        /// The title's baseline from the band's top.
        static let titleBaseline: CGFloat = 83
        /// The paragraph's first baseline from the band's top.
        static let bodyBaseline: CGFloat = 113.5
        /// The paragraph's line.
        static let bodyLine: CGFloat = 22.5
        /// The paragraph's widest.
        static let bodyWidth: CGFloat = 500
        /// Space between the paragraph's last baseline and the button.
        static let buttonGap: CGFloat = 21.5
        /// Space under the button.
        static let bottom: CGFloat = 61
        /// The close button's side.
        static let closeSide: CGFloat = 36
        /// The close button's inset from the band's top and trailing edge.
        static let closeInset: CGFloat = 16
        /// The close glyph's side.
        static let closeGlyph: CGFloat = 22
        /// The lines over and under the band.
        static let edge: CGFloat = 1
        /// The room a label leaves before its words.
        static let labelInset: CGFloat = 2
    }

    /// The title.
    private let title = NSTextField(labelWithString: "")
    /// The paragraph.
    private let body = NSTextField(wrappingLabelWithString: "")
    /// Create a room, where the account may make one.
    let button: SidebarOutlinedButton?
    /// The ×.
    let close = FormButton(
        image: SlackComposerGlyph.close.image(side: Metrics.closeGlyph), label: L10n.directoriesPageBannerClose(), ink: .directoryDetail, radius: 8)
    /// The page's content column, which the words follow.
    var column: (x: CGFloat, width: CGFloat) = (0, 0) {
        didSet { needsLayout = true }
    }

    /// A banner with Create a room where `creates`.
    init(creates: Bool) {
        button = creates ? SidebarOutlinedButton(title: L10n.directoriesPageBannerCreate(), size: .medium) : nil
        super.init(frame: .zero)
        title.attributedStringValue = Self.heading()
        title.maximumNumberOfLines = 1
        title.lineBreakMode = .byTruncatingTail
        title.cell?.wraps = false
        body.attributedStringValue = Self.paragraph()
        body.isSelectable = false
        close.toolTip = L10n.directoriesPageBannerClose()
        for view in [title, body, close] + [button].compactMap({ $0 }) {
            addSubview(view)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(L10n.directoriesPageBannerTitle())
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The title in its ink.
    private static func heading() -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: L10n.directoriesPageBannerTitle(), attributes: [
            .font: FabricFont.font(size: 22, weight: .black, design: .standard), .foregroundColor: FabricColor.color(.bodyText),
            .paragraphStyle: style,
        ])
    }

    /// The paragraph in its ink on Slack's lines.
    private static func paragraph() -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = Metrics.bodyLine
        style.maximumLineHeight = Metrics.bodyLine
        return NSAttributedString(string: L10n.directoriesPageBannerBody(), attributes: [
            .font: FabricFont.font(size: 15, weight: .regular, design: .standard), .foregroundColor: FabricColor.color(.directoryBannerText),
            .paragraphStyle: style,
        ])
    }

    /// The paragraph's width in `column`.
    private func bodyWidth(column: (x: CGFloat, width: CGFloat)) -> CGFloat {
        max(min(Metrics.bodyWidth, column.width - 2 * Metrics.textInset), 0)
    }

    /// The paragraph's lines at `width`.
    private func lines(at width: CGFloat) -> Int {
        body.preferredMaxLayoutWidth = width
        let height = body.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? Metrics.bodyLine
        return max(Int((height / Metrics.bodyLine).rounded()), 1)
    }

    /// The paragraph's last baseline from the band's top.
    private func lastBaseline(width: CGFloat) -> CGFloat {
        Metrics.bodyBaseline + CGFloat(lines(at: width) - 1) * Metrics.bodyLine
    }

    /// The heading needs its full line with an inset on both sides.
    func titleFits(in width: CGFloat) -> Bool {
        width >= title.intrinsicContentSize.width + 2 * Metrics.textInset
    }

    /// The band's height in a page `width` wide.
    func height(in width: CGFloat, column: (x: CGFloat, width: CGFloat)) -> CGFloat {
        let text = bodyWidth(column: column) + 2 * Metrics.labelInset
        let buttonHeight = button?.intrinsicContentSize.height ?? 0
        return lastBaseline(width: text) + (button == nil ? 0 : Metrics.buttonGap) + buttonHeight + Metrics.bottom
    }

    /// The words from the column's leading edge, the × at the trailing corner.
    override func layout() {
        super.layout()
        let x = column.x + Metrics.textInset - Metrics.labelInset
        let width = bodyWidth(column: column) + 2 * Metrics.labelInset
        let titleSize = title.intrinsicContentSize
        title.frame = NSRect(
            x: x, y: Metrics.titleBaseline - title.firstBaselineOffsetFromTop, width: min(titleSize.width.rounded(.up) + 1, max(bounds.width - x, 0)),
            height: titleSize.height)
        let lineCount = lines(at: width)
        body.frame = NSRect(
            x: x, y: Metrics.bodyBaseline - body.firstBaselineOffsetFromTop, width: width, height: CGFloat(lineCount) * Metrics.bodyLine + 2)
        if let button {
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: x + Metrics.labelInset, y: lastBaseline(width: width) + Metrics.buttonGap, width: size.width, height: size.height)
        }
        close.frame = NSRect(
            x: bounds.width - Metrics.closeInset - Metrics.closeSide, y: Metrics.closeInset, width: Metrics.closeSide, height: Metrics.closeSide)
    }

    /// The navy fill between its lines.
    override func draw(_ dirtyRect: NSRect) {
        FabricColor.color(.directoryBannerFill).setFill()
        bounds.fill()
        FabricColor.color(.directoryBannerEdge).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Metrics.edge).fill()
        NSRect(x: 0, y: bounds.height - Metrics.edge, width: bounds.width, height: Metrics.edge).fill()
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        body.attributedStringValue = Self.paragraph()
        title.attributedStringValue = Self.heading()
        needsDisplay = true
    }
}

/// Text drawn on a baseline, as the page's rows and cards draw their words.
@MainActor
private enum DirectoriesText {
    /// Draws `text` in `font` and `ink` from `x` on `baseline`, at most `width` wide, its tail cut; answers the width drawn.
    @discardableResult
    static func draw(_ text: String, font: NSFont, ink: NSColor, x: CGFloat, baseline: CGFloat, width: CGFloat) -> CGFloat {
        guard width > 0, !text.isEmpty else { return 0 }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let string = NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph])
        // AppKit's emoji fallback draws larger than Slack's at the same size, so emoji take a smaller face.
        if let emoji = NSFont(name: "AppleColorEmoji", size: font.pointSize * 0.83) {
            var offset = 0
            for character in text {
                let length = String(character).utf16.count
                if character.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation || $0.value == 0xFE0F }) {
                    string.addAttributes([.font: emoji, .baselineOffset: 1], range: NSRange(location: offset, length: length))
                }
                offset += length
            }
        }
        let rect = NSRect(x: x, y: baseline - font.ascender, width: width, height: ceil(font.ascender - font.descender))
        string.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        return min(ceil(string.size().width * 2) / 2, width)
    }

    /// Draws the template `image` in `ink` filling `rect`.
    static func draw(_ image: NSImage, ink: NSColor, in rect: NSRect) {
        ToolbarSearchField.tinted(image, ink).draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }
}

/// A Rooms row: the card's edges, the name line, the meta line and, under the pointer, View room and the row's button.
private final class DirectoriesRoomRowView: NSTableRowView, HoverLook {
    /// The reuse identifier.
    static let reuse = NSUserInterfaceItemIdentifier("directoriesPage.room")
    /// The corners of the card.
    static let radius: CGFloat = 12
    /// The name line's top.
    static let nameTop: CGFloat = 17
    /// The meta line's top.
    static let metaTop: CGFloat = 43.5
    /// The words' inset from the card's edges.
    static let inset: CGFloat = 17

    /// Most visible rows have no button. VoiceOver actions do not depend on mounting one.
    private var actionButton: SidebarOutlinedButton?
    /// The element VoiceOver reads and presses.
    private let pressTarget = RowPressTarget()
    /// The row shown.
    private var row: DirectoriesRoomRow?
    /// Whether the pointer is over the card.
    private var hovered = false
    /// Opens the row.
    var onPress: () -> Void = {}
    /// Presses the row's button.
    var onAction: () -> Void = {}

    /// The row's height.
    static func height(of row: DirectoriesRoomRow) -> CGFloat {
        (row.joined ? 79.5 : 75.75) + (row.place == .last || row.place == .alone ? 1 : 0)
    }

    /// An empty row.
    init() {
        super.init(frame: .zero)
        identifier = Self.reuse
        pressTarget.install(in: self)
        pressTarget.role = .button
        pressTarget.read = { [weak self] in self?.spoken }
        pressTarget.press = { [weak self] in
            self?.onPress()
            return true
        }
        pressTarget.actions = { [weak self] in self?.spokenActions }
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// The row's button as VoiceOver's Actions offer it, though it shows only under the pointer.
    private var spokenActions: [NSAccessibilityCustomAction]? {
        let title: String? =
            switch row?.action {
            case .join(true)?: FormsCopy.join
            case .view?: FormsCopy.view
            case .retry?: FormsCopy.tryAgain
            case .join(false)?, nil: nil
            }
        return title.map { title in
            [NSAccessibilityCustomAction(name: title) { [weak self] in
                self?.onAction()
                return true
            }]
        }
    }

    /// The row takes the press itself, so the table runs no tracking of its own.
    override func mouseDown(with event: NSEvent) {}

    /// A release over the card opens the row.
    override func mouseUp(with event: NSEvent) {
        if cardFrame.contains(convert(event.locationInWindow, from: nil)) { onPress() }
    }

    /// A press opens the row, as a click does.
    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }

    /// The card's part of the row.
    var cardFrame: NSRect {
        let column = DirectoriesPageLayout.column(in: bounds.width)
        return NSRect(x: column.x, y: 0, width: column.width, height: bounds.height)
    }

    /// What VoiceOver reads.
    private var spoken: String? {
        guard let row else { return nil }
        return ([row.name] + (row.joined ? [FormsCopy.joined] : []) + [row.detail.replacingOccurrences(of: DirectoriesRoomText.separator, with: ", ")])
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// Shows `row`.
    func show(_ row: DirectoriesRoomRow) {
        self.row = row
        updateHover()
        needsLayout = true
        needsDisplay = true
    }

    /// Shows or drops the hover look; the list's one tracker decides which row has it.
    func showHover(_ on: Bool) {
        guard on != hovered else { return }
        hovered = on
        updateHover()
        needsDisplay = true
    }

    /// The row's button under the pointer; Try Again always.
    private func updateHover() {
        let title: String? =
            switch row?.action {
            case .join?: hovered ? FormsCopy.join : nil
            case .view?: hovered ? FormsCopy.view : nil
            case .retry?: FormsCopy.tryAgain
            case nil: nil
            }
        guard let title else {
            actionButton?.isHidden = true
            return
        }
        if actionButton?.title != title {
            actionButton?.removeFromSuperview()
            let button = SidebarOutlinedButton(title: title, size: .medium)
            button.target = self
            button.action = #selector(actionPressed(_:))
            addSubview(button)
            actionButton = button
        }
        if case .join(let enabled)? = row?.action { actionButton?.isEnabled = enabled }
        actionButton?.isHidden = false
        needsLayout = true
    }

    /// The action is centred beside the two lines it belongs to.
    override func layout() {
        super.layout()
        guard let button = actionButton, !button.isHidden else { return }
        let card = cardFrame
        let width = max(button.intrinsicContentSize.width, 80)
        button.frame = NSRect(x: card.maxX - 16 - width, y: (card.midY - 18).rounded(), width: width, height: 36)
    }

    /// The card's edges and the row's words.
    override func drawBackground(in dirtyRect: NSRect) {
        guard let row else { return }
        let card = cardFrame
        let first = row.place == .alone || row.place == .first
        let last = row.place == .alone || row.place == .last
        let top: CGFloat = first ? Self.radius : 0
        let bottom: CGFloat = last ? Self.radius : 0
        let edges = NSBezierPath()
        edges.append(PageCardPath.make(card, top: top, bottom: bottom))
        edges.append(PageCardPath.make(
            NSRect(x: card.minX + 1, y: card.minY + 1, width: card.width - 2, height: card.height - 1 - (last ? 1 : 0)),
            top: max(top - 1, 0), bottom: max(bottom - 1, 0)))
        edges.windingRule = .evenOdd
        if hovered || isSelected {
            FabricColor.color(.directoryCardHoverWash).setFill()
            PageCardPath.make(card, top: top, bottom: bottom).fill()
        }
        FabricColor.color(.directoryRowEdge).setFill()
        edges.fill()
        drawWords(of: row, in: card)
    }

    /// The name line and the meta line.
    private func drawWords(of row: DirectoriesRoomRow, in card: NSRect) {
        let bold = FabricFont.font(size: 15, weight: .bold, design: .standard)
        let small = FabricFont.font(size: 13, weight: .regular, design: .standard)
        let smallBold = FabricFont.font(size: 13, weight: .bold, design: .standard)
        let detail = FabricColor.color(.directoryDetail)
        let buttonEdge = actionButton.flatMap { $0.isHidden ? nil : $0.frame.minX - 16 } ?? card.maxX - Self.inset
        var x = card.minX + Self.inset
        let nameBaseline = Self.nameTop + 17.055
        if case .notice = row.kind {} else {
            let glyph = row.locked ? SlackComposerGlyph.inlineLock.image(side: 15) : SlackComposerGlyph.inlineHash.image(side: 15)
            DirectoriesText.draw(glyph, ink: FabricColor.color(.bodyText), in: NSRect(x: x, y: Self.nameTop + 3.88, width: 15, height: 15))
            x = card.minX + 34
        }
        let suffix = hovered && !isNotice(row) ? L10n.directoriesPageViewRoom() : ""
        let suffixWidth = suffix.isEmpty ? 0 : ceil(NSAttributedString(string: suffix, attributes: [.font: small]).size().width) + 8
        let nameWidth = DirectoriesText.draw(row.name, font: bold, ink: FabricColor.color(.bodyText), x: x, baseline: nameBaseline, width: buttonEdge - x - suffixWidth)
        if !suffix.isEmpty {
            DirectoriesText.draw(suffix, font: small, ink: FabricColor.color(.metaText), x: x + nameWidth + 8, baseline: nameBaseline, width: suffixWidth - 8)
        }
        var metaX = card.minX + Self.inset
        let end = buttonEdge
        if row.joined {
            let green = FabricColor.color(.primaryGreen)
            let baseline = Self.metaTop + 14.33
            DirectoriesText.draw(SlackComposerGlyph.joinedCheck.image(side: 13), ink: green, in: NSRect(x: metaX, y: Self.metaTop + 3.5, width: 13, height: 13))
            metaX += 13 + 3.33
            metaX += DirectoriesText.draw(FormsCopy.joined, font: smallBold, ink: green, x: metaX, baseline: baseline, width: end - metaX)
            let rest = row.detail.isEmpty ? "" : DirectoriesRoomText.separator + row.detail
            // Slack sets the count and topic a little above Joined.
            DirectoriesText.draw(rest, font: small, ink: detail, x: metaX, baseline: baseline - 1.5, width: end - metaX)
        } else {
            DirectoriesText.draw(row.detail, font: small, ink: detail, x: metaX, baseline: Self.metaTop + 13.156, width: end - metaX)
        }
    }

    /// Whether `row` is a failed read's notice.
    private func isNotice(_ row: DirectoriesRoomRow) -> Bool {
        if case .notice = row.kind { return true }
        return false
    }

    /// Make the target of Return visible even when the mouse is over a different card.
    override func drawSelection(in dirtyRect: NSRect) {
        let ring = NSBezierPath(roundedRect: cardFrame.insetBy(dx: 2, dy: 2), xRadius: Self.radius - 2, yRadius: Self.radius - 2)
        ring.lineWidth = 2
        FabricColor.color(.accent).setStroke()
        ring.stroke()
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    /// The row's button.
    @objc private func actionPressed(_ sender: Any?) {
        onAction()
    }
}

/// People's cards in Slack's grid: as many columns as fit, the cards sharing the column's width.
private final class DirectoriesPeopleGridView: NSView {
    /// Between the cards.
    static let gap: CGFloat = 16
    /// A card's narrowest.
    static let narrowest: CGFloat = 168
    /// The words' band under a card's photo.
    static let infoHeight: CGFloat = 56

    /// The cards, one a person shown.
    private var cards: [DirectoriesPersonCardView] = []
    /// Receives Up from the first row of cards.
    var returnToSearch: () -> Void = {}

    /// Identifies the card holding the keyboard, if focus is still in this grid.
    var focusedPerson: UserId? {
        guard let card = FormKit.window(of: self)?.firstResponder as? DirectoriesPersonCardView, card.isDescendant(of: self) else { return nil }
        return card.person?.user
    }

    /// Brings an existing result into view and gives its card the keyboard.
    func focusCard(at index: Int) -> Bool {
        guard !showsLoading, !isHiddenOrHasHiddenAncestor, cards.indices.contains(index), let window = FormKit.window(of: self) else { return false }
        layoutSubtreeIfNeeded()
        let card = cards[index]
        guard window.makeFirstResponder(card) else { return false }
        card.scrollToVisible(card.bounds)
        return true
    }

    /// Moves by the current column count and clamps Down to the end of a short last row.
    func move(from card: DirectoriesPersonCardView, key: NSEvent.SpecialKey?) -> Bool {
        guard let index = cards.firstIndex(where: { $0 === card }) else { return false }
        let columns = Self.grid(in: bounds.width).columns
        let next: Int
        switch key {
        case .leftArrow: next = index - 1
        case .rightArrow: next = index + 1
        case .upArrow:
            guard index >= columns else {
                returnToSearch()
                return true
            }
            next = index - columns
        case .downArrow:
            guard (index / columns + 1) * columns < cards.count else { return true }
            next = min(index + columns, cards.count - 1)
        case .home: next = 0
        case .end: next = cards.count - 1
        default: return false
        }
        _ = focusCard(at: next)
        return true
    }
    /// The cards with an active photo binding.
    private var picturedCards = 0..<0
    /// Reuse the departing row's layers when scrolling or narrowing a search, without retaining anyone's photo.
    private var spareArt: [DirectoriesPersonArt] = []
    /// The skeleton cards shown before the first people arrive.
    private var loading: SkeletonPlaceholderView?
    /// How many skeleton cards stand in the grid.
    private static let loadingCards = 8
    /// Whether the skeleton cards stand in the grid's place.
    var showsLoading: Bool {
        loading != nil
    }

    /// Shows or takes away the skeleton cards: a still photo square and a pulsing name bar each.
    func showLoading(_ on: Bool) {
        guard on != (loading != nil) else { return }
        loading?.removeFromSuperview()
        loading = nil
        guard on else { return }
        let shown = SkeletonPlaceholderView(shapes: [], fade: .none, label: "", frame: bounds) { appearance in
            FabricColor.resolved(.skeleton, in: DesignAppearance(appearance)).color
        }
        shown.hideFromVoiceOver(because: .loading)
        addSubview(shown)
        loading = shown
        needsLayout = true
    }

    /// The skeleton cards' shapes on the grid of a view `width` wide.
    private static func loadingShapes(in width: CGFloat) -> [SkeletonPlaceholderShape] {
        let grid = grid(in: width)
        return (0..<loadingCards).flatMap { index -> [SkeletonPlaceholderShape] in
            let x = grid.x + CGFloat(index % grid.columns) * (grid.card + gap)
            let y = 1 + CGFloat(index / grid.columns) * (grid.card + infoHeight + gap)
            return [
                SkeletonPlaceholderShape(frame: CGRect(x: x, y: y, width: grid.card, height: grid.card), radius: DirectoriesPersonCardView.radius),
                SkeletonPlaceholderShape(frame: CGRect(x: x + 16, y: y + grid.card + 16, width: min(120, max(grid.card - 32, 0)), height: 8), radius: 4, pulses: true),
            ]
        }
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Shows `people`, each card opening its person through `open`.
    func show(
        _ people: [SearchPerson], own: UserId, presence: (UserId) -> DetailsMemberPresence?, photos: (any RoomAvatarImages)?,
        open: @escaping (SearchPerson) -> Void
    ) {
        if cards.count != people.count { needsLayout = true }
        if cards.count > people.count {
            for index in picturedCards where index >= people.count { recycleArt(at: index) }
            picturedCards = picturedCards.clamped(to: 0..<people.count)
            while cards.count > people.count { cards.removeLast().removeFromSuperview() }
        }
        while cards.count < people.count {
            let card = DirectoriesPersonCardView()
            card.grid = self
            cards.append(card)
            addSubview(card)
        }
        for (card, person) in zip(cards, people) {
            card.show(person, own: person.user == own, presence: presence(person.user)?.presence, photos: photos)
            card.onPress = { open(person) }
        }
    }

    /// Reads the cards' presence again.
    func refreshPresence(_ presence: (UserId) -> DetailsMemberPresence?) {
        for card in cards {
            card.showPresence(card.person.flatMap { presence($0.user)?.presence })
        }
    }

    /// The columns, the cards' width and the column's leading edge in a view `width` wide.
    private static func grid(in width: CGFloat) -> (columns: Int, card: CGFloat, x: CGFloat) {
        let column = DirectoriesPageLayout.column(in: width)
        let columns = max(1, Int((column.width + gap) / (narrowest + gap)))
        let card = (column.width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        return (columns, max(card, 0), column.x)
    }

    /// The height the cards take in a view `width` wide, with the room after the last row.
    func height(in width: CGFloat) -> CGFloat {
        let count = loading == nil ? cards.count : Self.loadingCards
        guard count > 0 else { return 0 }
        let grid = Self.grid(in: width)
        let rows = (count + grid.columns - 1) / grid.columns
        return 1 + CGFloat(rows) * (grid.card + Self.infoHeight + Self.gap) + 1
    }

    /// The cards on their grid, each frame reaching a point past the card for its ring.
    override func layout() {
        super.layout()
        if let loading {
            loading.frame = bounds
            loading.show(Self.loadingShapes(in: bounds.width), fade: .none)
        }
        let grid = Self.grid(in: bounds.width)
        for (index, card) in cards.enumerated() {
            let column = index % grid.columns
            let row = index / grid.columns
            let x = grid.x + CGFloat(column) * (grid.card + Self.gap)
            let y = 1 + CGFloat(row) * (grid.card + Self.infoHeight + Self.gap)
            let frame = NSRect(x: x - 1, y: y - 1, width: grid.card + 2, height: grid.card + Self.infoHeight + 2)
            if card.frame != frame { card.frame = frame }
        }
        refreshPhotoInterest()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshPhotoInterest()
    }

    /// Requests photos in the viewport and one row ahead or behind it.
    func refreshPhotoInterest() {
        let next: Range<Int>
        if loading == nil, FormKit.window(of: self) != nil, !isHiddenOrHasHiddenAncestor,
            let visible = enclosingScrollView?.documentVisibleRect, !visible.isEmpty
        {
            let grid = Self.grid(in: bounds.width)
            let rowHeight = grid.card + Self.infoHeight + Self.gap
            let start = min(cards.count, max(0, Int(floor(visible.minY / rowHeight)) - 1) * grid.columns)
            let end = min(cards.count, (Int(ceil(visible.maxY / rowHeight)) + 1) * grid.columns)
            next = start..<max(start, end)
        } else {
            next = 0..<0
        }
        guard next != picturedCards else { return }
        let previous = picturedCards
        picturedCards = next
        for index in previous where !next.contains(index) { recycleArt(at: index) }
        for index in next where !previous.contains(index) {
            cards[index].attach(spareArt.popLast() ?? DirectoriesPersonArt())
        }
    }

    /// Detach only the decorative views. Each result keeps its own accessibility and keyboard destination.
    private func recycleArt(at index: Int) {
        if let art = cards[index].detachArt(), spareArt.count < 32 { spareArt.append(art) }
    }
}

/// The expensive, non-interactive part of a card, needed only near the viewport.
private final class DirectoriesPersonArt {
    /// The photo's square, which clips it.
    let clip = NSView()
    /// The ring and the rounded corners, over the photo.
    let ring = DirectoriesPersonRingView()
    /// The photo, drawn past the clip so its own corners fall outside it.
    let picture = PersonPictureView(size: .avatar(0))

    /// Clip the photo at the top of the card.
    init() {
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        clip.layer?.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        clip.addSubview(picture)
    }
}

/// A person's card: the photo square on top, under it the name, "(you)" for the account's own and the presence dot.
private final class DirectoriesPersonCardView: KeyboardFocusScopeView, PointerHoverable {
    /// The layout that resolves arrow keys while this card has focus.
    weak var grid: DirectoriesPeopleGridView?
    /// The corners of the card and of the photo's top.
    static let radius: CGFloat = 8
    /// The photo's lower corners while hovered.
    static let hoverPhotoRadius: CGFloat = 4

    /// Offscreen results have no photo layers.
    private var art: DirectoriesPersonArt?
    /// The keyboard can move to a result before it scrolls into view.
    private var focused = false
    /// The person shown.
    private(set) var person: SearchPerson?
    /// Whether it is the account's own card.
    private var own = false
    /// Their presence.
    private var presence: DetailsPresence?
    /// The pictures' source.
    private weak var photos: (any RoomAvatarImages)?
    /// Opens the person.
    var onPress: () -> Void = {}
    /// The pointer's hover over the card.
    private let pointerHover = PointerHover(animates: false)
    /// Whether the pointer is over the card.
    private var hovered = false

    /// An empty card.
    init() {
        super.init(frame: .zero)
        pointerHover.install(on: self)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    /// Views are built in code only.
    required init?(coder: NSCoder) {
        nil
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// A new size lays the photo out again.
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsLayout = true
        art?.ring.needsDisplay = true
    }

    /// The card inside its ring.
    private var cardFrame: NSRect {
        bounds.insetBy(dx: 1, dy: 1)
    }

    /// Shows `person`; `own` marks the account's own card.
    func show(_ person: SearchPerson, own: Bool, presence: DetailsPresence?, photos: (any RoomAvatarImages)?) {
        showPresence(presence)
        guard person != self.person || own != self.own || photos !== self.photos else { return }
        self.person = person
        self.own = own
        self.photos = photos
        setAccessibilityLabel(own ? "\(person.name) \(L10n.directoriesPageYou())" : person.name)
        if let art { updatePhoto(in: art) }
        needsDisplay = true
    }

    /// Slack's hover: the card washed lighter and the photo's lower corners rounded.
    func pointerHoverChanged(_ hovered: Bool) {
        guard hovered != self.hovered else { return }
        self.hovered = hovered
        art?.clip.layer?.cornerRadius = hovered ? Self.hoverPhotoRadius : 0
        art?.ring.hovered = hovered
        needsDisplay = true
    }

    /// Shows `presence`.
    func showPresence(_ presence: DetailsPresence?) {
        guard presence != self.presence else { return }
        self.presence = presence
        setAccessibilityValue(presence?.shortText)
        needsDisplay = true
    }

    /// The photo square across the card's top.
    override func layout() {
        super.layout()
        if let art { updatePhoto(in: art) }
    }

    /// Apply the new card's state before returning a recycled layer to the screen.
    func attach(_ art: DirectoriesPersonArt) {
        self.art = art
        art.ring.focused = focused
        art.ring.hovered = hovered
        art.clip.layer?.cornerRadius = hovered ? Self.hoverPhotoRadius : 0
        addSubview(art.clip)
        addSubview(art.ring)
        updatePhoto(in: art)
    }

    /// End the observation and discard both the thumbnail and the fallback image.
    func detachArt() -> DirectoriesPersonArt? {
        guard let art else { return nil }
        self.art = nil
        art.picture.show(.unknown)
        art.clip.removeFromSuperview()
        art.ring.removeFromSuperview()
        return art
    }

    /// Resize the same layer without changing its decode demand until it crosses a thumbnail size.
    private func updatePhoto(in art: DirectoriesPersonArt) {
        guard let person else { return }
        let card = cardFrame
        let side = card.width.rounded()
        guard side > 0 else { return }
        art.clip.frame = NSRect(x: card.minX, y: card.minY, width: card.width, height: card.width)
        art.ring.frame = bounds
        let picture = art.picture
        let outset = ceil(FabricMetric.avatarRadius(side: side) * 0.4)
        let size = PersonPictureSize.avatar(side + 2 * outset)
        let pixels = [240, 480, 600].first { $0 >= size.pixels } ?? 960
        let origin = (card.width - size.side) / 2
        picture.pictureSize = size
        picture.frame = NSRect(x: origin, y: origin, width: size.side, height: size.side)
        picture.show(person: PersonPictureInput(user: person.user, photo: person.photo, lookupIfMissing: false), from: photos, pixels: pixels)
    }

    /// The fill, the photo's ground, and the name line.
    override func draw(_ dirtyRect: NSRect) {
        let card = cardFrame
        FabricColor.color(.cardBackground).setFill()
        NSBezierPath(roundedRect: card, xRadius: Self.radius, yRadius: Self.radius).fill()
        FabricColor.color(.directoryPhotoFill).setFill()
        PageCardPath.make(NSRect(x: card.minX, y: card.minY, width: card.width, height: card.width), top: Self.radius, bottom: 0).fill()
        if hovered {
            FabricColor.color(.directoryCardHoverWash).setFill()
            PageCardPath.make(NSRect(x: card.minX, y: card.minY + card.width, width: card.width, height: card.height - card.width), top: 0, bottom: Self.radius).fill()
        }
        guard let person else { return }
        let bold = FabricFont.font(size: 15, weight: .bold, design: .standard)
        let ink = FabricColor.color(.bodyText)
        let lineTop = card.minY + card.width + 10
        let baseline = lineTop + 16.555
        let you = own ? L10n.directoriesPageYou() : ""
        let youWidth = you.isEmpty ? 0 : ceil(NSAttributedString(string: you, attributes: [.font: bold]).size().width * 2) / 2 + 4
        let dot: CGFloat = presence == nil ? 0 : 20
        let x = card.minX + 16
        var end = x + DirectoriesText.draw(person.name, font: bold, ink: ink, x: x, baseline: baseline, width: card.width - 32 - youWidth - dot)
        if !you.isEmpty {
            end += 4
            end += DirectoriesText.draw(you, font: bold, ink: ink, x: end, baseline: baseline, width: youWidth)
        }
        if let presence {
            drawPresence(presence, centre: NSPoint(x: end + 10, y: lineTop + 11.38))
        }
    }

    /// Slack's dot: filled while active, a ring otherwise.
    private func drawPresence(_ presence: DetailsPresence, centre: NSPoint) {
        let dot = NSRect(x: centre.x - 4.5, y: centre.y - 4.5, width: 9, height: 9)
        if presence == .online {
            FabricColor.color(.directoryPresence).setFill()
            NSBezierPath(ovalIn: dot).fill()
        } else {
            FabricColor.color(.directoryDetail).setStroke()
            let ring = NSBezierPath(ovalIn: dot.insetBy(dx: 0.75, dy: 0.75))
            ring.lineWidth = 1.5
            ring.stroke()
        }
    }

    /// A click opens the person.
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPress() }
    }

    /// A person is a keyboard destination as well as a pointer target.
    override var acceptsFirstResponder: Bool { true }

    /// Shows the focus indicator when the keyboard enters this card.
    override func becomeFirstResponder() -> Bool {
        focused = true
        art?.ring.focused = true
        return true
    }

    /// Removes the indicator when a different card or the field takes focus.
    override func resignFirstResponder() -> Bool {
        focused = false
        art?.ring.focused = false
        return true
    }

    /// The grid is the second half of the search. Let people refine the query or start
    /// over from a result, even after dismissing a profile with Escape.
    private func searchEditor() -> NSTextView? {
        guard let window = FormKit.window(of: self), window.firstResponder === self else { return nil }
        grid?.returnToSearch()
        guard let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }

    /// Selects the search text so the next keystroke can replace the query.
    override func selectAll(_ sender: Any?) {
        searchEditor()?.selectAll(sender)
    }

    /// Opens a person once, moves among cards or resumes typing at the end of the search.
    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            if let key = event.charactersIgnoringModifiers, ["\r", "\u{3}", " "].contains(key) {
                if !event.isARepeat { onPress() }
                return
            }
            if grid?.move(from: self, key: event.specialKey) == true { return }
        }
        if event.modifierFlags.intersection([.command, .control, .function]).isEmpty,
            let text = event.characters, !text.isEmpty,
            text == "\u{7f}" || text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
            let editor = searchEditor()
        {
            editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            editor.keyDown(with: event)
            return
        }
        super.keyDown(with: event)
    }

    /// The cards take clicks themselves.
    override func mouseDown(with event: NSEvent) {}

    /// VoiceOver's press opens the person.
    override func accessibilityPerformPress() -> Bool {
        onPress()
        return true
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// A person card's ring and hover wash over its photo, with the page's ground outside the corners rounding its top.
private final class DirectoriesPersonRingView: NSView {
    /// Whether to distinguish keyboard focus from a pointer resting on another card.
    var focused = false {
        didSet { needsDisplay = true }
    }
    /// Whether the card is hovered, which washes the photo.
    var hovered = false {
        didSet { needsDisplay = true }
    }

    /// Top-left coordinates.
    override var isFlipped: Bool {
        true
    }

    /// Clicks go to the card.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    /// The ground outside the card's corners and the ring a point outside the card.
    override func draw(_ dirtyRect: NSRect) {
        let card = bounds.insetBy(dx: 1, dy: 1)
        let radius = DirectoriesPersonCardView.radius
        if hovered {
            FabricColor.color(.directoryCardHoverWash).setFill()
            NSRect(x: card.minX, y: card.minY, width: card.width, height: card.width).fill(using: .sourceOver)
        }
        let outside = NSBezierPath(rect: bounds)
        outside.append(NSBezierPath(roundedRect: bounds, xRadius: radius + 1, yRadius: radius + 1))
        outside.windingRule = .evenOdd
        FabricColor.color(.cardBackground).setFill()
        outside.fill()
        let ring = NSBezierPath(roundedRect: bounds, xRadius: radius + 1, yRadius: radius + 1)
        ring.append(NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius))
        ring.windingRule = .evenOdd
        FabricColor.color(.directoryCardEdge).setFill()
        ring.fill()
        if focused {
            FabricColor.color(.focusRing).setStroke()
            let focus = NSBezierPath(roundedRect: card, xRadius: radius, yRadius: radius)
            focus.lineWidth = ShellCardMetrics.directoryFocusWidth
            focus.stroke()
        }
    }

    /// Redraws in the new appearance.
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
