package import AppKit
package import FabricAccount
package import FabricCore
internal import FabricComponents
internal import FabricAPI
package import FabricE2EE
internal import FabricJSON
internal import FabricMedia
package import FabricNotify
package import FabricPresentation
internal import FabricProtocol
package import FabricStore
internal import FabricStrings
package import FabricSync
package import FabricUI

/// The details the window has open (DESIGN.md 3.13.1): the details sheet of a room, group or space with its window
/// and its member feed, or the profile panel of a one-to-one conversation in the right card slot; the facts they show,
/// followed while they are open (`DetailsWatch`), the pages pushed over them, and the photos they asked for.
///
/// An open reads the store before it shows anything, so it holds a ticket: a later open or a close takes a new one, and
/// a read that ends under an older ticket shows nothing. So a second ⌥⌘I while the first open reads closes instead of
/// opening a second sheet the window would queue behind the first.
@MainActor
package final class WindowDetails {
    /// The number of the last person page asked for; a page whose read or bound ends after a later one was asked for, or
    /// after it opened, does nothing (`MainWindowController.openPersonPanel`).
    var personOpening: UInt64 = 0
    /// The details sheet, while open.
    package internal(set) var sheet: DetailsSheetController?
    /// The sheet's window: attached to the main window on screen, kept for renders off screen.
    package internal(set) var sheetWindow: SheetWindow?
    /// The Members tab's feed.
    package internal(set) var feed: DetailsMembersFeed?
    /// The people the Members tab about to open lists alone (the composer's Show People…), taken by the tab's feed.
    var membersFilter: Set<UserId>?
    /// The profile panel, while open.
    package internal(set) var panel: ProfilePanelController?
    /// The person whose page the panel shows, when a user link or a profile card's View Profile opened it rather than
    /// a one-to-one conversation's details.
    var panelPerson: PanelPerson?
    /// The profile card a click on a person opened, while it is open.
    package internal(set) var card: ProfileCardController?
    /// The popover holding the card on screen.
    var cardPopover: CardPopover?
    /// The card's registration with its account's scope, whose one close path runs when the card's popover closes itself
    /// or the account leaves.
    var cardPresentation: AccountPresentation?
    /// The card's photo subscription, with the source to release it to.
    var cardPhoto: PersonPicture?
    /// The number of the latest profile card asked for: the store read of a card that lands after a later card was asked
    /// for shows nothing, so a quick second click never ends on the first person's card.
    var cardReading = 0
    /// The account and conversation the window was showing at the click.
    var cardOrigin: ProfileCardOrigin?
    /// The conversation the open details belong to.
    package internal(set) var room: RoomId?
    /// The account the open or opening details belong to.
    package internal(set) var account: AccountKey?
    /// The account session the open details belong to: another account may hold a conversation of the same ID.
    weak var owner: AccountSession?
    /// The open sheet's or panel's registration with its account's scope, which closes it when the account leaves.
    var presentation: AccountPresentation?
    /// The open still reading, registered with its account's scope, which gives it up when the account leaves.
    var openingPresentation: AccountPresentation?
    /// Stands in for the store's read of a room's details when the details open (`readDetails`): a test's way to make
    /// that read fail. Nil in the app, which reads the store.
    package var factsRead: (@MainActor (RoomId) async -> DetailsRoomFacts?)?
    /// The conversation whose details are being read before they open, if any.
    package internal(set) var opening: RoomId?
    /// The facts the open details show, as last read.
    package internal(set) var facts: DetailsRoomFacts?
    /// What the open details offer for the conversation theirs replaced, once read; nil while it is read.
    package internal(set) var earlierOffer: PredecessorOffer?
    /// The ticket of the latest open or close.
    var ticket = 0
    /// Follows the facts while details are open.
    package internal(set) var watch: DetailsWatch?
    /// Follows the room's settings while the sheet's Settings tab is open, so the tab shows what the room has now.
    package internal(set) var settingsWatch: RoomSettingsWatch?
    /// The person page shown in the sheet, whose photo arrives after it is pushed.
    weak var personPage: ProfileBodyView?
    /// The Encryption page, which follows the facts while it is pushed.
    package internal(set) weak var encryptionPage: DetailsCardsPageView?
    /// The shared list for the current person, from the profile opening through its disclosure.
    var shared: SharedConversationsFeed?
    /// Membership reads for the open details' moderation menus.
    var memberships: [DetailsModerationSubject: Membership] = [:]
    /// Moderation attempts still being recorded or awaiting the server's decision.
    var pendingModerations: Set<DetailsModerationSubject> = []
    /// Existing direct chats a guest can open from the details, once read for a person.
    var guestMessageAvailability: [UserId: Bool] = [:]
    /// People in an outstanding direct chat lookup.
    var guestMessageReads: Set<UserId> = []
    /// The number of the newest load of Room Settings' window cards, the only one that draws (`loadRoomAdmin`).
    var adminLoads = 0
    /// Runs when a load of Room Settings' window cards has read and before it draws, with its number: a test's way to
    /// hold one load while a newer one draws. Nil in the app.
    package var adminCardsRead: (@MainActor (Int) async -> Void)?
    /// The Add Conversations page, while it is pushed.
    package internal(set) weak var addPage: DetailsCardsPageView?
    /// The conversations the Add Conversations page offers.
    package internal(set) var addable: [DetailsConversationEntry] = []
    /// Runs when the Add Conversations page's read has read and before it shows: a test's way to hold one read while a
    /// newer page reads and shows. Nil in the app.
    package var addableRead: (@MainActor () async -> Void)?
    /// Follows the account's presence reports while the Members tab is open, so each member's dot follows them.
    var presenceWatch: EphemeralWatch?
    /// What the account's server lets it do to its users (`m.account_moderation`), for the menus' Server Administration.
    var administered: Set<ModerationKind> = []
    /// The Server Administration sheet shown, if any.
    package internal(set) var administration: ServerAdministrationSheet?
    /// Follows the account's presence reports while the profile panel is open, so its presence line and status follow.
    var panelPresence: EphemeralWatch?
    /// The time zones the people of the open panel or person page share, as read once each opened (3.13.13).
    var timeZones: [UserId: SharedTimeZone] = [:]
    /// Room Settings' directory switch: the server's last answer, a change being sent, and a refusal to say.
    var directory = DirectorySwitchState()
    /// The minute tick that keeps a shown Local Time line current, while a profile shows one (3.13.13).
    var localTimeTick: ModelTasks?
    /// Follows the person of the open panel or pushed person page: their name, photo and time zone changed on any device.
    package internal(set) var personWatch: PersonProfileWatch?
    /// The photos delivered so far: the room's avatar crop and the people's full photos.
    var images: [DetailsPhotoKey: CGImage] = [:]
    /// The server ACL Room Settings' Blocked Servers last showed, which an edit is judged against before it is asked.
    var shownACL: ServerACLDisplay?
    /// The blocked servers being unblocked, whose rows Blocked Servers marks as such until the server answered.
    var unblocking: Set<String> = []
    /// The rooms whose upgrade was confirmed and waits for the server: Upgrade Conversation says so, offering nothing.
    var upgrading: Set<RoomId> = []
    /// The Set Policy Server sheet shown, if any.
    package internal(set) var policySheet: PolicyServerSheet?
    /// Follows the room's members while the Set Policy Server sheet shows.
    var policySheetWatch: PolicySheetMembersWatch?
    /// The photos asked for.
    var requested: Set<DetailsPhotoKey> = []
    /// The photo subscriptions, each with the source to release it to.
    var photoObservations: [PersonPicture] = []

    /// Nothing open.
    init() {}

    /// What is open, for tests and diagnostics.
    package var form: DetailsForm {
        if sheet != nil {
            return .sheet
        }
        if panel != nil {
            return .panel
        }
        return .none
    }
}

/// The form the open details take (3.13.1).
nonisolated package enum DetailsForm: Sendable, Equatable {
    /// Nothing is open.
    case none
    /// The details sheet (a room, a group, a space).
    case sheet
    /// The profile panel (a one-to-one conversation).
    case panel
}

extension MainWindowController {
    /// ⌥⌘I: closes open details, or opens the shown conversation's in their form: the sheet for a room or a group, the
    /// profile panel for a one-to-one conversation; nothing over a preview or an invitation.
    func toggleConversationDetails() {
        if details.form != .none || details.opening != nil {
            closeDetails()
            return
        }
        openConversationDetails()
    }

    /// The window's menu items the sheet attached to the window now stands for, which stay as their responders answer
    /// them while every other window item is disabled under it (3.29.2's "Under a sheet"): View › Hide Details ⌥⌘I while
    /// the attached sheet is the details sheet, since ⌥⌘I toggles it (3.13); none under any other sheet or alert.
    var actionsOfTheAttachedSheet: Set<FabricMenuAction> {
        guard let window, let sheet = details.sheetWindow else {
            return []
        }
        let attached = window.attachedSheet ?? parts.sheets.holder(of: window).attachedSheet
        return attached === sheet ? [.toggleDetails] : []
    }

    /// The header's title and Conversation › Conversation Details…: opens the shown conversation's details in their form,
    /// and leaves them as they are when they are open or opening already (3.7.1 item 4); nothing over a preview or an
    /// invitation. With `tab`, the sheet opens on that tab, and the conversation's sheet, when open, turns to it: the
    /// facepile opens the Members tab (3.7.2, 3.13.1). A one-to-one conversation's profile panel has no tabs. With
    /// `membersOnly`, a sheet this opens lists only those people on its Members tab (Show Devices…).
    package func openConversationDetails(tab: DetailsTab? = nil, membersOnly: Set<UserId>? = nil) {
        guard let session, let room = session.shownRoom, details.opening != room else {
            return
        }
        if details.room == room, details.form != .none {
            if let tab {
                details.sheet?.select(tab)
            }
            return
        }
        switch conversation {
        case .joined, .held: openDetails(of: room, in: session, tab: tab ?? .about, membersOnly: membersOnly)
        case .invited, .none: return
        }
    }

    /// How many people of the shown conversation have devices they have not verified, as the window last read its trust.
    var unverifiedPeopleCount: Int {
        timeline.model?.trust?.state.unverifiedPeople.count ?? 0
    }

    /// The names of each person's devices they have not verified in `trust`, the shown conversation's, by person.
    static func unverifiedDeviceNames(in trust: ConversationTrust?) -> [UserId: [String]] {
        Dictionary((trust?.unverifiedPeople ?? []).map { ($0.user, $0.deviceNames) }, uniquingKeysWith: { first, _ in first })
    }

    /// The header's facepile (3.7.2): the shown conversation's details sheet on its Members tab, which it never closes.
    func showDetailsMembers() {
        openConversationDetails(tab: .members)
    }

    /// The composer's Show Devices… and the Encryption page's count (DESIGN 3.11.8): the shown conversation's Members tab
    /// listing only `people`, the people with devices they have not verified, each row naming those devices, under the
    /// line that says only they can verify them and lists everyone again; in the open sheet when it is.
    package func showMembers(withUnverifiedDevices people: [UserId]) {
        let only = Set(people)
        if let feed = details.feed, details.room == session?.shownRoom {
            feed.only = only
            details.sheet?.select(.members)
            return
        }
        openConversationDetails(tab: .members, membersOnly: only)
    }

    /// Whether View › Show Details applies (3.13.1): while details are open or opening, which it closes, or while a
    /// joined or held conversation is shown; not with none shown, nor over an invitation or a preview.
    var offersDetails: Bool {
        details.form != .none || details.opening != nil || showsConversationWithDetails
    }

    /// Whether the window shows a conversation that has details: a joined or held one, not an invitation or a preview.
    var showsConversationWithDetails: Bool {
        guard session?.shownRoom != nil else {
            return false
        }
        switch conversation {
        case .joined, .held: return true
        case .invited, .none: return false
        }
    }

    /// Space Details… on a space of the shown account (the space tile's menu, [S5]): the space's details sheet, which
    /// closes when the account leaves, as every details sheet does.
    package func showSpaceDetails(_ space: RoomId) {
        guard let session else {
            return
        }
        closeDetails()
        openDetails(of: space, in: session, shownOnly: false)
    }

    /// Reads `room`'s facts and opens its details in their form, a sheet on `tab` where it has one; with `shownOnly`,
    /// only while `room` is still shown; `then` runs on the sheet once it is open (the space menu's Add Conversations…);
    /// with `membersOnly`, the Members tab lists only those people (Show Devices…). Whatever was open closes first, the
    /// filter set before this open with it; the open holds a ticket, and shows nothing once a later open or a close took
    /// another.
    func openDetails(
        of room: RoomId, in session: AccountSession, shownOnly: Bool = true, tab: DetailsTab = .about, then command: DetailsCommand? = nil,
        membersOnly: Set<UserId>? = nil
    ) {
        closeDetails()
        details.membersFilter = membersOnly
        let ticket = details.ticket
        let opening = session.ui.own(.work) { [weak self] in
            guard let self, self.details.ticket == ticket else {
                return
            }
            self.closeDetails()
        }
        guard let opening else {
            return
        }
        details.opening = room
        details.account = session.surface.key
        details.openingPresentation = opening
        let readers = session.surface.readers
        let user = session.surface.account.userId
        let factsRead = details.factsRead
        session.ui.spawn { [weak self, weak session] ui in
            let facts: DetailsRoomFacts? =
                if let factsRead {
                    await factsRead(room)
                } else {
                    await Self.readDetails(of: room, for: user, readers: readers)
                }
            guard let self, self.details.ticket == ticket else {
                return
            }
            guard let session, self.session === session, !shownOnly || session.shownRoom == room else {
                self.endOpening()
                return
            }
            guard let facts else {
                // The store could not be read: the click is answered in words, never by details that do not open (the
                // once-and-order audit's Y-39).
                self.endOpening()
                ui.inform(L10n.detailsUnreadable(), on: self.window)
                return
            }
            if let peer = Self.directPeer(of: facts) {
                self.endOpening()
                self.openProfilePanel(of: peer, in: room, facts: facts, session: session)
                return
            }
            let settings = await self.settingsForm(of: room, facts: facts, session: session)
            // The Members tab's first page is read before the sheet appears, led by the people the tab leads with, so
            // the sheet's first frame lists them instead of an empty tab that fills a frame later.
            let members = facts.isSpace ? nil : self.memberList(of: room, facts: facts, in: session)
            await members?.firstRead()
            guard self.details.ticket == ticket else {
                return
            }
            self.endOpening()
            guard self.session === session, !shownOnly || session.shownRoom == room else {
                return
            }
            self.openSheet(of: room, facts: facts, settings: settings, members: members, tab: tab, session: session)
            if let settingsTab = settings?.controller as? RoomSettingsTabController {
                settingsTab.roomRules = facts.capabilities
                settingsTab.onShown = { [weak self, weak settingsTab, weak session] in
                    guard let self, let settingsTab, let session, self.details.room == room else {
                        return
                    }
                    self.readDirectoryListing(of: room, into: settingsTab, session: session)
                }
                self.loadRoomAdmin(into: settingsTab, room: room, session: session)
            }
            if let command, self.details.sheet != nil {
                self.handleDetails(command, room: room)
            }
        }
    }

    /// The open's read ended: it no longer waits, and its account's scope forgets it.
    private func endOpening() {
        details.opening = nil
        details.openingPresentation?.end()
        details.openingPresentation = nil
    }

    /// The Settings tab's form (3.13.9): [S18]'s Room Settings over the room's stored settings, where the user may change
    /// something there; nil where the tab is absent or the settings cannot be read.
    private func settingsForm(of room: RoomId, facts: DetailsRoomFacts, session: AccountSession) async -> DetailsSettingsForm? {
        guard DetailsPlan.settingsTab(facts: facts, account: session.capabilities.current) != nil else {
            return nil
        }
        let forms = session.surface.forms
        let reading = await forms.currentSettings(of: room)
        let joinRules = await forms.joinRules(of: room)
        guard case .settings(let settings) = reading else {
            return nil
        }
        let model = RoomSettingsModel(
            room: room, settings: settings, joinRules: joinRules, editor: forms.settings, capabilities: session.capabilities,
            server: session.surface.account.userId.server.rawValue, time: parts.time)
        return DetailsSettingsForm(controller: FormHosting.roomSettings(model, chooser: parts.chooser), model: model, read: settings)
    }

    /// The name the details show for `room`: its summary's display name as the list formats it, read with `facts`,
    /// whatever page, space or view the list shows; else the list's title for it; else its ID.
    func detailsName(of room: RoomId, facts: DetailsRoomFacts?, in session: AccountSession) -> String {
        if let name = facts?.name {
            return RoomListText.title(RoomTitle(name, locale: parts.locale), locale: parts.locale)
        }
        if let item = session.list.displayed.first(where: { $0.id == room }) {
            return RoomListText.title(item.title, locale: parts.locale)
        }
        return room.rawValue
    }

    /// The other person of a one-to-one conversation (DC 9.5): a conversation the summary lists as direct, of the user
    /// and exactly one other joined member, as `facts` read it.
    nonisolated static func directPeer(of facts: DetailsRoomFacts) -> UserId? {
        guard !facts.isSpace, facts.directness == .direct else {
            return nil
        }
        return facts.peer?.user
    }

    /// Opens the details sheet of `room` on `tab` (About where the sheet has no such tab), one of the account's sheets:
    /// it ends when the account leaves, and nothing opens once it left.
    private func openSheet(
        of room: RoomId, facts: DetailsRoomFacts, settings: DetailsSettingsForm?, members model: MemberListModel?, tab: DetailsTab, session: AccountSession
    ) {
        let content = sheetContent(of: room, facts: facts, members: nil, settings: settings != nil, in: session)
        let sheet = DetailsSheetController(content: content, tab: tab, settings: settings?.controller) {
            [weak self] command in
            self?.handleDetails(command, room: room)
        }
        let toasts = Self.toastSchedule(on: tasks, time: parts.time)
        sheet.schedule = { duration, fire in toasts(duration, fire) }
        let height = window?.frame.height ?? DetailsMetrics.sheetMaxHeight + DetailsMetrics.sheetWindowMargin
        let sheetWindow = sheet.makeWindow(windowHeight: height)
        if let window {
            sheet.follow(parent: window)
        }
        _ = sheet.view
        sheet.members.avatars = session.avatars
        // The feed takes everything that shapes a row (presence, trust, the filter) before it hands on its first rows,
        // which the sheet shows before it appears: no row is drawn again a frame later for a dot or a seal.
        let feed = model.map { membersFeed(of: $0, room: room, facts: facts, sheet: sheet, session: session) }
        feed?.showNow()
        let slot = PresentationSlot()
        slot.presentation = session.ui.attach(sheetWindow, to: window, as: .detailsSheet) { [weak self] in
            guard let self, let shown = slot.presentation, self.details.presentation === shown else {
                return
            }
            self.closeDetails()
        }
        guard let presentation = slot.presentation else {
            return
        }
        details.room = room
        details.account = session.surface.key
        details.owner = session
        details.facts = facts
        details.presentation = presentation
        details.sheet = sheet
        details.sheetWindow = sheetWindow
        if let feed {
            if let shown = feed.shown {
                readGuestMessageAvailability(for: Set(shown.groups.flatMap(\.members).map(\.id)), in: session)
            }
            details.presenceWatch = EphemeralWatch(session: session) { [weak self, weak feed, weak session] in
                feed?.presenceChanged()
                if let self, let session, self.session === session {
                    self.refreshPersonPage(in: session)
                }
            }
            details.feed = feed
        }
        requestRoomPhoto(facts, in: session)
        readServerAdministration(in: session)
        details.watch = DetailsWatch(session: session, room: room, first: facts) { [weak self] facts in
            self?.detailsChanged(facts, of: room)
        }
        if facts.earlier != nil {
            readEarlierOffer(of: room, in: session)
        }
        details.settingsWatch = settings.map { form in
            RoomSettingsWatch(session: session, room: room, model: form.model, first: form.read) {
                [weak self, weak tab = form.controller as? RoomSettingsTabController, weak session] in
                guard let self, let session, let tab, self.details.room == room else {
                    return
                }
                self.loadRoomAdmin(into: tab, room: room, session: session)
            }
        }
    }

    /// The member list of `room`'s Members tab, led by the people the tab leads with (`DetailsMembersFeed.privileged`),
    /// so its first read is already the page the tab shows.
    private func memberList(of room: RoomId, facts: DetailsRoomFacts, in session: AccountSession) -> MemberListModel {
        let model = MemberListModel(
            room: room, own: session.surface.account.userId, reader: session.surface.readers, feed: session.surface.feed, scheduler: scheduler, loading: session.surface.memberLoading)
        model.lead(DetailsMembersFeed.privileged(memberFacts(facts, in: session)))
        return model
    }

    /// The Members tab's feed of `model` for `sheet`, with everything that shapes a row: presence, trust, the devices not
    /// verified and the filter the open asked for. Its rows go to the sheet's Members tab and to the About tab's count.
    private func membersFeed(
        of model: MemberListModel, room: RoomId, facts: DetailsRoomFacts, sheet: DetailsSheetController, session: AccountSession
    ) -> DetailsMembersFeed {
        let requestClock = parts.echoClock
        let requestStyle = RelativeTimeStyle(formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: parts.locale))
        let feed = DetailsMembersFeed(
            model: model, facts: memberFacts(facts, in: session), scheduler: scheduler, clock: parts.time.continuous,
            requestTime: { requestStyle.listTime(of: $0, now: TimeFormatter.date(of: requestClock.now())) }
        ) {
            [weak self, weak sheet, weak session] rows in
            guard let self, let sheet, let session else {
                return
            }
            // Before the sheet appears the window's details hold no facts yet: the open's own are the room's then.
            let current = self.details.room == room ? self.details.facts ?? facts : facts
            sheet.showMembers(rows)
            sheet.show(self.sheetContent(of: room, facts: current, members: rows, settings: sheet.settings != nil, in: session))
            if self.details.sheet === sheet {
                self.readGuestMessageAvailability(for: Set(rows.groups.flatMap(\.members).map(\.id)), in: session)
            }
        }
        sheet.members.onNearEnd = { [weak feed] in feed?.loadMore() }
        sheet.members.onRetry = { [weak feed] in feed?.retry() }
        sheet.members.onFind = { [weak feed] text in feed?.find(text) }
        sheet.members.memberMenu = { [weak self] user in self?.memberMenu(of: user, in: room) }
        feed.withoutKeys = { [weak self] in
            let names = Self.unverifiedDeviceNames(in: self?.timeline.model?.trust?.state)
            return { names[$0] ?? [] }
        }
        feed.only = details.membersFilter
        details.membersFilter = nil
        sheet.members.onShowEveryone = { [weak feed] in feed?.only = nil }
        feed.presence = Self.memberPresence(in: session)
        feed.verified = { [weak self] in
            let trust = self?.peopleTrust
            return { user in trust?.trust(of: user).isVerified ?? false }
        }
        return feed
    }

    /// The sheet's content for `facts`, with the room's photo once it arrived.
    private func sheetContent(of room: RoomId, facts: DetailsRoomFacts, members: DetailsMembersContent?, settings: Bool, in session: AccountSession)
        -> DetailsSheetContent
    {
        let photo = facts.avatar.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .crop)] }
        return DetailsPlan.sheet(
            name: detailsName(of: room, facts: facts, in: session), room: room, facts: facts, access: headerFacts?.access ?? .restricted,
            account: session.capabilities.current, isGroup: facts.directness == .direct, members: members, settingsForm: settings, photo: photo,
            switches: switches(of: room, facts: facts, in: session), earlier: details.earlierOffer)
    }

    /// The switches of `room` as its details show them: the conversation's own value where it was turned, else Send Read
    /// Receipts follows the account's receipt choice and Show Joins and Leaves is on.
    func switches(of room: RoomId, facts: DetailsRoomFacts, in session: AccountSession) -> DetailsSwitches {
        let key = session.surface.key
        return DetailsSwitches(
            readReceipts: parts.conversations.value(.readReceipts, of: room, account: key) ?? facts.accountSendsReceipts,
            joinsAndLeaves: parts.conversations.value(.joinsAndLeaves, of: room, account: key) ?? true, activityOffered: parts.conversationActivityOffered)
    }

    /// What the Members tab reads besides the members, from `facts`.
    private func memberFacts(_ facts: DetailsRoomFacts, in session: AccountSession) -> DetailsMemberFacts {
        DetailsMemberFacts(
            own: session.surface.account.userId, canInvite: DetailsPlan.canInvite(facts: facts, account: session.capabilities.current),
            capabilities: facts.capabilities, knownJoined: facts.joinedCount)
    }

    /// Opens the profile panel of `peer` for the one-to-one conversation `room` in the right card slot, registered with
    /// the account's scope, which closes it when the account leaves.
    private func openProfilePanel(of peer: UserId, in room: RoomId, facts: DetailsRoomFacts, session: AccountSession) {
        let slot = PresentationSlot()
        slot.presentation = session.ui.own(.profilePanel) { [weak self] in
            guard let self, let shown = slot.presentation, self.details.presentation === shown else {
                return
            }
            self.closeDetails()
        }
        guard let presentation = slot.presentation else {
            return
        }
        details.room = room
        details.account = session.surface.key
        details.owner = session
        details.facts = facts
        details.presentation = presentation
        prepareSharedConversations(with: peer, in: session)
        let panel = ProfilePanelController(
            content: panelContent(of: peer, in: room, facts: facts, session: session), embedsHeader: false,
            focusConversation: profileConversationFocus(in: room, session: session)
        ) {
            [weak self] command in
            self?.handleDetails(command, room: room)
        }
        panel.body.overflowMenu = { [weak self] in
            self?.personMenu(of: peer, in: room)
        }
        panel.body.callMenu = { [weak self] in
            self?.callMenu()
        }
        details.panel = panel
        releaseThreadForOtherContent()
        inspector.show(.profile(peer), controller: panel)
        sideCard.slots.fill(.header, with: panel.headerController)
        split.showRightCard(true)
        followPanelPresence(of: peer, in: session)
        readServerAdministration(in: session)
        readTimeZone(of: peer, in: session)
        if let photo = facts.peer?.avatar {
            requestProfilePhoto(photo, in: session)
        }
        details.watch = DetailsWatch(session: session, room: room, first: facts) { [weak self] facts in
            self?.detailsChanged(facts, of: room)
        }
    }

    /// Names a profile's source conversation using the same name and kind as the conversation header.
    func profileContext(in room: RoomId) -> ProfileContext? {
        guard let shown = header.content, shown.conversation == room.rawValue else {
            return nil
        }
        switch shown.kind {
        case .person: return .person(shown.name)
        case .publicRoom: return .room(name: shown.name, isPublic: true)
        case .privateRoom: return .room(name: shown.name, isPublic: false)
        }
    }

    /// A context link can return to the composer only while its conversation and account still own the panel.
    func profileConversationFocus(in room: RoomId, session: AccountSession) -> (@MainActor () -> Void)? {
        guard session.shownRoom == room, pane.composer != nil else {
            return nil
        }
        return { [weak self, weak session] in
            guard let self, let session, self.session === session, session.shownRoom == room else {
                return
            }
            self.showMessagesTab()
            self.focus.focus(.mainComposer(room))
        }
    }

    /// The panel's content for `facts`, with the person's photo once it arrived: the person by their own name, the
    /// conversation by its name in the context row.
    private func panelContent(of peer: UserId, in room: RoomId, facts: DetailsRoomFacts, session: AccountSession) -> ProfileContent {
        let photo = facts.peer?.avatar.flatMap { details.images[DetailsPhotoKey(uri: $0, size: .full)] }
        let presence = Self.profilePresence(of: peer, in: session)
        return DetailsPlan.profile(
            of: peer, name: facts.peer?.name ?? peer.rawValue, conversation: detailsName(of: room, facts: facts, in: session), facts: facts,
            account: session.capabilities.current, photo: photo, switches: switches(of: room, facts: facts, in: session),
            call: profileCall(of: room, in: session), presence: presence.line, status: presence.status, localTime: localTime(of: peer),
            trust: trust(of: peer)).with(sharedConversationsCount: sharedConversationsCount(for: peer))
    }

    /// The trust of `person` as the window last read it from EI (3.14.5): unverified until read.
    func trust(of person: UserId) -> PersonTrust {
        peopleTrust?.trust(of: person) ?? .unverified
    }

    /// The panel's call split button state: the header's, whose call facts are the shown conversation's; none for
    /// another conversation's panel.
    private func profileCall(of room: RoomId, in session: AccountSession) -> CallToolbarItem {
        session.shownRoom == room ? drawnCallItem : .hidden
    }

    /// The window's call facts changed (a call rang, started or ended; the connection, the user's power or the room's
    /// members moved): the open profile panel's call split button takes the header's new state. Once a third member has
    /// joined, the conversation has no sole other person to draw the panel again from, so the panel keeps its person
    /// and only its call button follows: the in-call state while the call lasts, and no button once it ended (3.25.1).
    /// A person page (a user link's or a profile card's View Profile) belongs to no call and is left as it is.
    func refreshProfileCall() {
        guard let session, let room = details.room, let panel = details.panel, details.panelPerson == nil else {
            return
        }
        let call = profileCall(of: room, in: session)
        guard panel.content.call != call else {
            return
        }
        if let facts = details.facts, let peer = Self.directPeer(of: facts) {
            panel.show(panelContent(of: peer, in: room, facts: facts, session: session))
        } else {
            panel.show(panel.content.with(call: call))
        }
    }

    /// The open details' facts changed (a commit: the favourite, the notification level, the room's power, name or
    /// encryption): the sheet's pills and cards, the Members tab's roles and gates, the panel and the Encryption page
    /// follow. Facts read for another conversation than the open one, by a watch that outlived its details, change
    /// nothing.
    package func detailsChanged(_ facts: DetailsRoomFacts, of room: RoomId) {
        guard let session, details.room == room else {
            return
        }
        let rulesBefore = details.facts?.capabilities
        let earlierBefore = details.facts?.earlier
        details.facts = facts
        activityLinesChanged(facts, of: room)
        if facts.earlier != nil, facts.earlier != earlierBefore, details.sheet != nil {
            readEarlierOffer(of: room, in: session)
        }
        redrawDetails(in: session)
        // The Settings tab's controls follow the room's rules: a power-level change while it is open redraws them, and
        // the Permissions, Roles, Addresses and Upgrade cards are read again.
        if let settingsTab = details.sheet?.settings as? RoomSettingsTabController {
            settingsTab.roomRules = facts.capabilities
            if rulesBefore != facts.capabilities {
                loadRoomAdmin(into: settingsTab, room: room, session: session)
            }
        }
        if details.sheet != nil {
            details.feed?.facts = memberFacts(facts, in: session)
            requestRoomPhoto(facts, in: session)
        }
        if details.panel != nil, let photo = facts.peer?.avatar {
            requestProfilePhoto(photo, in: session)
        }
        details.encryptionPage?.show(DetailsPlan.encryptionCards(facts: facts, account: session.capabilities.current, unverifiedPeople: unverifiedPeopleCount))
    }

    /// Draws the open sheet or panel again from the facts last read: after a commit, a photo, or a switch turned here. A
    /// person page in the panel needs no conversation, since it shows none.
    func redrawDetails(in session: AccountSession) {
        if let panel = details.panel, let person = details.panelPerson {
            panel.show(personPanelContent(of: person.user, name: person.name, in: session))
            return
        }
        guard let room = details.room, let facts = details.facts else {
            return
        }
        if let sheet = details.sheet {
            sheet.show(sheetContent(of: room, facts: facts, members: details.feed?.shown, settings: sheet.settings != nil, in: session))
        }
        if let panel = details.panel, let peer = Self.directPeer(of: facts) {
            panel.show(panelContent(of: peer, in: room, facts: facts, session: session))
        }
    }

    /// Asks for the room's avatar at the Name row's size, unless it is already here.
    private func requestRoomPhoto(_ facts: DetailsRoomFacts, in session: AccountSession) {
        guard let uri = facts.avatar else {
            return
        }
        requestPhoto(DetailsPhotoKey(uri: uri, size: .crop), from: session.avatars, pixels: DetailsMetrics.identityAvatar)
    }

    /// Asks for a person's full photo at the profile photo's size, unless it is already here, through `session`'s own
    /// photos: the account that shows the person fetches it.
    func requestProfilePhoto(_ uri: MxcUri, in session: AccountSession) {
        requestPhoto(DetailsPhotoKey(uri: uri, size: .full), from: session.profilePhotos, pixels: DetailsMetrics.photoMaximum)
    }

    /// Subscribes to `key`'s image at `side` points from `source`; each delivery is kept and shown in the details open,
    /// while the details it was asked for stay open (a person page in the panel may belong to no conversation).
    private func requestPhoto(_ key: DetailsPhotoKey, from source: any RoomAvatarImages, pixels side: CGFloat) {
        guard details.form != .none, details.requested.insert(key).inserted else {
            return
        }
        let ticket = details.ticket
        let pixels = Int((side * (window?.backingScaleFactor ?? 2)).rounded(.up))
        let picture = PersonPicture()
        details.photoObservations.append(picture)
        picture.changed = { [weak self] state in
            guard let self, self.details.ticket == ticket, let image = state.pixels else {
                return
            }
            self.details.images[key] = image
            if case .photo = state {
                self.photoArrived()
            }
        }
        picture.observe(key.uri, pixels: pixels, from: source)
    }

    /// A photo arrived: the details showing it are drawn again.
    private func photoArrived() {
        guard let session else {
            return
        }
        redrawDetails(in: session)
        if let page = details.personPage, let user = try? UserId(page.content.userID),
            let photo = details.feed?.shown?.groups.flatMap(\.members).first(where: { $0.id == user })?.photo,
            let image = details.images[DetailsPhotoKey(uri: photo, size: .full)]
        {
            page.show(page.content.with(photo: .photo(image)))
        }
    }

    /// Closes the open sheet or panel, and gives up an open still reading; their account's scope forgets them. A sheet still
    /// queued behind another of the window's sheets (an alert that was up when it began) ends too, so it never shows
    /// later with no details behind it.
    func closeDetails() {
        details.ticket &+= 1
        endOpening()
        details.presentation?.end()
        details.presentation = nil
        if let sheetWindow = details.sheetWindow, let window {
            AccountUIScope.end(sheetWindow, on: window)
        }
        details.sheet?.members.releasePhotos()
        details.sheet = nil
        details.sheetWindow = nil
        details.feed = nil
        details.membersFilter = nil
        if details.panel != nil {
            split.showRightCard(false)
            details.panel = nil
            sideCard.slots.clear(.header)
            inspector.clear()
        }
        endDetails()
        closePromptsOfAnotherConversation()
    }

    /// Ends what the open details followed: the watch, the pages, the photos, the facts.
    private func endDetails() {
        details.presenceWatch = nil
        details.administered = []
        details.administration = nil
        details.panelPresence = nil
        details.timeZones = [:]
        details.directory = DirectorySwitchState()
        details.localTimeTick = nil
        details.personWatch = nil
        details.owner?.personActivated = nil
        details.room = nil
        details.account = nil
        details.panelPerson = nil
        details.owner = nil
        details.facts = nil
        details.earlierOffer = nil
        details.watch = nil
        details.settingsWatch = nil
        details.personPage = nil
        details.memberships.removeAll()
        details.guestMessageAvailability.removeAll()
        details.guestMessageReads.removeAll()
        details.encryptionPage = nil
        details.shared = nil
        details.addPage = nil
        details.addable = []
        for picture in details.photoObservations {
            picture.cancel()
        }
        details.photoObservations = []
        details.images = [:]
        details.shownACL = nil
        details.unblocking = []
        details.policySheet = nil
        details.policySheetWatch = nil
        details.requested = []
    }

    /// The right card takes other content: the profile panel gives up the card's header slot.
    func yieldProfilePanel() {
        guard details.panel != nil else {
            return
        }
        details.panel = nil
        details.presentation?.end()
        details.presentation = nil
        sideCard.slots.clear(.header)
        endDetails()
    }

    /// Another conversation was selected: the details of the one they belong to close (3.13.3), and so do the details
    /// of another account than the one shown, a space's included, whatever room they name (two accounts can share one).
    func closeDetailsOfAnotherConversation() {
        if let origin = details.cardOrigin, origin.account != session?.surface.key || origin.room != session?.shownRoom {
            closeProfileCard()
        }
        guard details.form != .none else {
            return
        }
        if details.owner !== session || details.account != session?.surface.key {
            closeDetails()
            return
        }
        guard let room = details.room, session?.shownRoom != room else {
            return
        }
        if details.sheet != nil, details.sheet?.content.kind != nil, case .space = details.sheet?.content.kind {
            return
        }
        closeDetails()
    }

    /// The facts the details read in one snapshot; nil when the store cannot be read. Nothing here walks the room's
    /// member index: the joined count is counted through its index (with the server's count while the list is lazily
    /// loaded), and the other person of a two-member conversation is found through it in at most two rows.
    nonisolated static func readDetails(of room: RoomId, for user: UserId, readers: ReaderPool) async -> DetailsRoomFacts? {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> DetailsRoomFacts in
                var peer: DetailsPeer?
                if let other = try ConversationMenuReads.soleOtherJoined(in: room, besides: user, in: snapshot) {
                    peer = try Self.peer(other, of: room, facts: facts, in: snapshot)
                }
                let avatar = try Self.text("m.room.avatar", member: "url", of: room, facts: facts, in: snapshot)
                let topic = try Self.topic(of: room, facts: facts, in: snapshot)
                let alias = try Self.text("m.room.canonical_alias", member: "alias", of: room, facts: facts, in: snapshot)
                let encryption: DetailsEncryption
                switch try facts.encryption(of: room, in: snapshot) {
                case .encrypted: encryption = .encrypted(historyShared: try facts.historySharing(of: room, in: snapshot) == .sharedWithNewMembers)
                case .unencrypted: encryption = .unencrypted
                case .unknown: encryption = .unknown
                }
                let type = try Self.text("m.room.create", member: "type", of: room, facts: facts, in: snapshot)
                let membership: DetailsMembership
                switch try facts.ownMembership(of: room, in: snapshot) {
                case .known(.joined): membership = .joined
                case .known(.left), .known(.banned): membership = .held
                default: membership = .other
                }
                var creation: DetailsCreation?
                if let created = try facts.creation(of: room, in: snapshot) {
                    let creator: String =
                        switch try RoomSummaryRead.memberName(of: created.creator, in: room, snapshot: snapshot) {
                        case .named(let name): name.revealForDisplay()
                        case .notNamed: created.creator.rawValue
                        }
                    creation = DetailsCreation(name: creator, at: created.at)
                }
                let name: RoomDisplayName?
                let directness: Directness?
                switch try RoomSummaryRead.summary(of: room, in: snapshot) {
                case .summarised(let summary):
                    name = summary.displayName
                    directness = summary.directness
                case .notSummarised:
                    name = nil
                    directness = nil
                }
                return DetailsRoomFacts(
                    topic: topic.text, topicEmphasis: topic.emphasis, alias: alias.isEmpty ? nil : alias, encryption: encryption, capabilities: try facts.capabilities(of: room, in: snapshot),
                    isSpace: type == "m.space", membership: membership, joinedCount: try ConversationMenuReads.joinedCount(of: room, in: snapshot),
                    favourite: try ConversationMenuReads.tags(of: room, in: snapshot).contains(.favourite),
                    notifications: try NotificationRulesReading.room(room, of: user, in: snapshot), avatar: try? MxcUri(avatar), peer: peer, name: name,
                    directness: directness, accountSendsReceipts: try LedgerPreferences.read(in: snapshot).receipts == .publicReceipt,
                    keySharing: DetailsKeySharingState(try SharingPolicyStore.settings(of: room, in: snapshot)),
                    ignored: Set(try IgnoredUsersReading.list(in: snapshot)),
                    earlier: try RoomUpgradeLinks.read(room, account: user, in: snapshot).predecessor?.room,
                    activity: ConversationChoicesShown(
                        settings: try ActivityLineChoices.settings(in: snapshot), conversation: try ActivityLineChoices.conversation(room, in: snapshot)),
                    creation: creation)
            }.value
        } catch {
            Log.ui.error("a conversation's details could not be read: \(cases: error)")
            return nil
        }
    }

    /// The other person of a two-member conversation: their member event's display name and avatar.
    nonisolated private static func peer(_ user: UserId, of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> DetailsPeer
    {
        guard case .content(let view) = try facts.state("m.room.member", stateKey: user.rawValue, of: room, in: snapshot) else {
            return DetailsPeer(user: user, avatar: nil)
        }
        let url = (try? view.decode(String.self, at: JSONKey("avatar_url"))) ?? ""
        let name = (try? view.decode(String.self, at: JSONKey("displayname"))).flatMap { $0.isEmpty ? nil : $0 }
        return DetailsPeer(user: user, avatar: try? MxcUri(url), name: name)
    }

    /// The room's topic as the About tab shows it, with its HTML rendering's bold and italic runs; empty when absent.
    nonisolated private static func topic(
        of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> (text: String, emphasis: [DetailsEmphasis]) {
        guard case .content(let view) = try facts.state("m.room.topic", of: room, in: snapshot) else {
            return ("", [])
        }
        guard let content = try? RoomTopicContent(json: view) else {
            return ((try? view.decode(String.self, at: JSONKey("topic"))) ?? "", [])
        }
        return DetailsTopicText.text(of: content)
    }

    /// The string `member` of the room's state `type`, empty when absent.
    nonisolated private static func text(
        _ type: String, member: String, of room: RoomId, facts: RoomFacts, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> String {
        guard case .content(let view) = try facts.state(type, of: room, in: snapshot) else {
            return ""
        }
        return (try? view.decode(String.self, at: JSONKey(member))) ?? ""
    }
}

/// What the details read of a conversation (3.13.2).
nonisolated package struct DetailsRoomFacts: Sendable, Equatable {
    /// The topic, empty without one: its HTML rendering's words where it has one.
    package let topic: String
    /// The topic's bold and italic runs, from its HTML rendering.
    package let topicEmphasis: [DetailsEmphasis]
    /// The canonical alias, if any.
    package let alias: String?
    /// The conversation's encryption.
    package let encryption: DetailsEncryption
    /// What the user may do in the conversation.
    package let capabilities: RoomCapabilities
    /// Whether the conversation is a space.
    package let isSpace: Bool
    /// The user's own membership.
    package let membership: DetailsMembership
    /// The joined members the store knows.
    package let joinedCount: Int
    /// Whether the conversation carries the `m.favourite` tag.
    package let favourite: Bool
    /// The conversation's notification state from the account's push rules (3.13.4).
    package let notifications: RoomNotificationState?
    /// The room's avatar (`m.room.avatar`), if any.
    package let avatar: MxcUri?
    /// The other person, where the user and exactly one other person are joined.
    package let peer: DetailsPeer?
    /// The summary's display name, once summarised: the name the details show whatever the list shows.
    package let name: RoomDisplayName?
    /// Whether the summary lists the conversation as a direct chat, once summarised.
    package let directness: Directness?
    /// Whether the account sends public read receipts (Settings' "Send read receipts"), which Send Read Receipts shows
    /// while the conversation's own switch was never turned.
    package let accountSendsReceipts: Bool
    /// Who receives the keys of messages sent here: the account's choice and the conversation's override.
    package let keySharing: DetailsKeySharingState
    /// The people the account blocks (`m.ignored_user_list`), whose overflow item reads Unblock.
    package let ignored: Set<UserId>
    /// The conversation this one replaced (its `m.room.create` names it as `predecessor`), when it continues an earlier
    /// one: the About tab says so and offers Go to Earlier Conversation.
    package let earlier: RoomId?
    /// Which activity lines the conversation shows: Settings' choices and the conversation's overrides (DESIGN 3.8.8.5).
    package let activity: ConversationChoicesShown
    /// Who created the room and when, from its `m.room.create`; nil while unread.
    package let creation: DetailsCreation?

    /// Facts as read.
    package init(
        topic: String, topicEmphasis: [DetailsEmphasis] = [], alias: String?, encryption: DetailsEncryption, capabilities: RoomCapabilities,
        isSpace: Bool, membership: DetailsMembership,
        joinedCount: Int, favourite: Bool = false, notifications: RoomNotificationState? = nil, avatar: MxcUri? = nil, peer: DetailsPeer? = nil,
        name: RoomDisplayName? = nil, directness: Directness? = nil, accountSendsReceipts: Bool = true, keySharing: DetailsKeySharingState = .standard,
        ignored: Set<UserId> = [], earlier: RoomId? = nil, activity: ConversationChoicesShown = .standard, creation: DetailsCreation? = nil
    ) {
        self.creation = creation
        self.earlier = earlier
        self.activity = activity
        self.topic = topic
        self.topicEmphasis = topicEmphasis
        self.alias = alias
        self.encryption = encryption
        self.capabilities = capabilities
        self.isSpace = isSpace
        self.membership = membership
        self.joinedCount = joinedCount
        self.favourite = favourite
        self.notifications = notifications
        self.avatar = avatar
        self.peer = peer
        self.name = name
        self.directness = directness
        self.accountSendsReceipts = accountSendsReceipts
        self.keySharing = keySharing
        self.ignored = ignored
    }
}

/// Who created a room and when, as the About tab's Created by row says it.
nonisolated package struct DetailsCreation: Sendable, Equatable {
    /// The creator's name in the room, else their user ID.
    package let name: String
    /// The create event's server time.
    package let at: ServerInstant

    /// A creation from its parts.
    package init(name: String, at: ServerInstant) {
        self.name = name
        self.at = at
    }

    /// The day in the locale's long form, as Slack's "March 21, 2025".
    package var day: String {
        Date(timeIntervalSince1970: TimeInterval(at.milliseconds) / 1000).formatted(date: .long, time: .omitted)
    }
}

/// Who receives the keys of a conversation's messages sent from this Mac (EI 1.18): the account's choice in Settings and
/// the conversation's override, if any.
nonisolated package struct DetailsKeySharingState: Sendable, Equatable {
    /// An account that never chose and a conversation without an override.
    package static let standard = DetailsKeySharingState(account: .verifiedDevices, room: nil)

    /// The account's choice, or the default it applies.
    package let account: DetailsKeySharing
    /// The conversation's override, nil while it follows the account.
    package let room: DetailsKeySharing?

    /// A state of these parts.
    package init(account: DetailsKeySharing, room: DetailsKeySharing?) {
        self.account = account
        self.room = room
    }

    /// The state of the stored `settings`.
    package init(_ settings: SharingPolicySettings) {
        account = Self.sharing(settings.account.effective)
        switch settings.room {
        case .inheritsAccount: room = nil
        case .overrides(let policy): room = Self.sharing(policy)
        }
    }

    /// The policy a send applies: the override, else the account's.
    package var effective: DetailsKeySharing {
        room ?? account
    }

    /// The details' name of `policy`.
    static func sharing(_ policy: SharingPolicy) -> DetailsKeySharing {
        switch policy {
        case .allDevices: .everyone
        case .crossSignedOnly: .verifiedDevices
        case .crossSignedOrIdentityless: .unverifiedPeople
        case .verifiedUsersOnly: .verifiedPeople
        }
    }

    /// The policy `sharing` names.
    package static func policy(_ sharing: DetailsKeySharing) -> SharingPolicy {
        switch sharing {
        case .everyone: .allDevices
        case .verifiedDevices: .crossSignedOnly
        case .unverifiedPeople: .crossSignedOrIdentityless
        case .verifiedPeople: .verifiedUsersOnly
        }
    }
}

/// The conversation's switches as its details show them (3.13.2): each the conversation's own value where it was
/// turned, else the account's.
nonisolated package struct DetailsSwitches: Sendable, Equatable {
    /// Both on: an account that sends receipts, a conversation that never turned either.
    package static let standard = DetailsSwitches(readReceipts: true, joinsAndLeaves: true)

    /// Send Read Receipts.
    package let readReceipts: Bool
    /// Show Joins and Leaves.
    package let joinsAndLeaves: Bool
    /// Whether the window offers the Activity row (`InterfaceParts.activityLinesOffered`).
    package let activityOffered: Bool

    /// Switches of these values.
    package init(readReceipts: Bool, joinsAndLeaves: Bool, activityOffered: Bool = false) {
        self.readReceipts = readReceipts
        self.joinsAndLeaves = joinsAndLeaves
        self.activityOffered = activityOffered
    }
}

/// A conversation Add Conversations… offers: its ID and its name as the list shows it.
nonisolated package struct DetailsConversationEntry: Sendable, Equatable {
    /// The conversation.
    package let room: RoomId
    /// Its name.
    package let name: String
    /// The decoded room picture when it has arrived.
    package let avatar: AvatarContent?
    /// The compact shared result's summary state.
    package let style: DetailsConversationRow.Style

    /// An entry of these parts.
    package init(room: RoomId, name: String, avatar: AvatarContent? = nil, style: DetailsConversationRow.Style = .shared) {
        self.room = room
        self.name = name
        self.avatar = avatar
        self.style = style
    }
}

/// The other person of a two-member conversation, as the profile panel shows them.
nonisolated package struct DetailsPeer: Sendable, Equatable {
    /// The person.
    package let user: UserId
    /// Their member event's avatar, if any.
    package let avatar: MxcUri?
    /// Their member event's display name, if any.
    package let name: String?

    /// A peer of these parts.
    package init(user: UserId, avatar: MxcUri?, name: String? = nil) {
        self.user = user
        self.avatar = avatar
        self.name = name
    }
}

/// A photo the details asked for: an avatar at the crop the Name row draws, or a person's full photo.
nonisolated struct DetailsPhotoKey: Hashable {
    /// Which size.
    enum Size: Hashable {
        /// The 96-pixel crop.
        case crop
        /// The original image.
        case full
    }

    /// The avatar.
    let uri: MxcUri
    /// Its size.
    let size: Size
}

/// Follows the open details' facts: reads them again after each commit that changed something they show, in their room
/// or account-wide, and hands each reading that differs from the last to `changed`, so the favourite and notification
/// pills, the cards' gates and the Members tab's roles move on the echo of a change, made here or on another device
/// (3.13.4). It reads once at once too, for a commit between the open's read and the subscription. Another room's
/// traffic and bookkeeping commits read nothing, and a reading that ends after the watch was let go is dropped.
@MainActor
package final class DetailsWatch {
    /// What the details show: the room's state (name, topic, power, encryption, history visibility), its membership and
    /// member counts, its tags, its summary, the push rules, the receipt choice, the key sharing and the blocked people.
    nonisolated static let kinds: Set<InputKind> = [.roomState, .membership, .accountData, .pushRules, .summary, .notificationLedger, .trust]

    /// The reads.
    private let tasks = ModelTasks()
    /// How many times the facts were read since the details opened (tests and diagnostics).
    package private(set) var reads = 0

    /// Follows `room` of `session`, whose facts were `first` when the details opened.
    init(session: AccountSession, room: RoomId, first: DetailsRoomFacts, changed: @escaping @MainActor (DetailsRoomFacts) -> Void) {
        let commits = session.surface.feed.subscribe(Self.kinds)
        let readers = session.surface.readers
        let user = session.surface.account.userId
        tasks.spawn { [weak self] in
            var last = first
            var wakeups = commits.wakeups.makeAsyncIterator()
            var concerned = true
            repeat {
                let records = commits.drain()
                concerned = concerned || Self.concerns(records.map(\.changes), room: room)
                guard concerned else {
                    continue
                }
                concerned = false
                self?.reads += 1
                let facts = await MainWindowController.readDetails(of: room, for: user, readers: readers)
                guard !Task.isCancelled, self != nil else {
                    return
                }
                if let facts, facts != last {
                    last = facts
                    changed(facts)
                }
            } while await wakeups.next() != nil
        }
    }

    /// Whether any of the commits that changed `changes` changed something the details of `room` show: one of `kinds`
    /// in the room or at the account's scope.
    nonisolated package static func concerns(_ changes: [DirtySet], room: RoomId) -> Bool {
        changes.contains { ChangeMatch.touches($0, kinds: kinds, room: room) }
    }
}

/// The details sheet's Settings tab (3.13.9): its controller, the model it shows, and the settings it was built from.
struct DetailsSettingsForm {
    /// The tab's controller.
    let controller: NSViewController
    /// The form's model.
    let model: RoomSettingsModel
    /// The settings the store held when the form was built.
    let read: RoomSettings
}

/// Follows the settings of the room whose Settings tab is open (3.13.9, with the live details of 3.13.17): at every commit
/// that changed the room's state, and once when it starts (a change may have landed after the form's read), it reads the
/// room's settings again and hands a reading that differs from the last to the tab's model, which shows it unless it is
/// saving (`RoomSettingsModel.update`). So a name, topic or rule another member changes shows in the open tab at once,
/// as it does in the About tab, and the next edit starts from it. Each later commit that changed the room's state also
/// runs `changed`, which reads the window's cards again (a ban or an unban, a member event, changes Banned People). While a
/// change of the room's settings this account made is held or waits behind something of the room not sent (`HeldActs`,
/// DESIGN 3.12.3), the tab shows the room's settings as the server has them, not the change: the change has its own row in
/// the conversation saying why it has not gone.
@MainActor
package final class RoomSettingsWatch {
    /// What the Settings tab shows: the room's state, and the room's queue, whose held or waiting settings it leaves out.
    nonisolated static let kinds: Set<InputKind> = [.roomState, .outgoing]

    /// The reads.
    private let tasks = ModelTasks()

    /// Follows `room` of `session` for `model`, whose form was built from `first`, running `changed` after each later
    /// change of the room's state.
    init(session: AccountSession, room: RoomId, model: RoomSettingsModel, first: RoomSettings, changed: @escaping @MainActor () -> Void = {}) {
        let commits = session.surface.feed.subscribe(Self.kinds)
        let forms = session.surface.forms
        let readers = session.surface.readers
        tasks.spawn { [weak model] in
            var last = first
            var lastStuck = false
            var wakeups = commits.wakeups.makeAsyncIterator()
            var concerned = true
            var started = false
            repeat {
                let records = commits.drain()
                let touched = records.contains { ChangeMatch.touches($0.changes, kinds: Self.kinds, room: room) }
                // The cards follow the room's state only; the queue's changes only decide what the tab shows.
                if started, records.contains(where: { ChangeMatch.touches($0.changes, kinds: [.roomState], room: room) }) {
                    changed()
                }
                started = true
                concerned = concerned || touched
                guard concerned else {
                    continue
                }
                concerned = false
                let reading = await forms.currentSettings(of: room)
                let stuck = await Self.settingsStuck(in: room, readers: readers)
                guard !Task.isCancelled, let model else {
                    return
                }
                if case .settings(let settings) = reading, settings != last || stuck != lastStuck {
                    last = settings
                    lastStuck = stuck
                    model.update(settings, changesStuck: stuck)
                }
            } while await wakeups.next() != nil
        }
    }
}

extension RoomSettingsWatch {
    /// Whether a change of `room`'s settings, name, topic, rules or picture, is held or waits behind something not sent.
    nonisolated package static func settingsStuck(in room: RoomId, readers: ReaderPool) async -> Bool {
        let acts = try? await readers.read { snapshot throws(StoreFailure) in try HeldActs.inRoom(room, in: snapshot) }.value
        return (acts ?? []).contains { held in
            switch held.act {
            case .setting, .picture: true
            case .join, .knock, .leave, .forget, .invite, .remove, .ban, .unban, .administration: false
            }
        }
    }
}

/// A conversation's encryption as the Encryption row reads it (3.13.15).
nonisolated package enum DetailsEncryption: Sendable, Equatable {
    /// Encrypted; `historyShared` when its history is shared with new members.
    case encrypted(historyShared: Bool)
    /// Not encrypted.
    case unencrypted
    /// Not settled yet: the row waits.
    case unknown
}

/// The user's own membership as the details read it (3.13.17).
nonisolated package enum DetailsMembership: Sendable, Equatable {
    /// Joined.
    case joined
    /// Left or banned: a held conversation.
    case held
    /// Anything else.
    case other
}

/// What the details show for a conversation's facts (3.13.2, 3.13.3), each row under its gate.
@MainActor
package enum DetailsPlan {
    /// The details sheet of `room`, its avatar `photo` once it arrived.
    package static func sheet(
        name: String, room: RoomId, facts: DetailsRoomFacts, access: StoredRoomAccess, account: AccountCapabilities, isGroup: Bool,
        members: DetailsMembersContent?, settingsForm: Bool = true, photo: CGImage? = nil, switches: DetailsSwitches = .standard,
        earlier: PredecessorOffer? = nil
    ) -> DetailsSheetContent {
        let face = photo.map(AvatarContent.photo) ?? AvatarContent.roomMonogram(roomID: room.rawValue, name: name)
        let kind: DetailsSheetKind = facts.isSpace ? .space(face) : isGroup ? .group(face) : .room(isPublic: access == .anyone)
        let joined = facts.membership == .joined
        let star: HeaderStar = joined && !facts.isSpace && account.availability(of: .tagRoom) == .offered ? (facts.favourite ? .on : .off) : .absent
        let level = facts.notifications.map(notifications)
        let notifies = joined && !facts.isSpace && account.availability(of: .setRoomNotificationLevel) == .offered
        let membersTab = facts.isSpace ? nil : DetailsMembersTab(count: members?.joined ?? facts.joinedCount, requests: members?.requests ?? 0)
        let about =
            facts.isSpace
            ? spaceCards(name: name, room: room, facts: facts, account: account, photo: photo)
            : groupCards(
                name: name, room: room, facts: facts, joined: joined, account: account, photo: photo, switches: switches, nameGlyph: Self.nameGlyph(of: kind),
                earlier: earlier)
        return DetailsSheetContent(
            title: name, kind: kind, notEncrypted: !facts.isSpace && facts.encryption == .unencrypted, star: star,
            notifications: notifies ? (level?.level ?? .defaultLevel(.everyMessage)) : nil, notificationMenu: notifies ? level?.menu : nil, members: membersTab,
            settings: settingsForm ? settingsTab(facts: facts, account: account) : nil, about: about, footnote: room.rawValue)
    }

    /// The glyph Slack sets before a channel's name in its Name row: `#` for a room anyone may join, the padlock
    /// otherwise; none for a group or a space, which Slack has no form of.
    static func nameGlyph(of kind: DetailsSheetKind) -> DetailsValueGlyph? {
        if case .room(let isPublic) = kind {
            return isPublic ? .number : .lock
        }
        return nil
    }

    /// The level in effect and the menu of a room in `state` (3.13.4): the default level named after the room's
    /// default; Notify for Every Message where a notifying room rule lifts a mentions-only default; Mentions and keywords
    /// where a room rule without `notify` quiets an every-message default (C-423); Hide Alerts under the override, or
    /// under that room rule over a mentions-only default, where it says mentions still notify. Chosen, Hide Alerts writes
    /// the override, which silences everything.
    package static func notifications(_ state: RoomNotificationState) -> (level: DetailsNotificationLevel, menu: DetailsNotificationMenu) {
        let base: DetailsDefaultLevel = state.defaultLevel == .everyMessage ? .everyMessage : .mentionsAndKeywords
        let level: DetailsNotificationLevel
        switch state.setting {
        case .defaultSetting: level = .defaultLevel(base)
        case .allMessages: level = base == .mentionsAndKeywords ? .everyMessage : .defaultLevel(base)
        case .mentionsAndKeywords: level = base == .everyMessage ? .mentionsAndKeywords : .hidden
        case .mute: level = .hidden
        }
        let keepsMentions = state.setting == .mentionsAndKeywords && base == .mentionsAndKeywords
        return (level, DetailsNotificationMenu(defaultLevel: base, hideKeepsMentions: keepsMentions))
    }

    /// The setting a level of the menu writes.
    package static func setting(for level: DetailsNotificationLevel) -> RoomNotificationSetting {
        switch level {
        case .defaultLevel: .defaultSetting
        case .everyMessage: .allMessages
        case .mentionsAndKeywords: .mentionsAndKeywords
        case .hidden: .mute
        }
    }

    /// The Settings tab: present when the user may change at least one thing there (3.13.9).
    static func settingsTab(facts: DetailsRoomFacts, account: AccountCapabilities) -> DetailsSettingsTab? {
        guard facts.membership == .joined, account.availability(of: .changeRoomSettings) == .offered else {
            return nil
        }
        let types = [
            "m.room.name", "m.room.topic", "m.room.avatar", "m.room.join_rules", "m.room.history_visibility", "m.room.encryption", "m.room.guest_access",
            "m.room.power_levels", "m.room.canonical_alias", "m.room.server_acl", "m.room.policy",
        ]
        return types.contains { allowed(facts.capabilities, $0) } || mayLiftBans(facts.capabilities) ? .plain : nil
    }

    /// Whether the user reaches both the `kick` and the `ban` level, which Banned People's Unban needs (3.18.1): judged on
    /// a person the power levels do not name, so at the room's default.
    static func mayLiftBans(_ capabilities: RoomCapabilities) -> Bool {
        guard let anyone = try? UserId("@someone:example.org") else {
            return false
        }
        return capabilities.unban(anyone) == .allowed
    }

    /// Whether the user may send state `type` with the empty state key.
    static func allowed(_ capabilities: RoomCapabilities, _ type: String) -> Bool {
        guard let eventType = try? EventType(type) else {
            return false
        }
        return capabilities.sendState(eventType, stateKey: "") == .allowed
    }

    /// The way into the conversation this one replaced, by what a press would do (the lead's rule of 2026-11-13: nothing
    /// another person sees happens without an act whose meaning is plain): Go to Earlier Conversation where the account
    /// is in it, which sends nothing; Join Earlier Conversation where it may join it, whose tooltip and VoiceOver help
    /// say the people there will see the join; the reason where it may not; nothing while the offer is read.
    static func earlierRows(_ offer: PredecessorOffer?) -> [DetailsRow] {
        switch offer {
        case .open?:
            [.action(title: L10n.detailsGoToEarlierConversation(), symbol: nil, isDestructive: false, command: .goToEarlierConversation)]
        case .join?:
            [.action(title: L10n.detailsJoinEarlierConversation(), symbol: nil, isDestructive: false, command: .joinEarlierConversation)]
        case .unavailable(.banned)?:
            [.note(L10n.detailsEarlierBanned())]
        case .unavailable(.needsInvitation)?:
            [.note(L10n.detailsEarlierNeedsInvitation())]
        case .unavailable(.unreachable)?:
            [.note(L10n.detailsEarlierUnreachable())]
        case .unavailable(.guestsNotAllowed)?:
            [.note(L10n.detailsEarlierGuestsNotAllowed())]
        case .none?, nil:
            []
        }
    }

    /// Whether Add People and Invite People… show: the user's power reaches the `invite` level.
    package static func canInvite(facts: DetailsRoomFacts, account: AccountCapabilities) -> Bool {
        facts.membership == .joined && account.availability(of: .invite) == .offered && facts.capabilities.invite(.notAMember) == .allowed
    }

    /// The About tab of a room or group (3.13.2), in Slack's channel details order: the name in a card of its own; the
    /// topic and the address; then the cards Slack has no rows for, as its Files card follows: encryption, preferences,
    /// report; and last Leave (or Forget) in a card of its own, as Slack's details end with Leave channel (A116).
    static func groupCards(
        name: String, room: RoomId, facts: DetailsRoomFacts, joined: Bool, account: AccountCapabilities, photo: CGImage? = nil,
        switches: DetailsSwitches = .standard, nameGlyph: DetailsValueGlyph? = nil, earlier: PredecessorOffer? = nil
    ) -> [DetailsCard] {
        let identity = identityRows(name: name, room: room, facts: facts, joined: joined, account: account, photo: photo, nameGlyph: nameGlyph)
        var cards = [DetailsCard(rows: Array(identity.prefix(1)))]
        let about = Array(identity.dropFirst())
        // Leave (or Forget), the tab's one destructive action, closes the tab in a card of its own after Report, as
        // Slack's channel details end with Leave channel: never under the name and topic, nearest the tabs (A116).
        let departure: DetailsRow? =
            if joined {
                .action(title: L10n.detailsLeave(), symbol: nil, isDestructive: true, command: .leave)
            } else if facts.membership == .held, account.availability(of: .forget) == .offered {
                .action(title: L10n.detailsForget(), symbol: nil, isDestructive: true, command: .forget)
            } else {
                nil
            }
        if !about.isEmpty {
            cards.append(DetailsCard(rows: about))
        }
        if facts.earlier != nil {
            cards.append(DetailsCard(rows: [.note(L10n.detailsContinuesEarlier())] + earlierRows(earlier)))
        }
        if let encryption = encryptionRow(facts.encryption) {
            cards.append(DetailsCard(rows: [encryption]))
        }
        var preferences: [DetailsRow] = []
        if joined, account.availability(of: .receiptsAndTyping) == .offered {
            preferences.append(.toggle(title: L10n.detailsSendReadReceipts(), isOn: switches.readReceipts, toggle: .readReceipts))
        }
        if let activity = activityRow(facts, account: account, offered: switches.activityOffered) {
            preferences.append(activity)
        }
        if !preferences.isEmpty {
            cards.append(DetailsCard(rows: preferences))
        }
        if reportsRooms(account) {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsReportConversation(), symbol: nil, isDestructive: false, command: .reportConversation)]))
        }
        if let departure {
            cards.append(DetailsCard(rows: [departure]))
        }
        return cards
    }

    /// The About tab of a space (3.13.2).
    static func spaceCards(name: String, room: RoomId, facts: DetailsRoomFacts, account: AccountCapabilities, photo: CGImage? = nil) -> [DetailsCard] {
        let joined = facts.membership == .joined
        let members = DetailsRow.staticValue(symbol: nil, title: L10n.detailsMembersRow(), value: facts.joinedCount.formatted())
        var cards = [DetailsCard(rows: identityRows(name: name, room: room, facts: facts, joined: joined, account: account, photo: photo) + [members])]
        var actions: [DetailsRow] = []
        if account.availability(of: .browseSpace) == .offered {
            actions.append(.disclosure(DetailsDisclosureRow(title: L10n.detailsBrowseConversations(), command: .browseConversations)))
        }
        if canInvite(facts: facts, account: account) {
            actions.append(.action(title: L10n.detailsInvitePeople(), symbol: nil, isDestructive: false, command: .invitePeople))
        }
        if joined, allowed(facts.capabilities, "m.space.child") {
            actions.append(.action(title: L10n.detailsAddConversations(), symbol: nil, isDestructive: false, command: .addConversations))
        }
        if !actions.isEmpty {
            cards.append(DetailsCard(rows: actions))
        }
        if joined {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsLeaveSpace(), symbol: nil, isDestructive: true, command: .leaveSpace)]))
        }
        return cards
    }

    /// The identity card's rows: Name (with the room's photo, or its monogram without one), Topic and Address, each under
    /// its gate.
    static func identityRows(
        name: String, room: RoomId, facts: DetailsRoomFacts, joined: Bool, account: AccountCapabilities, photo: CGImage? = nil,
        nameGlyph: DetailsValueGlyph? = nil
    ) -> [DetailsRow] {
        let edits = joined && account.availability(of: .changeRoomSettings) == .offered
        let editName = edits && (allowed(facts.capabilities, "m.room.name") || allowed(facts.capabilities, "m.room.avatar"))
        let editTopic = edits && allowed(facts.capabilities, "m.room.topic")
        // Slack's channel name row has no picture: a room's own picture (m.room.avatar) leads the row only where the
        // room has one, its monogram standing in while the picture loads.
        let picture: AvatarContent? = photo.map(AvatarContent.photo) ?? (facts.avatar == nil ? nil : .roomMonogram(roomID: room.rawValue, name: name))
        var rows: [DetailsRow] = [
            .label(
                DetailsLabelRow(
                    label: L10n.detailsName(), value: name, avatar: picture, link: editName ? DetailsLink(title: L10n.detailsEdit(), command: .editName) : nil,
                    valueGlyph: nameGlyph))
        ]
        if !facts.topic.isEmpty {
            rows.append(
                .label(
                    DetailsLabelRow(
                        label: L10n.detailsTopic(), value: facts.topic, link: editTopic ? DetailsLink(title: L10n.detailsEdit(), command: .editTopic) : nil,
                        linksActive: true, emphasis: facts.topicEmphasis)))
        } else if editTopic {
            rows.append(
                .label(
                    DetailsLabelRow(
                        label: L10n.detailsTopic(), value: L10n.detailsAddTopic(), isPlaceholder: true, link: DetailsLink(title: L10n.detailsEdit(), command: .editTopic))))
        }
        if let alias = facts.alias {
            rows.append(.label(DetailsLabelRow(label: L10n.detailsAddress(), value: alias, link: DetailsLink(title: L10n.detailsCopyLink(), command: .copyLink))))
        }
        // Slack closes the topic's card with Created by; a one-to-one conversation has no such row.
        if let creation = facts.creation, facts.directness == nil || facts.directness == .notDirect {
            rows.append(.label(DetailsLabelRow(label: L10n.detailsCreatedBy(), value: L10n.detailsCreatedByValue(name: creation.name, day: creation.day))))
        }
        return rows
    }

    /// The Activity row (DESIGN 3.8.8.5): in a conversation with a message list, joined or held, for an account whose
    /// data can keep the choices (never a guest's), in a window that offers the choices (`offered`); its value says
    /// whether the conversation follows Settings.
    static func activityRow(_ facts: DetailsRoomFacts, account: AccountCapabilities, offered: Bool) -> DetailsRow? {
        guard offered, !facts.isSpace, facts.membership != .other, account.availability(of: .chooseActivityLines) == .offered else {
            return nil
        }
        return .disclosure(DetailsDisclosureRow(title: L10n.detailsActivity(), value: facts.activity.rowValue, command: .activityLines))
    }

    /// The Encryption row (3.13.15): a static "Not encrypted" row, or the "Encrypted" disclosure with the shared-history
    /// subtitle; nothing while the encryption is not settled.
    static func encryptionRow(_ encryption: DetailsEncryption) -> DetailsRow? {
        switch encryption {
        case .encrypted(let shared):
            .disclosure(
                DetailsDisclosureRow(
                    symbol: .checkmarkShield, title: L10n.detailsEncrypted(), subtitle: shared ? L10n.detailsHistoryShared() : nil, command: .encryption))
        case .unencrypted:
            .staticValue(symbol: .shieldSlash, title: L10n.detailsNotEncrypted(), value: nil)
        case .unknown:
            nil
        }
    }

    /// Whether Report Conversation… shows: a full account on a server advertising v1.13 (3.13.10).
    static func reportsRooms(_ account: AccountCapabilities) -> Bool {
        guard account.availability(of: .report) == .offered, case .known(let versions) = account.versions else {
            return false
        }
        return versions.advertises(atLeast: MatrixVersion(major: 1, minor: 13))
    }

    /// Whether Report… on a person shows: a full account on a server advertising v1.14, which added `reportUser`
    /// (3.13.10).
    static func reportsUsers(_ account: AccountCapabilities) -> Bool {
        guard account.availability(of: .report) == .offered, case .known(let versions) = account.versions else {
            return false
        }
        return versions.advertises(atLeast: MatrixVersion(major: 1, minor: 14))
    }

    /// The profile panel of the one-to-one conversation with `peer` named `name` (3.13.3, the Person kind), the
    /// conversation named `conversation` in its context row, their full `photo` once it arrived. Its call split button
    /// is the header's, in the header's state `call` (3.7.2's call facts): absent where the header has none. The seal
    /// follows the name, and Verified stands where Verify… was, while `trust` says the account verified them (3.14.5).
    package static func profile(
        of peer: UserId, name: String, conversation: String? = nil, facts: DetailsRoomFacts, account: AccountCapabilities, photo: CGImage? = nil,
        switches: DetailsSwitches = .standard, call: CallToolbarItem = .hidden, presence: DetailsPresence? = nil, status: String? = nil,
        localTime: ProfileLocalTime? = nil, trust: PersonTrust = .unverified
    ) -> ProfileContent {
        let joined = facts.membership == .joined
        var conversationRows: [DetailsRow] = []
        if joined, account.availability(of: .setRoomNotificationLevel) == .offered {
            let shown = facts.notifications.map(notifications) ?? (.defaultLevel(.everyMessage), DetailsNotificationMenu(implying: .defaultLevel(.everyMessage)))
            conversationRows.append(.notificationLevel(title: L10n.detailsNotifications(), level: shown.level, menu: shown.menu))
        }
        if joined, account.availability(of: .receiptsAndTyping) == .offered {
            conversationRows.append(.toggle(title: L10n.detailsSendReadReceipts(), isOn: switches.readReceipts, toggle: .readReceipts))
        }
        if let activity = activityRow(facts, account: account, offered: switches.activityOffered) {
            conversationRows.append(activity)
        }
        if let encryption = encryptionRow(facts.encryption) {
            conversationRows.append(encryption)
        }
        var cards: [DetailsCard] = []
        if !conversationRows.isEmpty {
            cards.append(DetailsCard(caption: L10n.detailsThisConversation(), rows: conversationRows))
        }
        cards += personCards(name: name, account: account, trust: trust)
        if joined {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsLeave(), symbol: nil, isDestructive: true, command: .leave)]))
        } else if facts.membership == .held, account.availability(of: .forget) == .offered {
            cards.append(DetailsCard(rows: [.action(title: L10n.detailsForget(), symbol: nil, isDestructive: true, command: .forget)]))
        }
        var buttons: [ProfileButton] = []
        if joined, call != .hidden {
            buttons.append(.call(call))
        }
        buttons.append(.overflow)
        return ProfileContent(
            context: .person(conversation ?? name), photo: photo.map(AvatarContent.photo) ?? .defaultAvatar(userID: peer), name: name,
            userID: peer.rawValue, isVerified: trust.isVerified, presence: presence, status: status, localTime: localTime, buttons: buttons, cards: cards)
    }

    /// The person rows every profile of another person holds: a row saying their identity changed when it did (after
    /// the account verified them or since it first saw them), Verify… while the account has not verified them, the
    /// static Verified row with the seal once it has (no second verification is offered), a row saying how many of their
    /// devices their server lists wrongly when it lists any (EI 1.14; nothing to press), and Shared Conversations.
    package static func personCards(
        name: String, account: AccountCapabilities, trust: PersonTrust = .unverified, serverUnavailable: Bool = false
    ) -> [DetailsCard] {
        var rows: [DetailsRow] = []
        if trust.standing == .changed || trust.standing == .verificationBroken {
            // Said as the composer and the timeline say it; nothing to press here, Verify… follows.
            rows.append(.staticValue(symbol: .exclamationmarkShield, title: L10n.detailsIdentityChanged(name: UserText(name)), value: nil))
        }
        if trust.isVerified {
            rows.append(.staticValue(symbol: .checkmarkSealFill, title: L10n.detailsVerified(), value: nil))
        } else if account.availability(of: .verifyOtherDevice) == .offered {
            if serverUnavailable {
                rows.append(.note(L10n.detailsProfileVerifyUnavailable()))
            } else {
                rows.append(.action(title: L10n.detailsVerifyPerson(name: UserText(name)), symbol: .personBadgeShieldCheckmark, isDestructive: false, command: .verify))
            }
        }
        if trust.wronglyListed > 0 {
            // No control beside it: nothing the user does changes a device the server lists wrongly (EI 1.14).
            let words = trust.wronglyListed == 1 ? L10n.detailsWronglyListedOne() : L10n.detailsWronglyListedMany(count: trust.wronglyListed)
            rows.append(.staticValue(symbol: .exclamationmarkShield, title: words, value: nil))
        }
        if account.availability(of: .mutualRooms) != .needsFullAccount {
            rows.append(.disclosure(DetailsDisclosureRow(symbol: .bubbleLeftAndBubbleRight, title: L10n.detailsSharedConversations(), command: .sharedConversations)))
        }
        return rows.isEmpty ? [] : [DetailsCard(rows: rows)]
    }

    /// The person page of `user` (3.13.3), pushed from the Members tab or shown in the profile panel: the presence line
    /// and status message under the name, as Slack's profile shows them; no conversation rows; Message first where
    /// `offersMessage`; the user's own page holds the identity alone. A person from another server named like someone the
    /// account shares a conversation with (`lookAlike`) has the sentence that says so under the identity.
    package static func personPage(
        of user: UserId, name: String, own: UserId, account: AccountCapabilities, photo: CGImage? = nil, offersMessage: Bool = true,
        presence: DetailsPresence? = nil, status: String? = nil, localTime: ProfileLocalTime? = nil, trust: PersonTrust = .unverified,
        serverUnavailable: Bool = false, lookAlike: LookAlike? = nil, statusOffered: Bool = true
    ) -> ProfileContent {
        let isOwn = user == own
        // The user's own page offers what the profile menu and Account Information already change.
        let ownButtons: [ProfileButton] = (statusOffered && account.tokenAccess != .guest ? [.setStatus] : []) + [.overflow]
        var page = ProfileContent(
            context: nil, photo: photo.map(AvatarContent.photo) ?? .defaultAvatar(userID: user), name: name, userID: user.rawValue,
            isVerified: !isOwn && trust.isVerified, presence: presence, status: status, localTime: localTime,
            buttons: isOwn ? ownButtons : (offersMessage ? [.message] : []) + [.overflow],
            cards: isOwn ? [] : personCards(name: name, account: account, trust: trust, serverUnavailable: serverUnavailable),
            serverUnavailable: !isOwn && serverUnavailable,
            lookAlike: isOwn ? nil : lookAlike.map { L10n.detailsProfileLookAlike(server: $0.server.rawValue, name: $0.name) })
        if isOwn {
            if account.availability(of: .setDisplayName) == .offered { page.edits.insert(.name) }
            if account.availability(of: .setProfilePhoto) == .offered { page.edits.insert(.photo) }
        }
        return page
    }

    /// The Encryption page (3.13.15) of an encrypted conversation: the row again with what it means, then, while the
    /// account is joined, "Send message keys to:" with the effect of the policy chosen; nothing for another.
    package static func encryptionCards(facts: DetailsRoomFacts, account: AccountCapabilities, unverifiedPeople: Int = 0) -> [DetailsCard] {
        guard case .encrypted(let shared) = facts.encryption else {
            return []
        }
        let explanation = shared ? "\(L10n.detailsEncryptedExplanation()) \(L10n.detailsSharedHistoryExplanation())" : L10n.detailsEncryptedExplanation()
        var cards = [DetailsCard(rows: [.staticValue(symbol: .checkmarkShield, title: L10n.detailsEncrypted(), value: nil), .note(explanation)])]
        guard facts.membership == .joined else {
            return cards
        }
        let sharing = facts.keySharing
        let policies = DetailsKeySharing.allCases
        let items =
            [DetailsChoiceItem(title: L10n.detailsKeysUseDefault(policy: keySharingTitle(sharing.account)), command: .keySharing(nil))]
            + policies.map { DetailsChoiceItem(title: keySharingTitle($0), command: .keySharing($0)) }
        let chosen = sharing.room.flatMap { policies.firstIndex(of: $0) }.map { $0 + 1 } ?? 0
        cards.append(
            DetailsCard(rows: [
                .choice(DetailsChoiceRow(title: L10n.detailsSendKeysTo(), items: items, chosen: chosen, separatorAfter: 0)), .note(keySharingEffect(sharing.effective)),
                .note(L10n.detailsKeysWidening()),
            ]))
        // Who has devices they have not verified, said once here in a conversation of any size, the way to them in the
        // Members tab (DESIGN 3.11.8): above ten people the composer says nothing of them.
        if unverifiedPeople > 0 {
            let title = unverifiedPeople == 1 ? L10n.detailsUnverifiedPeopleOne() : L10n.detailsUnverifiedPeople(count: unverifiedPeople)
            cards.append(DetailsCard(rows: [.disclosure(DetailsDisclosureRow(title: title, command: .showUnverifiedPeople))]))
        }
        return cards
    }

    /// The words of a key sharing policy, as Settings › Privacy & Security names it.
    static func keySharingTitle(_ sharing: DetailsKeySharing) -> String {
        switch sharing {
        case .everyone: L10n.detailsKeysEveryone()
        case .verifiedDevices: L10n.detailsKeysVerifiedDevices()
        case .unverifiedPeople: L10n.detailsKeysUnverifiedPeople()
        case .verifiedPeople: L10n.detailsKeysVerifiedPeople()
        }
    }

    /// What a key sharing policy means for the messages sent here.
    static func keySharingEffect(_ sharing: DetailsKeySharing) -> String {
        switch sharing {
        case .everyone: L10n.detailsKeysEveryoneEffect()
        case .verifiedDevices: L10n.detailsKeysVerifiedDevicesEffect()
        case .unverifiedPeople: L10n.detailsKeysUnverifiedPeopleEffect()
        case .verifiedPeople: L10n.detailsKeysVerifiedPeopleEffect()
        }
    }

    /// The Add Conversations page of a space: one row per conversation it offers, each placing that conversation in the
    /// space; a line when there is none left, and another when the conversations could not be read (`nil`).
    package static func addConversationsCards(_ entries: [DetailsConversationEntry]?) -> [DetailsCard] {
        guard let entries else {
            return [DetailsCard(rows: [.note(L10n.detailsAddConversationsUnreadable())])]
        }
        guard !entries.isEmpty else {
            return [DetailsCard(rows: [.note(L10n.detailsAddConversationsNone())])]
        }
        return [
            DetailsCard(
                rows: entries.map { entry in
                    .conversation(
                        DetailsConversationRow(
                            name: entry.name, avatar: .roomMonogram(roomID: entry.room.rawValue, name: entry.name), command: .addConversation(entry.room)))
                })
        ]
    }

    /// The Shared Conversations page (3.13.11) projects what both sources can establish for this read.
    package static func sharedCards(_ rows: [DetailsConversationEntry], server: MutualServerList, caption: MutualRoomsCaption) -> [DetailsCard] {
        var list: [DetailsRow] = rows.map { entry in
            .conversation(DetailsConversationRow(
                name: entry.name, avatar: entry.avatar ?? .roomMonogram(roomID: entry.room.rawValue, name: entry.name),
                command: .openConversation(entry.room), style: entry.style))
        }
        switch server {
        case .loading:
            return list.isEmpty ? [] : [DetailsCard(rows: list)]
        case .more:
            list.append(.link(title: L10n.detailsShowMore(), command: .showMore))
        case .complete(let total) where list.isEmpty && total > 0:
            return [DetailsCard(rows: [.note(L10n.detailsSharedOnThisMac())])]
        case .complete, .notServed:
            if list.isEmpty, caption == .none {
                list.append(.note(L10n.detailsSharedNone()))
            }
        case .unavailable:
            break
        }
        var cards = list.isEmpty ? [] : [DetailsCard(rows: list)]
        switch caption {
        case .none: break
        case .thisMacOnly: cards.append(DetailsCard(rows: [.note(L10n.detailsSharedOnThisMac())]))
        case .serverDidNotList:
            let explanation: DetailsRow = .note(L10n.detailsSharedServerFailed())
            let retry: [DetailsRow] = server.canRetry ? [.button(title: L10n.detailsTryAgain(), command: .tryAgain)] : []
            cards.append(DetailsCard(rows: [explanation] + retry))
        }
        return cards
    }

}
