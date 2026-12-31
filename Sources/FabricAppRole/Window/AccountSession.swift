package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRuntime
internal import FabricComponents
internal import FabricSearch
internal import FabricStore
internal import FabricSync
internal import FabricWork
package import FabricAccount
package import FabricPlatform
internal import FabricE2EE
internal import FabricMedia
internal import FabricNet
internal import FabricAPI
internal import FabricProtocol
internal import FabricRichText
internal import FabricStrings
package import FabricUI
internal import FabricTextLayout
internal import FabricNotify
internal import os

/// The shown account of the main window (ES 1.8.2 to 1.8.7): its room list, the room shown in the timeline with its
/// composer, the migration line, and the selection kept in `ui.sqlite`.
///
/// Every model reads the account's UI reader pool and change feed (`AccountSurface`), which outlive handovers, so the
/// window drawn at launch from the last owner's store keeps updating when this process or the agent owns. A room
/// explicitly opened moves focus to its visible composer; stepping through list rows keeps focus in the list
/// (ES 1.8.7). A navigation (a notification click, a link) shows its room at the asked anchor, selects the row without
/// opening it a second time, and reports the event once the timeline shows it (`LaunchMilestone.eventShown`).
///
/// ```swift
/// let session = AccountSession(surface: surface, services: services, window: windowParts)
/// session.show(room, anchor: .around(event), thread: .main)
/// ```
package final class AccountSession {
    package let surface: AccountSurface
    /// The directory keeps its search field and results while the person visits other panes in this session.
    var directoryPage: DirectoriesPageController?
    /// Just the last loaded Sent listing, subscribed but idle while the page is closed.
    var heldSent: SentMessagesModel?
    /// An initial Files listing left on screen when the user switched accounts.
    /// It stays idle and checks the store's changes before showing any rows again.
    var heldFiles: GalleryModel?
    /// Unaddressed drafts stay separate until explicitly resumed through New Message.
    var interruptedFirstMessages: [NewMessagePresence.Draft] = []
    /// The account's known people, read as the session starts, so Directories' People shows them on its first open.
    var knownPeople: [SearchPerson]?
    /// Independent Activity navigation for this account, kept when the main window shows another account.
    var activityPage: ActivityInboxController?
    /// What the account may do (ES 1.4.7), from its registry row's access and its stored server facts: every model
    /// the session builds that offers an action reads it.
    package let capabilities: LiveCapabilities
    /// What New Room may offer beyond a plain room, from the stored server facts' room versions (owner decisions 3 and
    /// 15): first from the facts the surface read when it opened, then from every change the store records; nothing
    /// beyond a plain room while the server's capabilities are not known.
    package private(set) var creationOffer: RoomCreationOffer
    /// The access of the account's registry row, which the window re-reads at every `accountsChanged`.
    private var access: AccountAccess
    /// Whether Forward… has a conversation to send to (DESIGN.md 3.8.5): one live answer for the account, made with the
    /// first timeline the session shows and read by every timeline after it; it goes when the followers stop.
    private var forwarding: ForwardReachModel?
    /// How the account signed in on this Mac, from its registry row as the window last read it: the surface's row when the
    /// session opened, then the row of every `accountsChanged`, so a guest's upgrade, which registers a password and
    /// records it in the same update as the access (`RegistryAccessStatement`), shows here while the session stays open.
    /// Change Password asks for the current password only of an account that has one (DESIGN 3.24.2). Observable, so
    /// Settings redraws Change Password when a re-read row brings another method (a row from before the method was
    /// recorded that learnt it, `AccountSettings.learnSignIn`).
    package var signIn: SignInMethod {
        storedSignIn.value
    }
    /// The sign-in method as last read.
    private let storedSignIn: ObservedValue<SignInMethod>
    /// The window's shared parts.
    private let services: SessionServices
    package let list: RoomListViewController
    package let listModel: RoomListModel
    /// Account-wide counts, independent of the sidebar's page and filter.
    private var sidebarCounts: LiveQuery<SidebarUnreadCounts>?
    private(set) var unreadConversations = 0
    /// The room list's avatar images, from the account's media repository.
    package let avatars: RepositoryRoomAvatars
    /// The full-resolution photos of people the profile card, the person page and the profile panel show, from this
    /// account's media repository: a person shown while this account is shown is fetched with this account's credential
    /// from its homeserver and cached in its media store, never through another signed-in account.
    package let profilePhotos: ProfilePhotoImages
    /// The people's pictures this session's window has shown (R15): held by this session and its two avatar sources only,
    /// so they go when the window closes or the account leaves and the session is freed.
    package let keptPictures: KeptPictures
    /// The spaces rail beside the list.
    package let rail: SpacesRailViewController
    /// The rail and the list, as the window's sidebar shows them.
    package let sidebar: SessionSidebarController
    /// The Room menu's commands on the account.
    package let actions: RoomActions
    /// Only presses not yet handed to the room's send queue. An empty list means its writer is busy.
    var pollPresses: [EventId: [RoomActions.PollPress]] = [:]
    package let calls: AccountCalls
    /// A late call result to tell the user when they return to the conversation that asked for it.
    var pendingCallMessages: [RoomId: String] = [:]
    /// The per-room notification edits of Conversation › Hide Alerts (W7.2's backend, DESIGN.md 3.29).
    package let alerts: NotificationSettingsBackend
    /// The account's verification flows and their sheets.
    package let verifications: AccountVerifications
    package let settings: AccountSettings
    package let health: AccountHealthBanner
    /// Says each refused change of the person's settings no pane follows in the health footer, and takes it off its
    /// document's lane.
    package let refusedEdits: RefusedSettingEdits
    /// The timeline's image interest in the account's media repository.
    package let mediaInterest: RepositoryMediaInterest
    /// The inline pictures and custom emotes of the timeline's text, from the account's media repository.
    package let inlineImages: RepositoryInlineImages
    /// The timeline's link previews and their images, from the account's media repository (ES 1.5.8).
    package let linkPreviews: RepositoryLinkPreviews
    /// Sends the composer's files.
    package let mediaSends: MediaSends
    /// Sends stickers from image packs, placed as the composer's text would be (W14.7's picker).
    package let stickerSends: StickerSends
    /// Sends one-off locations, placed as the composer's text would be (W14.7's Add menu).
    package let locationSends: LocationSends
    /// Starts the polls the composer's poll editor writes, placed as its text would be (C44).
    package let pollSends: PollSends
    /// Fetches the originals the viewers show.
    package let mediaOpener: MediaOpener
    /// Opens media in Quick Look or a player window.
    package let viewing: MediaViewing
    /// Where the shown composer's typing notifications go (the composer holds it weakly).
    package let composing: ComposingCommands
    /// The account's "Send read receipts" choice, which a conversation never switched follows for its typing
    /// notifications as for its receipts ([D17]).
    package let receiptChoice: AccountReceiptChoice
    /// The account's active server notices, followed once the session watches (DC 9.11; W14.13, W14.8).
    package let serverNotices: AccountServerNotices
    /// Everything the window shows for the account outside its main content, which goes when the account leaves (3.19):
    /// every window, sheet, alert and late presentation of the account shows through it. A session is made once the
    /// registry listed its account, so it is admitted to the window's scopes (`AccountScopes.admit(_:)`) live.
    package let ui: AccountUIScope
    /// Called when the person chose a conversation in the list, or a view or space (`chooseFilter(_:)`: a rail tab or
    /// tile, the View menu, Go › Space), so the window counts it as their latest navigation: a destination still waiting
    /// (another account's notification, a link) lands nowhere after it, and open search results give way to it.
    /// A conversation supplies its room so the window can dismiss an overlay covering that room.
    package var personNavigated: (RoomId?) -> Void = { _ in }
    /// Shows every unread message, grouped by conversation, opening none (the empty pane's View Unreads, A61); the window
    /// sets it.
    package var showUnreads: () -> Void = {}
    /// The rail view the list shows (3.5.1) and, while another view is shown, the Home view's scope and filter, kept for
    /// the user's return to Home (3.5.6).
    package let listView = SessionListView()
    /// The most recent rail page stays warm. Its field editor and selection
    /// belong to the particular popover that showed it.
    private var peekModel: RoomListModel?
    private weak var visiblePeek: RoomListViewController?
    private var migration: MigrationProgressModel?
    package private(set) var shown = ShownRoom.none {
        didSet { shownChanged() }
    }
    /// Called when the shown room changed, so the window's chip, title, toolbar and menus follow it.
    package var shownChanged: () -> Void = {}
    /// Called after the list's filter changed (a rail tab, a space tile, a View menu item).
    package var filterChanged: () -> Void = {}
    /// The user's own display name as the server's profile holds it, read once the runtime runs and again whenever a
    /// commit changes the name the user's own member events state (a rename on another device): 3.19's account menu, the
    /// profile menu and the rail title the account with it. Nil while unread or when the profile names no one.
    /// Observable, so Settings' pane list names the account as soon as the read ends.
    package var ownName: UserText? {
        storedOwnName.value
    }
    /// The own display name as last read.
    private let storedOwnName = ObservedValue<UserText?>(nil)
    /// The user's own photo (`avatar_url`) as the server's profile holds it, read with `ownName` and again whenever the
    /// photo the user's own member events state changes (a new photo on another device): the rail's own avatar, the
    /// account menu, the profile menu and Settings' account row show it. Nil while unread or when the profile has none.
    /// Observable, so Settings' pane list draws the account's photo as soon as the read ends (the owner's R6).
    package var ownPhoto: MxcUri? {
        storedOwnPhoto.value
    }
    /// The own photo as last read.
    private let storedOwnPhoto = ObservedValue<MxcUri?>(nil)
    /// Called after `ownName` or `ownPhoto` changed.
    package var ownNameChanged: () -> Void = {}
    /// Called when the Show When I'm Online choice the rail's own avatar shows is read or changes, once the session
    /// watches it (after the first frame).
    package var ownPresenceChanged: () -> Void = {}
    /// Where the account stands in the shown room, which decides the composer's place (an invite, a left room).
    package private(set) var standing: RoomStandingModel?
    /// The request popover the standing bar's Ask Again opened last (tests and diagnostics).
    package private(set) var askAgainShown: AskToJoinPopoverController?
    /// The rooms whose Accept still runs, so a bar built for one again (the conversation shown again before its join
    /// ended) says "Joining…" too.
    private var acceptsRunning: Set<RoomId> = []
    /// Reopens a failed decision with its invitation and keeps pending actions from being sent twice.
    private let invitationBlocks = ObservedValue<[RoomId: InvitationBlockDecision]>([:])
    /// The rooms for which a block confirmation is being prepared or shown.
    private var askingToBlock: Set<RoomId> = []
    /// The invitation remains identifiable while its bulk decline waits or after a refusal.
    private let bulkDeclines = ObservedValue<[RoomId: BulkInvitationDecline]>([:])
    /// Only one confirmed subset uses this account's departure queue at a time.
    private var bulkDeclineRunning = false
    /// An accepted invitation waiting for the joined room's composer to become visible.
    private var focusAfterAcceptance: RoomId?
    /// Shows Ask Again's request popover under its button: a transient popover, as a directory row's ([C66]); a test
    /// replaces it so no popover window opens.
    package var showAsk: (AskToJoinPopoverController, NSView) -> Void = { content, anchor in FormPopovers.show(content, from: anchor) }
    /// Watches the timeline for an event a navigation asked for.
    private var eventWatch: EventShownWatch?
    /// Watches the timeline for the undelivered message the Dock's Not Delivered item asked for.
    private var undeliveredWatch: UndeliveredScrollWatch?
    /// Draft restores and selection writes.
    private let tasks: ModelTasks
    /// Each listed room's notification state, read ahead so a row's menu opens with its levels already in place.
    var rowNotifyStates: [RoomId: RoomNotificationState] = [:]
    /// Whether a read of `rowNotifyStates` is under way.
    private var readingRowNotify = false
    /// Each conversation's switches of this Mac, which the activity line carry-over reads once.
    private let switches: ConversationPreferences
    /// Which activity lines each of the account's conversations leaves out (DESIGN 3.8.8), read before a conversation
    /// opens and again at every change of the account's data.
    package let activityLines: SessionActivityLines
    /// The open thread card owns its timeline. Keep a weak reference to update its activity choices.
    private weak var threadActivityModel: TimelineModel?
    /// Whether the window offers the activity line choices; the carry-over runs only then.
    private let activityLinesOffered: Bool
    /// The conversation last kept as the selection the next launch opens on (written to `ui.sqlite` after its draft is
    /// restored); a search result shown beside the results is never kept.
    package private(set) var keptSelection: RoomId?
    /// The number of the latest conversation kept as the selection: each open restores its draft before writing it, so
    /// an earlier open whose draft read was slower writes nothing once a later one started.
    private var keptSelectionWriting = 0
    /// Runs once a shown conversation's draft was restored and before it is written as the kept selection; nothing in
    /// the app. Tests hold one here, as a slow draft read would, and let a later open write first.
    package var selectionKeeping: @MainActor (RoomId) async -> Void = { _ in }
    /// The standing bar's Accept and Decline, each followed to its end: a root of their own, apart from `tasks`, whose
    /// lifetime listener (`followServerFacts()`) never returns, so a caller can wait for every answer of the bar to have
    /// ended (`standingActionsSettled()`), whichever way it ended.
    private let standingTasks: ModelTasks
    /// Whether `startWatching()` ran.
    private var watching = false
    /// Whether `startFollowingOwnName()` ran.
    private var followingOwnName = false
    /// The people's presence the list's rows show, taken at the last presence change.
    private var shownPresence = ListPresence()
    /// Whether the session's own followers stopped for good (`stopFollowing()`).
    private var stopped = false
    /// The number `DraftKeeper.observeChanges` gave the session.
    private var draftsObserver: Int?
    /// Identifies the most recent list read so a slower result cannot replace newer reply drafts.
    private var draftRead = 0
    /// The same destinations that back Drafts & sent, without retaining any more message text.
    private(set) var draftCounts: [TimelineKey: Int] = [:]
    /// The replies this account can preview without opening an editor for every thread.
    var replyDrafts: [TimelineKey: DraftListing] {
        (services.drafts as? DraftKeeper)?.replies(of: surface.key) ?? [:]
    }
    /// Refreshes the Threads tab when its saved replies change.
    var replyDraftsChanged: () -> Void = {}
    /// Every composer the session made that is still alive (the shown room's and the thread card's): each one's
    /// suggestions name the account's people and rooms, so the account's departure dismisses them all.
    private let composers = NSHashTable<ComposerController>.weakObjects()
    /// The listening to the account's own profile reads, kept while the session follows the own name.
    private var ownProfileListening: OwnProfileRegistration?
    /// The shown conversation's typing line, which follows who else is typing in it (C59).
    package private(set) var shownTyping: ShownTyping?
    /// How far the history of every conversation is on this Mac, as Settings › Sync and the window's status show it.
    package let syncPage: SyncPageWatch

    /// The session of `surface` in the window whose shared parts are `services`, with the account's `calls`, its Settings
    /// and health banner over the process's `context`. `capabilities` start from the surface's registry row and server
    /// facts, and are shared with `calls`, so the session keeps both on the row and the stored facts.
    package init(
        surface: AccountSurface, services: SessionServices, calls: AccountCalls, capabilities: LiveCapabilities, context: SessionContext,
        activityLines firstActivityLines: ActivityLinesRead? = nil
    ) {
        tasks = ModelTasks(taskActivity: surface.feed.taskActivity)
        syncPage = SyncPageWatch(
            source: LeaseSyncPageSource(owner: surface.owner, readers: surface.readers, locale: services.locale, time: surface.time),
            taskActivity: surface.feed.taskActivity)
        activityLines = SessionActivityLines(readers: surface.readers, feed: surface.feed, tasks: tasks, first: firstActivityLines)
        standingTasks = ModelTasks(taskActivity: surface.feed.taskActivity)
        self.surface = surface
        self.services = services
        self.calls = calls
        ui = services.scopes.admit(surface.key)
        access = surface.account.access
        storedSignIn = ObservedValue(surface.account.signIn)
        self.capabilities = capabilities
        creationOffer = RoomCreationOffer(RoomCreationVersions(capabilities: surface.serverFacts.values.capabilities))
        listModel = RoomListModel(
            own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), reader: surface.readers, feed: surface.feed,
            scheduler: services.scheduler, freshness: services.freshness,
            locale: services.locale)
        var opener: (RoomId, OpenOrigin) -> Void = { _, _ in }
        let kept = KeptPictures(following: surface.media.repository.decodedPurges)
        keptPictures = kept
        avatars = RepositoryRoomAvatars(repository: surface.media.repository, kept: kept, readers: surface.readers)
        calls.coordinator.useAvatars(avatars)
        profilePhotos = ProfilePhotoImages(repository: surface.media.repository, kept: kept)
        list = RoomListViewController(
            environment: RoomListEnvironment(
                scheduler: services.scheduler, clock: services.clock, poster: services.poster, locale: services.locale, density: .compact,
                listSize: ListSize.reading(.standard), avatars: avatars, options: services.timeline.environment.options,
                open: { room, origin in opener(room, origin) }))
        if let disclosure = services.sidebarDisclosure?(surface.key) { list.rememberDisclosure(disclosure) }
        list.workspaceName = surface.account.userId.server.rawValue
        let filtered = listModel
        rail = SpacesRailViewController(
            scheduler: services.scheduler, reader: surface.readers, feed: surface.feed, locale: services.locale, account: surface.account.userId,
            avatars: avatars, clock: services.clock, choose: { filter in filtered.setFilter(filter) })
        sidebar = SessionSidebarController(list: list)
        let receiptSwitches = services.conversations, receiptAccount = surface.key
        actions = RoomActions(
            user: surface.account.userId, readers: surface.readers, echoes: surface.echoes, feed: surface.feed, commands: surface.commands,
            sends: surface.sends, owner: surface.owner, inbox: surface.inbox,
            conversationReceipts: { room in receiptSwitches.value(.readReceipts, of: room, account: receiptAccount) })
        mediaInterest = RepositoryMediaInterest(
            repository: surface.media.repository, scale: services.pane.hostWindow?.backingScaleFactor ?? 2, limit: services.downloadLimit,
            kept: KeptPictures(following: surface.media.repository.decodedPurges, cap: KeptPictures.timelineCap))
        inlineImages = RepositoryInlineImages(repository: surface.media.repository)
        linkPreviews = RepositoryLinkPreviews(
            previews: surface.media.repository, files: surface.media.repository, scale: services.pane.hostWindow?.backingScaleFactor ?? 2)
        mediaSends = MediaSends(media: surface.media, sends: surface.sends)
        let threadFallback = StoredThreadFallback(readers: surface.readers)
        stickerSends = StickerSends(sends: surface.sends, fallback: threadFallback, capabilities: capabilities)
        locationSends = LocationSends(sends: surface.sends, source: surface.location, fallback: threadFallback, capabilities: capabilities)
        pollSends = PollSends(sends: surface.sends, fallback: threadFallback, capabilities: capabilities)
        let macClock = surface.time.mac
        mediaOpener = MediaOpener(
            files: surface.media.repository, mark: ReceivedFileMark(clock: { macClock.now() }), downloads: surface.downloads,
            originalActivity: OriginalMediaActivity())
        viewing = MediaViewing(opener: mediaOpener, presentation: services.presentation)
        composing = ComposingCommands(commands: surface.commands, capabilities: capabilities, time: surface.time)
        let conversations = services.conversations
        switches = conversations
        activityLinesOffered = services.activityLinesOffered
        let key = surface.key
        let choice = AccountReceiptChoice(readers: surface.readers, feed: surface.feed)
        receiptChoice = choice
        composing.sendsTyping = { room in Self.sendsTyping(in: room, of: key, conversations: conversations, choice: choice) }
        serverNotices = AccountServerNotices(readers: surface.readers, feed: surface.feed, events: surface.events, clock: surface.time.continuous)
        verifications = AccountVerifications(
            device: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), readers: surface.readers,
            feed: surface.feed, commands: surface.commands, time: surface.time)
        let flows = verifications
        let settings = AccountSettings(surface: surface, context: context.settings, capabilities: capabilities, freshness: services.freshness) { target in
            await flows.request(target)
        }
        self.settings = settings
        settings.endCalls = { [weak calls] in
            if let calls {
                _ = await AccountCalls.hangUp([calls], waitingAtMost: AccountCalls.departureHangUpBound)
            }
        }
        alerts = NotificationSettingsBackend(surface: surface, preferences: context.settings.preferences)
        refusedEdits = RefusedSettingEdits(surface: surface)
        health = AccountHealthBanner(
            account: surface.key, inputs: context.health, security: { settings.security }, actions: context.bannerActions,
            fullAccount: { capabilities.current.tokenAccess == .member })
        health.storeStandingChanged = { [weak self] in
            guard let self, let model = self.standing else {
                return
            }
            self.applyStanding(of: model)
        }
        settings.followHeldHealth(of: health)
        // The account's rings follow its standing at once: a lock, a suspension, an ended sign-in or a lost network path
        // takes away or disables what the ring mirror, the header's Join and Window › Answer Call offer (`RingResponse`).
        let coordinator = calls.coordinator
        coordinator.update(health.ringStanding)
        health.ringStandingChanged = { [weak health, weak coordinator] in
            guard let health else {
                return
            }
            coordinator?.update(health.ringStanding)
        }
        opener = { [weak self] room, origin in
            self?.openFromConversationList(room, origin: origin)
        }
        list.prepareConversation = { [weak self] room in
            self?.prepareConversations([room], after: .milliseconds(50))
        }
        list.onFilterChange = { [weak self] filter in
            self?.announce(filter.announcement)
        }
        list.emptyAccountActions = { [weak self] in
            guard let self, let router = self.services.pane.hostWindow?.delegate as? FabricMenuRouter else { return [] }
            return Self.firstConversationActions(through: router)
        }
        list.emptyAccountChanged = { [weak self] in self?.updateFirstConversationCard() }
        list.displayedChanged = { [weak self] in
            self?.updateFirstConversationCard()
            self?.learnRoomNames()
            self?.readRowNotifyStates()
            // Another conversation can acquire or lose the open one's name.
            guard let self, let room = shownRoom,
                  let owner = services.pane.hostWindow?.windowController as? MainWindowController,
                  owner.session === self, let facts = owner.shownFacts, facts.room == room,
                  owner.header.content?.addressLabel != list.displayed.first(where: { $0.id == room && $0.directPeer == facts.face.person })?.addressLabel
            else { return }
            owner.refreshShell()
        }
        list.exploreUnjoined = { [weak self] space in
            guard let self, self.drawsInWindow, let owner = self.services.pane.hostWindow?.windowController as? MainWindowController,
                  owner.offered(.browseSpace, in: self) else { return nil }
            return { [weak self, weak owner] in
                guard let self, self.drawsInWindow, self.listModel.filter == .space(space) else { return }
                owner?.presentSpaceExplorer(of: space)
            }
        }
        list.spaceName = { [weak self] space in
            guard let self, let item = self.rail.displayed.first(where: { $0.id == space }) else { return nil }
            return RoomListText.title(item.title, locale: self.services.locale)
        }
        list.findField.leaveEmpty = { [weak self] in
            guard let self, drawsInWindow else { return }
            if let room = shownRoom, services.focus.focus(.mainComposer(room)) == .focused { return }
            services.focus.focus(.roomList)
        }
        // An empty sidebar result can continue as an editable workspace search. The shared field editor
        // changes owners, so restore a stable destination instead of the old sidebar editor on Escape.
        list.searchAccount = { [weak self] text in
            guard let self, self.drawsInWindow, let owner = self.services.pane.hostWindow?.windowController as? MainWindowController else { return }
            owner.searchField.submitFromSidebar(text)
            owner.search?.returnFocus = self.shownRoom == nil ? .roomList : .composer
        }
        list.show(listModel)
        followSidebarCounts()
        followPresence()
        migration = MigrationProgressModel(readers: surface.readers, feed: surface.feed) { [weak self] progress in
            self?.migrationChanged(progress)
        }
        followServerFacts()
        refreshDraftMarks()
        followDrafts()
        ownWindows()
    }

    /// Takes the visibility, validation and commands from the existing File menu.
    private static func firstConversationActions(through router: FabricMenuRouter) -> [StateAction] {
        let choices: [(FabricMenuAction, String)] = [
            (.newMessage, L10n.menuNewMessage()), (.browsePublicRooms, L10n.menuBrowsePublicRooms()),
        ]
        return choices.compactMap { action, title in
            let item = NSMenuItem(title: title, action: action.selector, keyEquivalent: "")
            guard router.validateMenuItem(item) else { return nil }
            return StateAction(title: title) { [weak router] in
                guard let router, router.validateMenuItem(item) else { return }
                router.perform(action, sender: item)
            }
        }
    }

    /// Until a room is chosen, offer shortcuts without previewing messages.
    /// The explicit All unreads command can use this whole pane for reading.
    func updateFirstConversationCard() {
        guard drawsInWindow, shownRoom == nil, listView.tab != .mentions else { return }
        let pane = services.pane
        guard !(pane.tabContent is UnreadsListViewController) else { return }
        if list.emptyAccountView == nil {
            FirstConversationCard.dismiss(in: pane)
            if !UnreadsWaitingCard.isShown(in: pane) {
                guard case .status(let message) = pane.content, message == AppCopy.noRoomSelected else { return }
            }
            if let groups = sidebar.replacement as? UnreadsListViewController {
                sidebar.showReplacement(nil)
                pane.showTabContent(groups)
                if let window = pane.hostWindow { services.focus.register(list.table, as: .roomList, in: window) }
            } else if unreadConversations > 0 {
                UnreadsWaitingCard.show(in: pane, count: unreadConversations, locale: services.locale, session: self)
            } else {
                UnreadsWaitingCard.dismiss(in: pane)
            }
        } else if case .status(let message) = pane.content,
                  message == AppCopy.noRoomSelected || FirstConversationCard.isShown(in: pane) {
            FirstConversationCard.show(in: pane, actions: list.emptyAccountActions())
        }
    }

    /// Registers with the account's scope the containers that open windows of their own: the media viewers (each
    /// releasing its decrypted file and cancelling any pending preview), the call window and ring mirror (never
    /// again) and the suggestions and emoji pickers of every composer the session made (the shown room's, the thread
    /// card's and the edits in place made from them), so the account's departure closes them all.
    private func ownWindows() {
        let viewing = viewing
        let calls = calls
        let composers = composers
        ui.own(.mediaViewers) {
            viewing.closeAll()
        }
        ui.own(.callSurfaces) {
            calls.closeSurfaces()
        }
        ui.own(.composerSuggestions) {
            for composer in composers.allObjects {
                composer.dismissSuggestions()
            }
        }
    }

    /// Whether the session may draw into the window's shared timeline and pane: its account is still signed in (its
    /// scope is live) and the window shows this session. A late completion of another account's work (a read, a chat's
    /// answer, a leave's confirmation) never replaces what the window shows.
    package var drawsInWindow: Bool {
        ui.isLive && services.shownSession() === self
    }

    /// The registry row of the account changed (`accountsChanged`): a guest's upgrade makes its row a member's that signed
    /// in with a password, and the models offer a member's actions from now on (ES 1.4.7; DESIGN 3.24.2). The method is
    /// taken before the capabilities change, so whatever follows the access reads the row's method.
    package func accountChanged(_ row: RegisteredAccount) {
        guard row.key == surface.key else {
            return
        }
        if storedSignIn.value != row.signIn {
            storedSignIn.value = row.signIn
        }
        access = row.access
        let current = capabilities.current
        capabilities.update(AccountCapabilities(access: row.access, versions: current.versions, policy: current.policy))
    }

    /// The person page's profile of `user`: the server's lookup with the photo and the time zone the same answer names,
    /// so the page's name, photo and local time are one profile's; the zone only from a server advertising v1.16, the
    /// first version that defines `m.tz` (3.13.13). For a guest whose lookup did not name the user (a server may refuse
    /// its token-less profile read) the name and photo come from one stored member event instead, without the error
    /// (ES 1.4.7).
    package func personProfile(of user: UserId) async -> ServerProfile {
        var profile = await surface.admin.profiles.profileWithPhoto(of: user)
        if !definesTimeZones {
            profile = profile.withoutTimeZone
        }
        guard case .guest = capabilities.current.tokenAccess else {
            return profile
        }
        switch profile.lookup {
        case .found(.some), .cancelled:
            return profile
        case .found(.none), .notFound, .failed:
            do {
                let stored = try await surface.readers.read { snapshot throws(StoreFailure) in
                    try StoredMemberNames.profile(of: user, preferring: nil, in: snapshot)
                }.value
                switch stored.name {
                case .named(let name): return ServerProfile(lookup: .found(name), photo: stored.photo.uri)
                case .unnamed: return profile
                }
            } catch {
                Log.ui.error("a member's stored profile could not be read: \(cases: error)")
                return profile
            }
        }
    }

    /// The time zone `user` shares in their profile (`m.tz`, owner decision 7), for their details' local time: read
    /// only when the account's server advertises v1.16, the first version that defines `m.tz` (DESIGN [S13]'s decided
    /// exception to owner decision 15: before it a value under that key comes from an unstable implementation).
    package func sharedTimeZone(of user: UserId) async -> TimeZoneLookup {
        guard definesTimeZones else {
            return .beforeProfileFields
        }
        return await surface.admin.profiles.sharedTimeZone(of: user)
    }

    /// Whether the account's server advertises v1.16, the first version that defines `m.tz`.
    private var definesTimeZones: Bool {
        guard case .known(let versions) = capabilities.current.versions else {
            return false
        }
        return versions.advertises(atLeast: AccountManagementPolicy.profileFieldsVersion)
    }

    /// Reads which of the account's rooms hold an unsent draft and how many drafts the Drafts tab lists, and gives them to
    /// the sidebar's rows and its Drafts & sent link, after a draft was kept for the conversation the person left, whenever
    /// the window's drafts change and when the session starts (C-241).
    package func refreshDraftMarks() {
        guard !stopped else { return }
        let drafts = services.drafts
        let account = surface.key
        draftRead += 1
        let revision = draftRead
        tasks.spawn { [weak self] in
            guard let rooms = try? await drafts.roomsWithDrafts(of: account) else {
                return
            }
            // The sidebar counts readable drafts without loading every conversation and reply.
            let listed = try? await drafts.drafts(of: account)
            guard let self, !stopped, revision == draftRead else { return }
            list.draftRooms = rooms
            guard let listed else { return }
            draftCounts = Dictionary(listed.map { ($0.key, 1 + $0.earlierCount) }, uniquingKeysWith: max)
            list.draftCount = draftCounts.values.reduce(0, +)
            replyDraftsChanged()
        }
    }

    private func followSidebarCounts() {
        let query = LiveQuery(definition: SidebarUnreadCounts(), parameters: NoBindings(),
                              reader: surface.readers, feed: surface.feed, scheduler: services.scheduler)
        sidebarCounts = query
        query.start { [weak self] change in
            guard let self, case .output(let totals, _) = change else { return }
            self.list.threadHighlightCount = totals.threadHighlights
            self.visiblePeek?.threadHighlightCount = totals.threadHighlights
            if self.unreadConversations != totals.conversations {
                self.unreadConversations = totals.conversations
                self.activityPage?.unreadConversationsChanged()
                if self.shownRoom == nil { self.updateFirstConversationCard() }
            }
        }
    }

    /// Reads the draft marks again whenever a draft of the window is held, saved, sent or deleted.
    private func followDrafts() {
        guard let keeper = services.drafts as? DraftKeeper else { return }
        draftsObserver = keeper.observeChanges { [weak self] in
            self?.replyDraftsChanged()
            self?.refreshDraftMarks()
        }
    }

    /// Keeps the capabilities on the stored server facts: the versions decide a guest's version-gated actions (removing
    /// the display name from v1.16, redaction from v1.18), and the account-management policy what the server lets any
    /// account do with its own account (owner decision 15). It subscribes before its first read, so a change recorded
    /// between the surface's read and this one is never missed.
    private func followServerFacts() {
        let subscription = surface.feed.subscribe([.serverFacts])
        let readers = surface.readers
        tasks.spawn { [weak self] in
            await self?.readServerFacts(readers)
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.readServerFacts(readers)
            }
        }
    }

    /// The messages whose media the window shows besides `viewing`'s windows (its in-place media viewer),
    /// which the window sets.
    package var shownMediaElsewhere: @MainActor () -> [EventId] = { [] }
    /// Takes the media of the deleted messages among `shownMediaElsewhere` off the window, which the window sets.
    package var mediaDeleted: @MainActor (Set<EventId>) -> Void = { _ in }

    /// Takes a deleted message's media off the screen (DC 8.7; the owner's order of 2026-11-17: whoever deleted a picture
    /// for everyone does not leave it on other people's screens for as long as a window stays open). At every committed
    /// redaction the messages whose media a viewer shows are read again, and those the store now holds deleted leave: the
    /// Quick Look and player windows showing them close, each deleting its decrypted copy, and the window's media viewer
    /// drops their pictures, showing the next or closing when none is left (`mediaDeleted`).
    private func followDeletedMedia() {
        let subscription = surface.feed.subscribe([.redactions])
        let readers = surface.readers
        tasks.spawn { [weak self] in
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.removeDeletedMedia(readers)
            }
        }
    }

    /// Reads which shown messages were deleted and takes their media off the screen.
    private func removeDeletedMedia(_ readers: ReaderPool) async {
        let shown = viewing.shownEvents + shownMediaElsewhere()
        guard !shown.isEmpty else {
            return
        }
        let deleted: Set<EventId>
        do {
            deleted = try await readers.read { snapshot throws(StoreFailure) in try RedactedMedia.deleted(among: shown, in: snapshot) }.value
        } catch {
            Log.ui.error("the deleted media on screen could not be read: \(cases: error)")
            return
        }
        guard !deleted.isEmpty else {
            return
        }
        viewing.close(showing: deleted)
        mediaDeleted(deleted)
    }

    /// The new conversations held for want of a connection, as the list's top shows them (DESIGN 3.12.3), oldest first.
    private(set) var heldConversations: [HeldConversation] = []

    /// Keeps the list's top showing the held new conversations: read at start and at every change of the queue (a hold,
    /// a Send Now, a removal), each named by its people as the account's member events name them. It subscribes before its
    /// first read.
    private func followHeldConversations() {
        let subscription = surface.feed.subscribe([.outgoing])
        let readers = surface.readers
        tasks.spawn { [weak self] in
            await self?.readHeldConversations(readers)
            for await _ in subscription.wakeups {
                _ = subscription.drain()
                await self?.readHeldConversations(readers)
            }
        }
    }

    /// Reads the held new conversations and their people's names, and shows them.
    private func readHeldConversations(_ readers: ReaderPool) async {
        let read: [HeldConversationLine]
        do {
            read = try await readers.read { snapshot throws(StoreFailure) -> [HeldConversationLine] in
                let held = try HeldConversations.all(in: snapshot)
                let profiles = try StoredMemberNames.profiles(of: held.flatMap(\.people), in: snapshot)
                return held.map { conversation in
                    let names = conversation.people.map { person in
                        if case .named(let named)? = profiles[person]?.name, let name = RoomCopy.profileName(.found(named)) { return name }
                        return person.rawValue
                    }
                    return HeldConversationLine(held: conversation, names: names)
                }
            }.value
        } catch {
            Log.ui.error("the held new conversations could not be read: \(cases: error)")
            return
        }
        heldConversations = read.map { line in line.held }
        list.showHeld(
            read.map { line in
                if let room = line.held.room { .room(name: room) } else { .message(names: ListFormatter.localizedString(byJoining: line.names)) }
            })
    }

    /// Reuse only data from the requested scope. In particular, the first
    /// keystroke in DMs must never select a row left behind by Home.
    func peekList(showing filter: RoomListFilter, open: @escaping (RoomId, OpenOrigin) -> Void) -> RoomListViewController {
        let model: RoomListModel
        if let peekModel, peekModel.filter == filter {
            model = peekModel
        } else {
            model = RoomListModel(
                own: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), reader: surface.readers,
                feed: surface.feed, scheduler: services.scheduler, freshness: services.freshness, locale: services.locale)
            model.setFilter(filter)
            peekModel = model
        }
        let card = RoomListViewController(
            environment: RoomListEnvironment(
                scheduler: services.scheduler, clock: services.clock, poster: services.poster, locale: services.locale, density: .compact,
                listSize: ListSize.reading(.standard), avatars: avatars, options: services.timeline.environment.options, open: open))
        card.workspaceName = list.workspaceName
        card.presence = list.presence
        card.accountMenu = list.accountMenu
        card.spaceMenu = list.spaceMenu
        card.spaceName = list.spaceName
        card.threadHighlightCount = list.threadHighlightCount
        card.draftRooms = list.draftRooms
        card.draftCount = list.draftCount
        card.links = list.links
        card.show(model)
        visiblePeek = card
        return card
    }

    /// Shows the people's presence on the list's one-to-one rows (C29, C34), as Slack's DM rows, and follows each report;
    /// a guest receives no presence, so its rows show none. The relay wakes for typing and receipts too: the rows redraw
    /// only when a presence state changed, and read it from the one snapshot taken at that change.
    private func followPresence() {
        let relay = surface.ephemeral
        _ = shownPresence.take(relay.snapshot())
        list.presence = { [weak self] user in
            guard let self else {
                return .person(nil)
            }
            if case .guest = self.capabilities.current.tokenAccess {
                return .guestAccount
            }
            return .person(self.shownPresence.state(of: user))
        }
        let changes = relay.changes()
        tasks.spawn { [weak self] in
            for await _ in changes {
                guard let self else {
                    return
                }
                if self.shownPresence.take(relay.snapshot()) {
                    self.list.presenceChanged()
                    self.directoryPage?.presenceChanged()
                }
            }
        }
    }

    /// Reads the stored server facts once and takes their versions, policy and room versions; a failed read keeps the
    /// current ones.
    private func readServerFacts(_ readers: ReaderPool) async {
        do {
            let stored = try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
            capabilities.update(AccountCapabilities(access: access, versions: stored.values.versions, policy: AccountManagementPolicy(stored)))
            creationOffer = RoomCreationOffer(RoomCreationVersions(capabilities: stored.values.capabilities))
        } catch {
            Log.ui.error("stored server facts unreadable for capabilities: \(cases: error)")
        }
    }

    /// Starts what the session watches beyond the window's launch content (its verification flows, its health banner,
    /// its active server notices, the receipt choice its typing notifications follow, the Show When I'm Online choice
    /// the profile menu shows and the held new conversations at the list's top), once the first frame is drawn: nothing
    /// of it may delay the launch (ES 1.9).
    package func startWatching() {
        guard !watching, !stopped else {
            return
        }
        watching = true
        sweepMediaAfterLaunch()
        verifications.start()
        health.start()
        // The choices are followed from the start, not only once a conversation opens: the sidebar's View › Show Joins
        // and Leaves checkmark and every conversation opened later read them.
        activityLines.changed = { [weak self] in self?.activityLinesChanged() }
        activityLines.follow()
        if access.tokenAccess == .member {
            refusedEdits.refused = { [weak health] change in
                health?.refused(change)
            }
            refusedEdits.start()
        }
        serverNotices.start()
        receiptChoice.start()
        followHeldConversations()
        followDeletedMedia()
        carryActivityLines()
        settings.presence.changed = { [weak self] in
            self?.ownPresenceChanged()
        }
    }

    /// The account's activity line choices changed: the open conversation leaves out what it leaves out now, its window
    /// read again around the row the person reads (`TimelineModel.showActivity(_:)`), without asking the server.
    private func activityLinesChanged() {
        if case .room(let room, let model, _) = shown {
            model.showActivity(activityLines.visibility(of: room))
        }
        if let model = threadActivityModel {
            model.showActivity(activityLines.visibility(of: model.key.room))
        }
    }

    /// Carries this Mac's old Show Joins and Leaves switches into the account's activity line choices, once per account
    /// (`ActivityLinesCarryOver`), in the background of the account's scope.
    private func carryActivityLines() {
        guard activityLinesOffered else {
            return
        }
        let account = surface.key
        let switches = switches
        let backend = surface.activityLines
        let capabilities = capabilities.current
        tasks.spawn {
            let outcome = await ActivityLinesCarryOver.run(for: account, switches: switches, backend: backend, capabilities: capabilities)
            if case .carried(let rooms) = outcome, !rooms.isEmpty {
                Log.ui.notice("carried the joins-and-leaves switches of \(rooms.count) conversations into the activity line choices")
            }
        }
    }

    /// The launch sweep of the account's media (ES 1.5.3, 1.5.6, 1.10 step 5), once the first frame is drawn and in the
    /// background of the account's scope, so nothing a person waits on waits for it: the cache's files without rows and
    /// rows without files, its partial downloads beyond their allowance, and the decrypted copies of processes that no
    /// longer run. It lists the account's cache folder and Fabric's temporary folder, never the user's temporary folder.
    private func sweepMediaAfterLaunch() {
        let repository = surface.media.repository
        ui.spawn { _ in
            do throws(MediaStorageFailure) {
                let report = try await repository.sweepAfterLaunch()
                if report.orphanFiles + report.orphanRows + report.partialFiles > 0 {
                    Log.media.notice(
                        "the media sweep removed \(report.orphanFiles, privacy: .public) files without rows, \(report.orphanRows, privacy: .public) rows without files and \(report.partialFiles, privacy: .public) partial downloads")
                }
            } catch {
                Log.media.error("the media sweep could not finish: \(cases: error)")
            }
        }
    }

    /// The account left (signed out or removed, 3.19): the session's own followers stop at once, whoever still holds the
    /// session, so nothing reads from a surface whose inbox is closed: the verification flows, the health banner, the
    /// server notices, the receipt choice, the presence of the list's people and the Show When I'm Online choice, the
    /// own name, the stored server facts and the shown conversation's typing line, whose `TypingModel` goes with it, so
    /// its listeners stop reading the account's typing and memberships; the account's Forward… reach is let go, and no
    /// timeline made later gets one. Nothing starts them again.
    package func stopFollowing() {
        stopped = true
        heldSent = nil
        heldFiles = nil
        interruptedFirstMessages.removeAll()
        (services.drafts as? DraftKeeper)?.forgetSessionDrafts(of: surface.key)
        sidebarCounts = nil
        tasks.cancelAll()
        shownTyping?.end()
        shownTyping = nil
        forwarding = nil
        verifications.stop()
        health.stop()
        refusedEdits.stop()
        serverNotices.stop()
        receiptChoice.stop()
        ownProfileListening = nil
        if let draftsObserver, let keeper = services.drafts as? DraftKeeper {
            keeper.stopObserving(draftsObserver)
        }
        draftsObserver = nil
        settings.stopFollowing()
    }

    /// The account's Forward… reach, made at its first use and kept for every timeline after it; none once the
    /// followers stopped.
    package func forwardReach() -> ForwardReachModel? {
        guard !stopped else {
            return nil
        }
        if let forwarding {
            return forwarding
        }
        let made = ForwardReachModel(own: surface.account.userId, reader: surface.readers, feed: surface.feed, scheduler: services.scheduler)
        forwarding = made
        return made
    }

    /// A live reading of `room`'s power rules, for a form that follows them while it shows (Add People's Add, C-87); nil
    /// once the followers stopped.
    package func roomCapabilities(of room: RoomId) -> RoomCapabilitiesModel? {
        guard !stopped else {
            return nil
        }
        return RoomCapabilitiesModel(room: room, own: surface.account.userId, reader: surface.readers, feed: surface.feed, scheduler: services.scheduler)
    }

    /// The tasks of the session's own followers still running (tests check it returns to zero once they stopped).
    package var runningFollowers: Int {
        tasks.count + verifications.runningTasks + health.runningTasks + serverNotices.runningTasks + receiptChoice.runningTasks
            + settings.runningFollowers
    }

    /// The Show When I'm Online choice as last read; not read before the session watches it, so nothing of it is read
    /// before the first frame.
    package var showOnline: OnlineVisibility {
        watching ? settings.presence.showOnline : .notRead
    }

    /// Starts following the user's own display name, which asks the server: once the runtime runs, so a quit during the
    /// launch sends nothing. The name comes from the account's shared profile reads (`AccountSettings.ownProfile`),
    /// which read the profile when they start and again whenever a commit changes the name or photo the user's own
    /// member events state (a change on another device), once for this name and Settings' profile together.
    package func startFollowingOwnName() {
        guard !followingOwnName, !stopped else {
            return
        }
        followingOwnName = true
        let reads = settings.ownProfile
        ownProfileListening = reads.observe { [weak self] state, _ in
            self?.ownProfileRead(state)
        }
        if case .loaded = reads.latest {
            ownProfileRead(reads.latest)
        }
        reads.startFollowing()
    }

    /// The app became active: the own profile is read again, at most once per `OwnProfileReads.activationSpacing`, for
    /// what another device may have changed that no member event carries (`m.tz`); nothing before the session follows
    /// its own name or after it stopped.
    package func activated() {
        guard followingOwnName, !stopped else {
            return
        }
        settings.reread(.activated)
        personActivated?()
    }

    /// Told of each activation while the window shows a person's page or panel (`PersonProfileWatch`), which reads
    /// their profile again at most once per `OwnProfileActivationSpacing.interval` for what no member event carries.
    var personActivated: (@MainActor () -> Void)?

    /// A read of the own profile ended: its display name is the account's name, none when it names no one; an
    /// unreadable profile keeps what was known.
    private func ownProfileRead(_ state: OwnProfileState) {
        guard case .loaded(let profile) = state else {
            return
        }
        let name = profile.displayName.flatMap { $0.isEmpty ? nil : UserText($0) }
        guard name != ownName || profile.avatar != ownPhoto else {
            return
        }
        if profile.avatar != ownPhoto {
            storedOwnPhoto.value = profile.avatar
        }
        if name != ownName {
            storedOwnName.value = name
        }
        ownNameChanged()
    }

    /// Room pills show the rooms' names as the account's list holds them, never the text a sender wrapped them in; a
    /// name the list gives after the rows were laid out (at launch, or a rename) reads the rows naming it anew.
    /// Reads the notification state of each listed room the cache does not hold yet.
    private func readRowNotifyStates() {
        let rooms = list.displayed.filter { $0.standing == .member && $0.face == .room && rowNotifyStates[$0.id] == nil }.map(\.id)
        guard !readingRowNotify, !rooms.isEmpty else {
            return
        }
        readingRowNotify = true
        let readers = surface.readers
        let user = surface.account.userId
        tasks.spawn { [weak self] in
            let read = try? await readers.read { snapshot throws(StoreFailure) in
                try rooms.map { room throws(StoreFailure) in try NotificationRulesReading.room(room, of: user, in: snapshot) }
            }.value
            guard let self else {
                return
            }
            self.readingRowNotify = false
            for state in read ?? [] where self.rowNotifyStates[state.room] == nil {
                self.rowNotifyStates[state.room] = state
            }
        }
    }

    private func learnRoomNames() {
        let renamed = services.timeline.environment.textLayout.names.learn(rooms: listModel.content.items.compactMap { item in
            guard case .plain(let name) = item.title else {
                return nil
            }
            return (id: item.id, alias: nil, name: name)
        })
        services.timeline.roomsRenamed(renamed)
    }

    /// Whether the window shows the account's launch content (ES 1.9 steps 3 and 4): the first page of rooms applied to
    /// the list (or the account's empty or unreadable list) and, when a room was selected at launch, its cached window
    /// applied to the timeline.
    package var firstFrameReadiness: FirstFrameReadiness {
        let rooms: Int
        if !list.displayed.isEmpty {
            rooms = list.displayed.count
        } else {
            switch listModel.content {
            case .loaded(let loaded) where loaded.value.items.isEmpty: rooms = 0
            case .failed: rooms = 0
            case .loading, .loaded, .failedKeeping: return .waiting
            }
        }
        guard case .room(_, let model, _) = shown else {
            return .shown(rooms: rooms)
        }
        switch model.content {
        case .loading:
            return .waiting
        case .loaded, .failedKeeping, .failed:
            return services.timeline.displayed.isEmpty && !model.rows.isEmpty ? .waiting : .shown(rooms: rooms)
        }
    }

    /// The room shown, if any.
    package var shownRoom: RoomId? {
        guard case .room(let room, _, _) = shown else {
            return nil
        }
        return room
    }

    /// The timeline the shown room shows (main or a thread), if a room is shown.
    package var shownThread: ThreadSelection? {
        guard case .room(_, let model, _) = shown else {
            return nil
        }
        return model.key.thread
    }

    /// Go › Space 1 to 9: filters the list to the rail's space in `slot`, selecting it in the rail; false when the rail
    /// has fewer spaces.
    @discardableResult
    package func selectSpace(_ slot: SpaceSlot) -> Bool {
        let index = slot.rawValue - 1
        guard rail.displayed.indices.contains(index) else {
            return false
        }
        chooseScope(.space(rail.displayed[index].id))
        return true
    }

    /// The combined progress of the running data migrations, which the footer shows as its migration line (DESIGN.md
    /// 3.20.2).
    package var migrationProgress: MigrationProgress {
        migration?.progress ?? .none
    }

    /// A space tile, Go › Space or the View menu's space chose `scope` (a space, or the whole account when the chosen
    /// tile is clicked again): it becomes the Home view's scope and the Home view shows (3.5.1).
    package func chooseScope(_ scope: RoomListFilter, restoringConversation: Bool = true) {
        let before = (filter: listModel.filter, tab: listView.tab)
        if let room = roomToRestore, before.tab == .home { scopeRooms[before.filter] = room }
        scopeChanged = restoringConversation && (scopeChanged || scope != before.filter || before.tab != .home)
        listView.scoped(scope)
        chooseFilter(scope, startsNavigation: restoringConversation)
        announceView(after: before)
    }

    /// An invitation can open from any space. Once joined, show it in the account list if that space does not contain it.
    func revealInvitation(_ room: RoomId, fromNotification: Bool = false) {
        if listView.tab != .home {
            if fromNotification { chooseScope(.all) }
            else if listView.tab == .mentions {
                homeVisit = RailConversation(room: room, draftAfter: nil)
                acceptedActivityRoomToReveal = room
            }
        } else if case .space = listModel.filter, !list.space.contains(room) {
            chooseScope(.all)
        }
        listModel.revealRoom(room)
        list.revealJoinedRoom(room)
    }

    /// A display hint for the current creation only. Synced names and permissions
    /// always come from the store.
    private var creation: (room: RoomId, heading: CreatedConversationHeading)?

    func creationHeading(for room: RoomId) -> CreatedConversationHeading? {
        creation?.room == room ? creation?.heading : nil
    }

    /// Opens a new conversation and reveals it in a list that can actually contain it.
    func showCreatedRoom(_ room: RoomId, direct: Bool, place: CreationPlace = .standalone, heading: CreatedConversationHeading? = nil) {
        creation = heading.map { (room, $0) }
        var placement: RoomId?
        switch listView.tab {
        case .home:
            if listView.showsUnreads {
                chooseScope(.all)
            } else if case .space(let space) = listModel.filter {
                // The server returned the new ID before the space's child list caught up. The
                // creation choice already tells this visit whether the room belongs here.
                if place == .inSpace(space) { placement = space } else { chooseScope(.all) }
            }
        case .directMessages:
            if !direct { chooseScope(.all) }
        case .mentions:
            chooseScope(.all)
        }
        show(room, anchor: .liveEnd, thread: .main, focusConversation: true, revealingIn: placement.map(RoomListFilter.space))
        listModel.revealRoom(room)
        list.revealJoinedRoom(room, clearingSearchAndTag: true)
    }

    /// Remember the writing surface as well as the selected row. A saved note above
    /// an empty field must stay there, while a half-written sentence should continue.
    private struct RailConversation {
        let room: RoomId
        /// The last message when we left a sentence in the field.
        let draftAfter: LatestItemRecord?

        func resumesDraft(in items: [RoomListItem]) -> Bool {
            guard let draftAfter else { return false }
            guard let now = items.first(where: { $0.id == room }), case .event = now.latest else { return true }
            // An unread in this conversation can be a new question. Offer
            // the older note separately, just as a click on the unread would.
            return now.latest == draftAfter || !SidebarLayout.isUnread(now)
        }
    }

    private func leavingConversation(_ room: RoomId) -> RailConversation {
        let writer = services.pane.composer
        let key = TimelineKey(account: surface.key, room: room, thread: .main)
        guard writer?.draftKey == key, writer?.hasActiveDraft == true else { return RailConversation(room: room, draftAfter: nil) }
        let latest = list.displayed.first { $0.id == room }?.latest ?? .none
        return RailConversation(room: room, draftAfter: latest)
    }

    /// Closing a DM is an explicit choice to browse. Keep its cursor without
    /// opening the next person who happens to move to the top of the list.
    private enum DirectVisit {
        case reading(RailConversation)
        case browsing(RoomId)
    }
    private var directVisit: DirectVisit?
    private var directConversation: RailConversation? {
        if case .reading(let visit) = directVisit { return visit }
        return nil
    }
    private var homeVisit: RailConversation?

    /// Only the other tab's remembered conversation can bring a thread back.
    /// A closed DM leaves a browsing position, not a destination for typing.
    func returningConversation(on tab: RailTab) -> RoomId? {
        guard !showsPreview, !scopeChanged else { return nil }
        switch (listView.tab, tab) {
        case (.directMessages, .home) where listView.home == .all:
            return homeVisit?.room
        case (.home, .directMessages):
            if showingDirectConversation { return nil }
            return directConversation?.room
        default:
            return nil
        }
    }

    /// A Home tab change can restore its previously open conversation after the room list arrives.
    private var restoresHomeRoom = false
    /// A channel joined in Activity waits until Home actually shows its sidebar before scrolling to its row.
    private var acceptedActivityRoomToReveal: RoomId?
    /// The last conversation shown in each Home scope, which Slack reopens when its workspace is chosen again.
    private var scopeRooms: [RoomListFilter: RoomId] = [:]
    /// Whether the Home scope changed since the rows last reached the window.
    private var scopeChanged = false

    /// Until a scope's rows arrive, the visible conversation still belongs to the preceding scope.
    /// Once they do, remember the requested room even if its local transcript is still opening.
    private var roomToRestore: RoomId? {
        guard !scopeChanged, !showsPreview else { return nil }
        return selectedConversation
    }

    /// Search belongs to the conversation just chosen, even before the
    /// requested sidebar has enough rows to begin the transcript read.
    var selectedConversation: RoomId? {
        if let targetOpening { return targetOpening.room }
        if scopeChanged {
            if restoresHomeRoom, listModel.filter == .all { return homeVisit?.room ?? shownRoom }
            if listView.tab == .directMessages, !showingDirectConversation { return directConversation?.room }
        }
        return shownRoom
    }

    private var showingDirectConversation: Bool {
        list.displayed.contains { $0.id == shownRoom && $0.directness == .direct }
    }

    /// Choosing another conversation starts a message. Back, a draft choice
    /// and returning Home resume the earlier work at its insertion point.
    func startsMessage(in room: RoomId, from source: RoomId?, mark: SearchRoomMark? = nil) -> Bool {
        guard source != room else { return false }
        if let item = listModel.content.items.first(where: { $0.id == room }) ?? peekModel?.content.items.first(where: { $0.id == room }) {
            return item.standing == .member && !item.ownConversation
        }
        // The switcher can reach a conversation outside the current page.
        switch mark {
        case .person(let user): return user != surface.account.userId
        case .space: return false
        default: return true
        }
    }

    /// Each space's explorer, kept so a reopened explorer starts from the rows it last showed.
    package var spaceExplorers: [RoomId: SpaceExplorerModel] = [:]
    /// Whether the account may add conversations to each space, as last read, so an explorer's footer is whole at once.
    package var spaceAddRights: [RoomId: Bool] = [:]

    /// Whether the Home scope changed since the last call.
    package func takeScopeChange() -> Bool {
        defer { scopeChanged = false }
        return scopeChanged
    }

    private var rememberedHome: RailConversation? {
        guard restoresHomeRoom || shownRoom == nil, let homeVisit, shownRoom != homeVisit.room,
            list.displayed.contains(where: { $0.id == homeVisit.room }) else { return nil }
        return homeVisit
    }

    private var restoringHomeDraft: Bool {
        restoresHomeRoom && listView.tab == .home && homeVisit?.draftAfter != nil && homeVisit?.room != shownRoom
    }

    private func takeListInput() -> ReturningComposer? {
        guard let shell = services.pane.hostWindow as? ShellWindow,
              let input = shell.returningComposer, input.awaitingRailList else { return nil }
        shell.returningComposer = nil
        return input.hasInput ? input : nil
    }

    /// Keep the old list and its conversation together until Home can replace both.
    func returnHomeIfNeeded(in items: [RoomListItem]) -> Bool {
        if targetOpening?.revealsHome == true { return true }
        guard scopeChanged, restoresHomeRoom, listView.tab == .home, !showsPreview, !listView.showsUnreads,
              let homeVisit, homeVisit.room != shownRoom, items.contains(where: { $0.id == homeVisit.room }) else { return false }
        let room = homeVisit.room
        if list.scope == .directMessages {
            let key = TimelineKey(account: surface.key, room: room, thread: .main)
            guard items.contains(where: { $0.id == room && $0.standing == .member }),
                  !readyForJump(to: key, at: listAnchor(for: room)) else { return false }
        }
        scopeChanged = false
        restoresHomeRoom = false
        let input = takeListInput()
        let origin: OpenOrigin = list.scope == .directMessages ? reopenOrigin : .pointer
        finishChoosing(room, origin: input == nil ? origin : .keyboard, resuming: homeVisit.resumesDraft(in: items),
                          revealsHome: true, continuing: input)
        return targetOpening != nil || list.scope != .directMessages
    }

    /// Restores the conversation belonging to the rows that just reached the window.
    package func restoreRailConversation() {
        let input = takeListInput()
        guard !showsPreview, !listView.showsUnreads else { return }
        if listView.tab == .home, case .space(let space) = listModel.filter {
            if list.displayed.contains(where: { $0.id == shownRoom }) { return }
            // Slack opens a workspace on its last conversation, else its first, with focus in the composer.
            if let room = scopeRooms[listModel.filter], list.displayed.contains(where: { $0.id == room }) {
                finishChoosing(room, origin: .pointer, resuming: true)
            } else if let first = list.rows.lazy.compactMap({ row -> RoomId? in
                if case .room(let item, _) = row, item.section != .invites { item.id } else { nil }
            }).first {
                finishChoosing(first, origin: .pointer)
            } else if let explore = list.exploreUnjoined(space) {
                // A space with no conversation joined shows what it offers, never another space's conversation.
                explore()
            } else if shownRoom != nil {
                showNoRoom()
            }
        } else if listView.tab == .home {
            defer { restoresHomeRoom = false }
            if let visit = rememberedHome {
                finishChoosing(visit.room, origin: input == nil ? reopenOrigin : .keyboard,
                                  resuming: visit.resumesDraft(in: list.displayed), continuing: input)
            }
            if let room = acceptedActivityRoomToReveal, room == shownRoom {
                acceptedActivityRoomToReveal = nil
                list.revealJoinedRoom(room)
            }
        } else if listView.tab == .directMessages {
            let shell = services.pane.hostWindow as? ShellWindow
            if list.displayed.contains(where: { $0.id == shownRoom }) { return }
            if case .browsing(let cursor) = directVisit {
                browseDirectMessages(at: cursor)
                if let shell, shell.firstResponder === list.table {
                    input?.resumeDirectFind(in: shell, account: surface.key, field: list.findField)
                }
                return
            }
            let remembered = directConversation.flatMap { visit in
                list.displayed.contains(where: { $0.id == visit.room }) ? visit : nil
            }
            if let room = remembered?.room ?? list.displayed.first?.id {
                finishChoosing(room, origin: input == nil ? reopenOrigin : .keyboard,
                                  resuming: remembered?.resumesDraft(in: list.displayed) == true, continuing: input)
            } else if shownRoom != nil {
                showNoRoom()
            }
        }
    }

    func browseDirectMessages(at room: RoomId) {
        directVisit = .browsing(room)
        showNoRoom()
        list.select(nil)
        if !list.table.isHiddenOrHasHiddenAncestor, services.focus.focus(.roomList) == .focused {
            list.placeCursor(on: room)
        }
    }

    /// A reopened conversation keeps the keyboard in the list only when the list has it; else its composer takes it.
    private var reopenOrigin: OpenOrigin {
        list.table.hasKeyboardFocus ? .selection : .pointer
    }

    /// A result from outside the loaded page of DMs belongs in Home.
    /// Change the sidebar on opening the result, never while previewing it.
    func revealResultOutsideDMs(_ room: RoomId, keepingUnreads: Bool = false) {
        guard listView.tab == .directMessages,
            !listModel.content.items.contains(where: { $0.id == room && $0.directness == .direct }) else { return }
        chooseView(.home, restoringConversation: false, wholeAccount: true, showingUnreads: keepingUnreads && listView.showsUnreads)
    }

    /// A rail tab or its View menu item chose `tab`: the list shows the filter `SessionListView` gives for it.
    package func chooseView(_ tab: RailTab, restoringConversation: Bool = true, wholeAccount: Bool = false, showingUnreads: Bool = false) {
        let before = (filter: listModel.filter, tab: listView.tab)
        if wholeAccount, tab == .home, before.tab == .home {
            chooseScope(.all)
            return
        }
        restoresHomeRoom = restoringConversation && tab == .home && before.tab != .home
        if tab != before.tab, let room = roomToRestore {
            switch before.tab {
            case .home: homeVisit = leavingConversation(room)
            case .directMessages:
                // A search preview can already occupy the transcript. The selected
                // DM is still the conversation to return to when DMs reopens.
                directVisit = .reading(leavingConversation(targetOpening?.room ?? list.selectedRoom ?? room))
            case .mentions: break
            }
        }
        let filter: RoomListFilter
        if tab == .home, wholeAccount {
            // View > Home clears the filter, but follows the same return path as the Home tile.
            listView.scoped(.all)
            filter = .all
        } else {
            filter = listView.choose(tab, showing: listModel.filter)
        }
        // A message chosen in All unreads can leave DMs. Keep the same
        // groups and selection through the incoming list's first frame.
        if showingUnreads { listView.showsUnreads = true }
        // An explicit destination already owns this navigation. Restoring
        // another room when the list arrives would replace that choice.
        scopeChanged = restoringConversation && (scopeChanged || tab != before.tab || filter != before.filter)
        chooseFilter(filter, startsNavigation: restoringConversation)
        // The updated DM order or a paused Home draft may need a local read.
        // Hold early keys for the remembered recipient while that read finishes.
        let needsDM = tab == .directMessages && !showingDirectConversation
        if scopeChanged, needsDM || (restoringHomeDraft && filter == .all), !showsPreview,
           let shell = services.pane.hostWindow as? ShellWindow, let owner = shell.windowController as? MainWindowController,
           owner.session === self, !shell.isUnderSheet, !shell.isComposing, shell.returningComposer == nil {
            let destination = needsDM ? directConversation : homeVisit
            let key = destination.map { TimelineKey(account: surface.key, room: $0.room, thread: .main) }
            shell.returningComposer = ReturningComposer(
                navigation: owner.navigationTicket, draft: key, reply: services.pane.composer?.textView,
                intent: .railList(surface.key))
            // The same arrival can invalidate both the list and its transcript.
            // Fetch the remembered conversation alongside the new order.
            if let room = destination?.room {
                prepareConversations([room], after: .zero, at: listAnchor(for: room))
            }
        }
        announceView(after: before)
    }

    /// Announces the list's view or scope once it changed from `before` (DESIGN.md 3.5.10, 3.32.6): the chosen space's
    /// name in the Home view, "All conversations" when the Home view's scope went back to the whole account, else the
    /// view's ("Home", "DMs", "Mentions"); nothing when neither changed.
    private func announceView(after before: (filter: RoomListFilter, tab: RailTab)) {
        guard before.filter != listModel.filter || before.tab != listView.tab else {
            return
        }
        var words = listView.tab.label
        if listView.tab == .home, case .space(let space) = listModel.filter, let item = rail.displayed.first(where: { $0.id == space }) {
            words = RoomListText.title(item.title, locale: services.locale)
        } else if listView.tab == .home, before.tab == .home, case .space = before.filter {
            words = L10n.a11yAllConversations()
        }
        announce(words)
    }

    /// Speaks `words` once, at medium priority and only while VoiceOver runs (DESIGN.md 3.32.6): a view, scope or filter
    /// change.
    private func announce(_ words: String) {
        guard case .running = services.screenReader.state else {
            return
        }
        services.poster.announce(words, priority: .medium, from: rail.view)
    }

    /// The window updates both rail marks when it follows this filter.
    package func chooseFilter(_ filter: RoomListFilter, startsNavigation: Bool = true) {
        if filter != listModel.filter || scopeChanged { cancelOpening() }
        // A destination that chose the rail as part of its own navigation
        // already owns the pending editor and history ticket.
        if startsNavigation { personNavigated(nil) }
        applyFilter(filter)
    }

    /// During a rail transition the incoming list need not belong to the outgoing conversation.
    var readingSidebar: RoomListFilter? {
        guard let room = shownRoom, !scopeChanged, !showsPreview, !listView.showsUnreads else { return nil }
        switch listView.tab {
        case .directMessages: return list.displayed.contains { $0.id == room } ? .people : nil
        case .home:
            if case .space(let id, _, _) = list.scope, list.space.contains(room) { return .space(id) }
            return listModel.filter == .all ? .all : nil
        case .mentions: return nil
        }
    }

    /// A committed jump can leave the selected space. Show that destination in Home
    /// without starting a second navigation or opening the scope's default conversation.
    func revealVisit(_ room: RoomId, leaving previous: RoomId?, returningTo saved: RoomListFilter?) {
        guard listView.tab == .home, !listView.showsUnreads, !scopeChanged, !showsPreview, shownRoom == room else { return }
        let current = listModel.filter
        let target: RoomListFilter
        if case .space(let space) = saved, rail.displayed.contains(where: { $0.id == space }) {
            target = .space(space)
        } else if saved == .all || current == .all {
            target = .all
        } else if case .space = current, list.scope.matches(current) {
            target = list.space.contains(room) || list.displayed.contains(where: { $0.id == room }) ? current : .all
        } else { return }
        if target == current {
            // The switcher searches the whole account. A room can be in
            // this scope but beyond the page Home has drawn so far.
            if !list.displayed.contains(where: { $0.id == room }) {
                listModel.revealRoom(room)
                list.revealJoinedRoom(room)
            }
            return
        }
        if let previous { scopeRooms[current] = previous }
        listView.scoped(target)
        applyFilter(target)
        if !list.displayed.contains(where: { $0.id == room }) { listModel.revealRoom(room) }
        list.revealJoinedRoom(room, clearingSearchAndTag: true)
        announceView(after: (current, .home))
    }

    private func applyFilter(_ filter: RoomListFilter) {
        if case .space(let space) = filter { readSpaceAddRights(space) }
        if filter != listModel.filter, listModel.setFilter(filter, requiringCurrent: filter == .all && restoringHomeDraft),
           list.drawPreparedScope() {
            return
        }
        filterChanged()
    }

    /// Reads whether the account may add conversations to `space` while its rows are read; `then` hears the answer.
    package func readSpaceAddRights(_ space: RoomId, then: @escaping @MainActor (Bool) -> Void = { _ in }) {
        let forms = surface.forms
        ui.spawn { [weak self] _ in
            let may = await forms.mayAddRooms(to: space)
            self?.spaceAddRights[space] = may
            then(may)
        }
    }

    /// Home stays lit alongside the space it shows. Other tabs have no space selection.
    var railSelection: (tab: RailTab, space: RoomId?) {
        switch listView.tab {
        case .directMessages: (.directMessages, nil)
        case .mentions: (.mentions, nil)
        case .home:
            switch listModel.filter {
            case .space(let space): (.home, space)
            case .people: (.directMessages, nil)
            case .all, .unread, .section: (.home, nil)
            }
        }
    }

    /// Shared Conversations of `user` for the profile (ES 1.8.1): the surface's model under the account's current
    /// capabilities, so a guest sends nothing and the server is asked only from v1.19 (R045, R091).
    package func makeMutualRooms(with user: UserId) -> MutualRoomsModel {
        surface.makeMutualRooms(with: user, capabilities: capabilities.current)
    }

    /// Just the visible row IDs and offsets, never message content or a live model. Scoped to this account session.
    private var readingStops: [ReadingPlace] = []

    /// Remember the visible page in up to 32 main timelines. Following the bottom clears
    /// a stop. The same page can be reached by a link, keyboard, scrollbar or wheel.
    private func rememberReadingStop(_ place: ReadingPlace?) {
        guard let place, place.timeline.account == surface.key, place.timeline.thread == .main,
            place.timeline.room == shownRoom
        else { return }
        readingStops.removeAll { $0.timeline == place.timeline }
        guard !place.pinned, place.event != nil else { return }
        readingStops.append(place)
        if readingStops.count > 32 { readingStops.removeFirst() }
    }

    /// A detour through another room or rail tab preserves a deliberate scroll. A new unread, an
    /// explicit message link or Back's own saved viewport takes precedence over this convenience.
    private func readingStop(in room: RoomId) -> ReadingPlace? {
        guard !readingStops.isEmpty, case .none? = listModel.content.items.first(where: { $0.id == room })?.badge
        else { return nil }
        return readingStops.first { $0.timeline.room == room }
    }

    /// Opens around the saved event when there is no unread boundary to show first.
    private func listAnchor(for room: RoomId) -> TimelineAnchor {
        if let event = readingStop(in: room)?.event { return .around(event) }
        return openingAnchor(for: room)
    }

    /// Speculative neighbours should not evict the conversations someone is working in.
    static let preparedRoomLimit = 4
    private var preparedOpenings: [PreparedTimelineOpening] = []
    /// Prepared on this account only. The live watch takes over as soon as a room opens.
    private var preparedHeaders: [(facts: ShownConversationFacts, dirty: CommitLatch)] = []
    private var openingPreparation: (rooms: [RoomId], anchor: TimelineAnchor?, task: ModelTask)?
    private var targetOpening: (room: RoomId, task: ModelTask, revealsHome: Bool, answering: Bool, input: ReturningComposer?)?
    private var preparingRailRoom: RoomId?

    /// Prepares the alternate rail list as it is approached or after the first screen has drawn.
    func prepareRailList(_ tab: RailTab) {
        let filter: RoomListFilter
        switch tab {
        case .directMessages: filter = .people
        case .home:
            if case .space = listView.home {
                filter = .all
            } else {
                filter = listView.home
            }
        case .mentions: return
        }
        tasks.spawn { [weak self] in
            guard let self, self.drawsInWindow else { return }
            guard let page = await self.listModel.prepareFilter(filter),
                  self.drawsInWindow, self.listView.tab != tab else { return }
            // The two rail lists have different widths. Prepare the matching conversation too, so the outgoing
            // transcript doesn't rewrap at the destination's width for one frame. Only DMs defaults to its first row.
            if tab == .directMessages, case .browsing = self.directVisit { return }
            let remembered = tab == .directMessages ? self.directConversation?.room : self.homeVisit?.room
            let target = page.items.first { $0.id == remembered } ?? (tab == .directMessages ? page.items.first : nil)
            guard let target, target.standing == .member, target.id != self.shownRoom, self.preparingRailRoom == nil,
                  !self.preparedOpenings.contains(where: { $0.key.room == target.id && $0.isCurrent }) else { return }
            self.preparingRailRoom = target.id
            defer { self.preparingRailRoom = nil }
            let anchor: TimelineAnchor = if target.badge == .none,
                let event = self.readingStops.first(where: { $0.timeline.room == target.id })?.event {
                .around(event)
            } else { .readPosition }
            if let opening = await self.prepareOpening(of: target.id, at: anchor, speculative: true),
               self.drawsInWindow, self.listView.tab != tab, target.id != self.shownRoom, opening.isCurrent {
                self.preparedOpenings.remember(opening)
            }
        }
    }

    /// Prepares a bounded set of likely next rooms once the current screen is usable.
    package func prepareNearbyConversations() {
        guard openingPreparation == nil else { return }
        prepareRailList(listView.tab == .directMessages ? .home : .directMessages)
        if listView.tab == .mentions, let room = homeVisit?.room {
            prepareConversations([room], after: .zero)
            return
        }
        prepareConversations(list.nearbyConversations, after: .milliseconds(75))
    }

    /// The switcher goes to the live end, even if selecting the sidebar row would restore a reading position.
    /// Use the same cancellable local read as a hovered sidebar row without navigating or marking anything read.
    func prepareConversationJump(to room: RoomId) {
        prepareConversations([room], after: .milliseconds(50), at: .liveEnd)
    }

    func readyForJump(to key: TimelineKey, at anchor: TimelineAnchor = .liveEnd) -> Bool {
        let visibility = activityLines.visibility(of: key.room)
        return preparedOpenings.contains { $0.matches(key, at: anchor, visibility: visibility) }
            || hasWarmWindow(for: key, at: anchor)
    }

    private func prepareConversations(_ rooms: [RoomId], after delay: Duration, at target: TimelineAnchor? = nil) {
        guard drawsInWindow, !showsPreview else { return }
        preparedOpenings.removeAll { !$0.isCurrent }
        let candidates = rooms.filter { room in
            room != shownRoom && !preparedOpenings.contains { $0.key.room == room && (target == nil || $0.anchor == target) }
                && (target != nil || list.displayed.contains { $0.id == room && $0.standing == .member })
        }
        guard !candidates.isEmpty, openingPreparation?.rooms != candidates || openingPreparation?.anchor != target else { return }
        openingPreparation?.task.cancel()
        let clock = OpenedClock.continuous(of: surface.time)
        let task = tasks.spawnCancellable { [weak self] in
            guard (try? await clock.sleep(for: delay)) != nil, !Task.isCancelled, let self else { return }
            defer { if !Task.isCancelled { self.openingPreparation = nil } }
            for room in candidates {
                guard !Task.isCancelled, self.drawsInWindow, room != self.shownRoom else { break }
                // The switcher knows membership beyond the current space. Prepare both
                // sides of that jump while its result is selected, without changing either.
                if target != nil, self.listView.tab == .home, case .space = self.listModel.filter, !self.list.space.contains(room) {
                    self.prepareRailList(.home)
                }
                let anchor = target ?? self.listAnchor(for: room)
                guard let opening = await self.prepareOpening(of: room, at: anchor, speculative: true), !Task.isCancelled else { break }
                await self.services.timeline.prepareOpening(opening)
                guard !Task.isCancelled, opening.isCurrent else { break }
                self.preparedOpenings.remember(opening)
            }
        }
        openingPreparation = (candidates, target, task)
    }

    /// Reads the local opening before the caller replaces a pane with this conversation.
    func prepareOpening(
        of room: RoomId, at anchor: TimelineAnchor, thread: ThreadSelection = .main, speculative: Bool = false, showsHeader: Bool = false
    ) async -> PreparedTimelineOpening? {
        let key = TimelineKey(account: surface.key, room: room, thread: thread)
        let context = services.context(for: surface, capabilities: capabilities, forwarding: nil)
        async let opening = TimelineModel.prepareOpening(
            context: context, key: key, at: anchor, visibility: activityLines.visibility(of: room),
            speculative: speculative, includingPending: hasPendingSends(in: room))
        // A search reply can occupy the whole conversation pane, including its header.
        if thread == .main || showsHeader { _ = await readHeader(for: room) }
        return await opening
    }

    /// The live header and the next visit use the same snapshot. Install the
    /// change watch before reading so a commit during the read invalidates it.
    func readHeader(for room: RoomId) async -> ShownConversationFacts {
        if let prepared = preparedHeader(for: room) { return prepared }
        let dirty = ConversationWatch.changes(to: room, on: surface.feed)
        let facts = await ConversationWatch.read(room, of: surface.account.userId, readers: surface.readers)
        // Restricted rooms also depend on other rooms' names. Only the live
        // subscription follows those extra dependencies.
        if !Task.isCancelled, !dirty.isSet, facts.header?.access.allowedRooms.isEmpty == true {
            preparedHeaders.removeAll { $0.dirty.isSet || $0.facts.room == room }
            preparedHeaders.append((facts, dirty))
            if preparedHeaders.count > WarmTimelines.rooms + Self.preparedRoomLimit { preparedHeaders.removeFirst() }
        }
        return facts
    }

    /// Never reuse a header after a change to the room, its permissions, or account-wide settings.
    func preparedHeader(for room: RoomId) -> ShownConversationFacts? {
        guard let index = preparedHeaders.firstIndex(where: { $0.facts.room == room && !$0.dirty.isSet }) else { return nil }
        let header = preparedHeaders[index]
        if room == shownRoom, index != preparedHeaders.count - 1 {
            preparedHeaders.remove(at: index)
            preparedHeaders.append(header)
        }
        return header.facts
    }

    /// The click counts even when the next navigation supersedes the transcript opening. Preserve the first unread
    /// anchor by taking the opening snapshot before submitting its read command.
    package func openFromConversationList(_ room: RoomId, origin: OpenOrigin, fromPeek: Bool = false) {
        guard drawsInWindow else { return }
        // Choosing Home's own row leaves its sidebar in place.
        if services.pane.tabContent is UnreadsListViewController { listView.showsUnreads = false }
        let model = fromPeek ? peekModel ?? listModel : listModel
        let afterReading: (() -> Void)?
        if capabilities.current.availability(of: .markRead) == .offered, let commit = model.startOpeningRead(room) {
            afterReading = { [weak self] in
                guard let self else { return }
                let clock = surface.time.continuous
                let actions = actions
                tasks.spawn {
                    defer { model.finishOpeningRead(room, through: commit) }
                    do {
                        try await actions.markOpenedRead(room, through: commit)
                        try await clock.sleep(for: .seconds(5))
                    } catch {
                        // A rejected submission leaves the store's badge visible.
                    }
                }
            }
        } else {
            afterReading = nil
        }
        // Return in Find and a pointer click both commit to a destination.
        // Keep the old transcript until the local page can replace it.
        if origin != .selection || afterReading != nil || readingStop(in: room) != nil {
            openWithLocalPage(room, origin: origin, afterReading: afterReading)
        } else {
            open(room, origin: origin, choosing: true)
        }
    }

    /// History and sidebar returns can both show a previously read window immediately.
    /// For a cold return do the local read before replacing the current conversation.
    func prepareHistoryReturn(to room: RoomId, at anchor: TimelineAnchor) async -> PreparedTimelineOpening? {
        let key = TimelineKey(account: surface.key, room: room, thread: .main)
        guard !hasWarmWindow(for: key, at: anchor) else { return nil }
        let revision = surface.feed.latestPublished
        let opening = await prepareOpening(of: room, at: anchor, speculative: true)
        if let opening { await services.timeline.prepareOpening(opening) }
        // A write can retire the local page before the handoff. Refresh it once
        // while the old conversation is still intact. Never wait for a busy
        // room to go quiet, and never present a snapshot that lost its validity.
        guard opening?.isCurrent != true, revision != surface.feed.latestPublished, !Task.isCancelled, drawsInWindow else { return opening }
        return await prepareOpening(of: room, at: anchor, speculative: true)
    }

    private func hasPendingSends(in room: RoomId) -> Bool {
        list.displayed.first { $0.id == room }?.sendQueue == .pending
    }

    private func hasWarmWindow(for key: TimelineKey, at anchor: TimelineAnchor) -> Bool {
        guard listModel.hasCurrentPage, !hasPendingSends(in: key.room),
              let window = services.warm.window(for: key, visibility: activityLines.visibility(of: key.room)) else { return false }
        switch anchor {
        case .liveEnd: return true
        case .around(let event): return window.value.items.contains { $0.shownEvent == event }
        default: return false
        }
    }

    /// A row press starts a navigation. A rail choice already started one
    /// before asking for its rows, so it goes straight to finishChoosing.
    func openWithLocalPage(
        _ room: RoomId, origin: OpenOrigin, afterReading: (() -> Void)? = nil, continuing input: ReturningComposer? = nil
    ) {
        guard drawsInWindow else { return }
        personNavigated(room)
        finishChoosing(room, origin: origin, afterReading: afterReading, continuing: input)
    }

    /// Keep the current transcript readable until the destination's local page can take its place.
    private func finishChoosing(
        _ room: RoomId, origin: OpenOrigin, afterReading: (() -> Void)? = nil,
        resuming: Bool = false, revealsHome: Bool = false, continuing pending: ReturningComposer? = nil
    ) {
        guard drawsInWindow else { return }
        cancelOpening()
        // The switcher may have opened while the sidebar was being read.
        let focus = !services.focus.hasKeyboard(.searchField)
        let answering = !resuming && startsMessage(in: room, from: shownRoom)
        let anchor = listAnchor(for: room)
        let key = TimelineKey(account: surface.key, room: room, thread: .main)
        let continuing = pending.flatMap {
            $0.addressMessage(key, edit: services.timeline.returningEdit(for: key), answering: answering) ? $0 : nil
        }
        let visibility = activityLines.visibility(of: room)
        let prepared = preparedOpenings.first { opening in
            (opening.anchor == anchor || (anchor == .liveEnd && opening.anchor == .readPosition))
                && opening.matches(key, at: opening.anchor, visibility: visibility)
        }
        // A rail tab can show a cached sidebar while it refreshes. In that case only a checked
        // local opening can establish that the room still has nothing unread.
        guard prepared == nil, !hasWarmWindow(for: key, at: anchor), shownRoom != room,
            (revealsHome ? listModel.content.items : list.displayed).first(where: { $0.id == room }).map({ $0.standing == .member }) ?? (origin == .keyboard)
        else {
            if afterReading != nil { prepared?.keepUnreadBoundaryForSelection() }
            if revealsHome { filterChanged() }
            let shell = services.pane.hostWindow as? ShellWindow
            if let continuing { shell?.returningComposer = continuing }
            present(room, origin: origin, prepared: prepared, focus: focus, answering: answering)
            if let shell { continuing?.resume(in: shell, composer: services.pane.composer) }
            afterReading?()
            return
        }
        openingPreparation?.task.cancel()
        openingPreparation = nil
        let shell = services.pane.hostWindow as? ShellWindow
        if focus { shell?.makeFirstResponder(revealsHome ? nil : list.table) }
        // A click can precede the first local page by a word or a shortcut.
        // The old text view supplies the window's bindings, never its text.
        let input: ReturningComposer?
        if focus, origin != .selection, let shell, let owner = shell.windowController as? MainWindowController {
            input = continuing ?? ReturningComposer(
                navigation: owner.navigationTicket, draft: key, reply: services.pane.composer?.textView,
                edit: services.timeline.returningEdit(for: key), intent: answering ? .answer : .resume)
            input?.openEditor = { [weak self] in self?.finishOpeningForTyping() }
            shell.returningComposer = input
        } else {
            input = nil
        }
        let task = tasks.spawnCancellable { [weak self] in
            let opening = await self?.prepareOpening(of: room, at: anchor)
            if afterReading != nil { opening?.keepUnreadBoundaryForSelection() }
            afterReading?()
            if let opening, !Task.isCancelled {
                await self?.services.timeline.prepareOpening(opening)
            }
            guard !Task.isCancelled, let self, self.drawsInWindow else { return }
            self.finishOpening(origin, prepared: opening)
        }
        targetOpening = (room, task, revealsHome, answering, input)
    }

    func cancelOpening() {
        guard let targetOpening else { return }
        self.targetOpening = nil
        targetOpening.task.cancel()
        if let shell = services.pane.hostWindow as? ShellWindow, shell.returningComposer === targetOpening.input {
            shell.returningComposer = nil
        }
        if targetOpening.revealsHome, list.scope == .directMessages {
            tasks.onNextTurn { [weak self] in _ = self?.list.drawPreparedScope() }
        }
    }

    /// Finish the editor handoff before a second navigation can take it away.
    /// Otherwise the transcript, editor and sidebars appear together.
    func finishOpeningForTyping() {
        targetOpening?.task.cancel()
        finishOpening(.keyboard, prepared: nil)
    }

    private func finishOpening(_ origin: OpenOrigin, prepared: PreparedTimelineOpening?) {
        guard let targetOpening, drawsInWindow else { return }
        self.targetOpening = nil
        targetOpening.input?.openEditor = nil
        let focus = !services.focus.hasKeyboard(.searchField)
        if targetOpening.revealsHome, !list.drawPreparedScope() { filterChanged() }
        present(targetOpening.room, origin: origin, prepared: prepared, focus: focus, answering: targetOpening.answering)
        if let shell = services.pane.hostWindow as? ShellWindow { targetOpening.input?.resume(in: shell, composer: services.pane.composer) }
    }

    /// A cold room lands from its first timeline snapshot. A recent live-end window can reopen immediately when the
    /// sidebar reports no unread messages. The opening itself marks nothing read.
    package func openingAnchor(for room: RoomId) -> TimelineAnchor {
        guard listModel.hasCurrentPage, let badge = listModel.content.items.first(where: { $0.id == room })?.badge else {
            return .readPosition
        }
        switch badge {
        case .highlight, .notify, .quiet:
            return .readPosition
        case .none, .markedUnread, .notCounted:
            let key = TimelineKey(account: surface.key, room: room, thread: .main)
            return services.warm.window(for: key, visibility: activityLines.visibility(of: room)) == nil ? .readPosition : .liveEnd
        }
    }

    /// A synchronous opening. Choosing a destination in the list or menu
    /// leaves a saved note available, just as choosing it in the switcher does.
    package func open(_ room: RoomId, origin: OpenOrigin, prepared: PreparedTimelineOpening? = nil, choosing: Bool = false) {
        guard drawsInWindow else {
            return
        }
        cancelOpening()
        personNavigated(room)
        present(room, origin: origin, prepared: prepared, focus: true, answering: choosing && startsMessage(in: room, from: shownRoom))
    }

    private func present(_ room: RoomId, origin: OpenOrigin, prepared: PreparedTimelineOpening?, focus: Bool, answering: Bool) {
        if case .room(let current, _, _) = shown, current == room, services.pane.composer != nil {
            if origin == .keyboard && focus {
                services.focus.roomOpened(room)
            }
            return
        }
        // An invitation shows its bar in the composer's place, so nothing there takes the keyboard (A74).
        let invitation = if case .invitation? = list.displayed.first(where: { $0.id == room })?.preview { true } else { false }
        let stop = readingStop(in: room)
        readingStops.removeAll { $0.timeline.room == room }
        let warm = listModel.hasCurrentPage ? stop.flatMap {
            services.warm.window(for: $0.timeline, visibility: activityLines.visibility(of: room))
        } : nil
        let window = prepared?.window ?? warm
        // Only resume a row actually present locally. A missing row must never start a remote jump
        // or show a "message unavailable" notice for an ordinary room selection.
        if let stop, let event = stop.event, let window,
            window.value.items.contains(where: { $0.shownEvent == event }),
            prepared == nil || window.value.unreadStart == .nothingUnread {
            show(room, anchor: prepared?.anchor ?? .liveEnd, thread: .main, interactive: true, prepared: prepared, resuming: stop)
        } else if case .around? = prepared?.anchor {
            show(room, anchor: .readPosition, thread: .main, interactive: true)
        } else {
            show(room, anchor: prepared?.anchor ?? openingAnchor(for: room), thread: .main, interactive: true, prepared: prepared)
        }
        // A list selection can leave the keyboard in the sidebar. A later
        // keystroke or click should find the same blank reply in either case.
        if answering, !focus || origin == .selection { services.pane.composer?.prepareForReply() }
        if focus {
            services.focus.roomOpened(room, keepingListFocus: origin == .selection || invitation)
            services.timeline.resumeInlineEdit()
            ReturningComposer.waitForDraft(in: services.pane.composer, answering: answering)
        }
        services.recording.record(.navigated(.room(surface.key, room)))
    }

    /// Whether `show` shows a search result beside the results (3.6.5): the list pane's selected row and the selection
    /// kept for the next launch stay as they were, since only Return makes the result the window's conversation.
    package var showsPreview = false

    /// Shows `room` at `anchor` in the timeline with its composer, selects its row and keeps it as the selection (unless
    /// it `showsPreview`).
    ///
    /// The composer belongs to `thread`: in a thread's view (View › Threads, a thread notification) everything typed goes
    /// into that thread (R077). It writes as the account's user, whom its `m.mentions` never name (R009), and a thread
    /// message's fallback names the thread's latest message (R086). The composer of the room shown before lets go of its
    /// room, so a typing notification it announced stops at once (ES 1.8.6 rule 11).
    ///
    /// Only a session that `drawsInWindow` shows anything: a navigation that ends after the account left, or after the
    /// window moved on to another account, leaves the window as it is.
    package func show(
        _ room: RoomId, anchor: TimelineAnchor, thread: ThreadSelection, focusConversation: Bool = false, interactive: Bool = false,
        prepared: PreparedTimelineOpening? = nil, resuming place: ReadingPlace? = nil, recordingVisit: Bool = true, revealingIn scope: RoomListFilter? = nil
    ) {
        guard drawsInWindow else {
            Log.ui.notice("a conversation of an account the window no longer shows was not drawn")
            return
        }
        if focusAfterAcceptance != room {
            focusAfterAcceptance = nil
        }
        FirstConversationCard.dismiss(in: services.pane)
        activityLines.changed = { [weak self] in self?.activityLinesChanged() }
        activityLines.follow()
        // Where the person reads the window now, before anything of the next conversation replaces it: Back returns there.
        let leaving = services.readingPlaces()
        rememberReadingStop(leaving.main)
        // Capture the old sidebar and reading position before switching out of DMs.
        // The incoming selection owns this jump, so do not restore Home's last room.
        if scope == .all, listView.tab == .directMessages {
            chooseView(.home, restoringConversation: false, wholeAccount: true)
        }
        let firstRoom = shownRoom == nil
        cancelOpening()
        openingPreparation?.task.cancel()
        openingPreparation = nil
        let key = TimelineKey(account: surface.key, room: room, thread: thread)
        let cached = preparedOpenings.takeOpening(for: key)
        let opening = prepared ?? cached
        let model = TimelineModel(
            context: services.context(for: surface, capabilities: capabilities, forwarding: forwardReach()), room: room, thread: thread, anchor: anchor,
            visibility: activityLines.visibility(of: room), startImmediately: true, compactOpening: interactive && !firstRoom, prepared: opening,
            justCreated: creation?.room == room)
        if listModel.isOpeningRead(room) { model.openingList = listModel }
        else if let other = peekModel, other.isOpeningRead(room) { model.openingList = other }
        let previewEditor = showsPreview ? services.pane.replyCard?.editorForPreview(of: model) : nil
        let composer = previewEditor ?? makeComposer(for: model)
        if case .room(let previous, _, let leaving) = shown {
            // The text typed in the last 2 s is held and saved now, not after a wait the composer would take with it.
            leaving.keepDraftNow()
            composing.release(previous)
            services.focus.unregister(.mainComposer(previous))
            services.focus.unregister(.timeline(previous))
        }
        shownTyping?.end()
        // Setting the shown room retires the previous tab. Keep the reader
        // and its selection to move beside the conversation in this turn.
        let groups = services.pane.tabContent as? UnreadsListViewController
        shown = .room(room, model, composer)
        if let groups, listView.showsUnreads {
            services.pane.showTabContent(nil, returnsFocusToComposer: false)
            sidebar.showReplacement(groups)
            if let window = services.pane.hostWindow { services.focus.register(groups.keyboardTarget, as: .roomList, in: window) }
        }
        if let place { services.timeline.expectReadingPlace(place) }
        services.timeline.show(model, history: surface.pagination, showsOpeningIndicator: firstRoom && !interactive)
        let pane = services.pane
        if !showsPreview, previewEditor == nil { composer.restorePreparedDraft() }
        retainListFocusBeforeHiding(pane.composerSurface)
        retainListFocusBeforeHiding(pane.standingBar)
        pane.showRoom(composer: composer) { [weak self] in
            guard let self else { return nil }
            let bar = self.standingBar(for: room)
            if self.acceptsRunning.contains(room) {
                bar.showAccepting()
            }
            return bar
        }
        shownTyping = ShownTyping(room: room, surface: surface, strip: pane.composerSurface, announcer: services.typing) { [weak self, weak pane, weak composer] in
            guard let self, let pane, let composer else {
                return false
            }
            return self.drawsInWindow && pane.composer === composer
        }
        watchStanding(of: room)
        if let window = services.pane.hostWindow {
            services.focus.register(composer.textView, as: .mainComposer(room), in: window)
            services.focus.register(services.timeline.table, as: .timeline(room), in: window)
        }
        if !showsPreview { chooseConversation(room, composer: composer, focus: focusConversation) }
        // Restoring a viewport is still a visit to the conversation, not a jump to a specific message.
        let destination: TimelineAnchor = place == nil ? anchor : .liveEnd
        watchForEvent(of: destination, in: room)
        undeliveredWatch = nil
        let target: HistoryTarget =
            switch destination {
            case .around(let event): .message(event)
            case .liveEnd, .readPosition, .before, .after, .threadBefore, .threadAfter: .conversation
            }
        if recordingVisit {
            var entry = HistoryEntry(account: surface.key, room: room, target: target)
            entry.sidebar = scope
            services.visited(entry, leaving)
        }
        if interactive, case .loaded = model.content, !services.timeline.view.isHiddenOrHasHiddenAncestor {
            if opening != nil { services.pane.view.layoutSubtreeIfNeeded() }
            services.timeline.drawNow(restoring: place)
        }
        keepSelection(showsPreview || !recordingVisit ? nil : room, restoring: composer)
    }

    /// New Message already has a live conversation and editor. Only the send or
    /// an explicit room choice commits it to history and the next launch.
    func acceptRecipient(_ room: RoomId, fromRoomPicker: Bool = false) {
        guard drawsInWindow, shownRoom == room else { return }
        if fromRoomPicker, listView.tab != .home || listView.showsUnreads {
            // The chosen room already owns the editor. Do not open Home's previous selection over it.
            chooseScope(.all, restoringConversation: false)
        }
        services.visited(HistoryEntry(account: surface.key, room: room), LeftPlaces(main: nil))
        if fromRoomPicker {
            if !list.displayed.contains(where: { $0.id == room }) { listModel.revealRoom(room) }
            list.revealJoinedRoom(room, clearingSearchAndTag: true)
        }
        keepSelection(room, restoring: nil)
    }

    /// Activity and sidebar pages can cover the very conversation Back returns to.
    /// Keep its live transcript, text selection and typing history together.
    func resumeCoveredConversation(_ place: ReadingPlace) -> Bool {
        guard drawsInWindow, case .room(let room, let model, let composer) = shown, model.thread == .main,
              services.timeline.model === model, services.pane.composer === composer, !services.pane.showsTabContent,
              services.timeline.restoreAfterPreview(place) else { return false }
        chooseConversation(room, composer: composer, focus: true)
        watchForEvent(of: .liveEnd, in: room)
        services.visited(HistoryEntry(account: surface.key, room: room), LeftPlaces(main: nil))
        keepSelection(room, restoring: nil)
        return true
    }

    /// A preview is already a live message list. Accepting it only needs to make
    /// this a real visit and focus the existing editor, preserving its draft.
    func acceptPreview(_ event: EventId, in room: RoomId) -> Bool {
        guard drawsInWindow, case .room(let shownRoom, let model, let composer) = shown, room == shownRoom, model.thread == .main,
              services.timeline.model === model, services.pane.composer === composer, !services.pane.showsTabContent,
              services.timeline.jumpRow(of: event) != nil else { return false }
        let leaving = services.readingPlaces()
        composer.endPreview()
        chooseConversation(room, composer: composer, focus: true)
        watchForEvent(of: .around(event), in: room)
        services.visited(HistoryEntry(account: surface.key, room: room, target: .message(event)), leaving)
        keepSelection(room, restoring: nil)
        return true
    }

    private func chooseConversation(_ room: RoomId, composer: ComposerController, focus: Bool) {
        selectRow(of: room)
        services.focus.roomOpened(room, activeTab: services.pane.tabContent?.view, moveFocus: focus)
        if focus, !services.pane.showsTabContent {
            services.timeline.resumeInlineEdit()
            ReturningComposer.waitForDraft(in: composer)
        }
    }

    /// Only a committed choice changes the conversation kept for next launch.
    private func keepSelection(_ kept: RoomId?, restoring composer: ComposerController?) {
        let selection = services.selection
        let account = surface.key
        if let kept {
            keptSelection = kept
            keptSelectionWriting += 1
        }
        let writing = keptSelectionWriting
        let keeping = selectionKeeping
        tasks.spawn { [weak self] in
            if let composer, !composer.draftRestored { await composer.restoreDraft() }
            guard let kept else {
                return
            }
            await keeping(kept)
            if let self, self.keptSelectionWriting != writing {
                return
            }
            do {
                try await selection.select(kept, of: account)
            } catch {
                Log.ui.error("the selection could not be kept: \(cases: error)")
            }
        }
    }

    func composerTypography(pointSize: Double) -> ComposerTypography {
        ComposerTypography(pointSize: pointSize) { [weak self] id in
            // The source room may be outside the destination's list (for instance, in DMs).
            guard let self else { return nil }
            let title = preparedHeader(for: id)?.name.map { RoomTitle($0, locale: services.locale) }
                ?? listModel.content.items.first(where: { $0.id == id })?.title
            guard case .plain(let name) = title else { return nil }
            return name
        }
    }

    /// Bind the editor to the timeline that will display its sends. Each host restores its draft when ready.
    private func makeComposer(for model: TimelineModel) -> ComposerController {
        let room = model.room
        let composerModel = ComposerModel(
            room: room, own: surface.account.userId, timeline: model.thread, sender: surface.sends, fallback: StoredThreadFallback(readers: surface.readers),
            capabilities: capabilities, rules: .live(model.roomCapabilities))
        let candidates = MentionCandidates(readers: surface.readers, own: surface.account.userId)
        let composer = ComposerController(
            configuration: ComposerConfiguration(
                model: composerModel, draftKey: model.key, drafts: services.drafts,
                suggestions: ComposerSuggestions(
                    room: room, loading: surface.memberLoading, candidates: candidates,
                    people: surface.admin.people(for: capabilities.current), packs: surface.imagePacks, locale: services.locale,
                    presence: { [weak self] users in self?.suggestionPresence(of: users) ?? [:] },
                    recent: { [weak reactions = services.timeline.environment.reactions] in await MainActor.run { reactions?.recent ?? [] } }),
                typography: composerTypography(pointSize: services.timeline.environment.textLayout.style.textSize.points),
                time: surface.time, presentation: services.presentation, attention: services.attention,
                sent: RecordedFileSend(echoes: surface.echoes, readers: surface.readers)))
        composer.showSends(in: model)
        composer.previousWriter = composers.allObjects.first { $0.handingOffSend && $0.draftKey == model.key }
        composer.distinguishMentions = { users in await candidates.distinguishing(users, in: room) }
        composer.signalSink = composing
        composer.activityOccurrences = { [weak composer, activityOccurrences = services.activityOccurrences] mode in
            composer.map { activityOccurrences($0, mode) } ?? []
        }
        composer.textView.emoteImages = inlineImages
        composer.configureAvatars(avatars)
        composers.add(composer)
        return composer
    }

    /// Resolve ambiguous names while the reply rows are being prepared, so the
    /// first frame of a returning editor includes the right handles.
    func replyMentionHandles(for key: TimelineKey) async -> [UserId: Bool] {
        guard let document = replyDrafts[key]?.document else { return [:] }
        let users = MentionExtractor.mentions(in: document).users
        guard !users.isEmpty else { return [:] }
        let candidates = MentionCandidates(readers: surface.readers, own: surface.account.userId)
        let handles = await candidates.distinguishing(users, in: key.room)
        return Dictionary(uniqueKeysWithValues: Set(users).map { ($0, handles.contains($0)) })
    }

    /// The thread of `root` in `room` for the thread card (DESIGN.md C54): its timeline model at `anchor` and a
    /// composer that belongs to the thread (`ComposerModel(timeline: .thread(root:))`), whose draft is the thread's own.
    package func makeThread(
        root: EventId, in room: RoomId, anchor: TimelineAnchor = .liveEnd, compactOpening: Bool = false, prepared: PreparedTimelineOpening? = nil,
        mentionHandles: [UserId: Bool] = [:]
    ) -> (
        model: TimelineModel, composer: ComposerController
    ) {
        let thread = ThreadSelection.thread(root: root)
        let model = TimelineModel(
            context: services.context(for: surface, capabilities: capabilities, forwarding: forwardReach()), room: room, thread: thread, anchor: anchor,
            visibility: activityLines.visibility(of: room), startImmediately: true, compactOpening: compactOpening, prepared: prepared)
        threadActivityModel = model
        let composer = makeComposer(for: model)
        if !composer.restorePreparedDraft(mentionHandles: mentionHandles) {
            tasks.spawn {
                await composer.restoreDraft()
            }
        }
        return (model, composer)
    }

    /// The standing bar of `room`: Accept and Decline through the account's commands. An accept is followed to its end
    /// (`JoinWatch`), the bar saying "Joining…" meanwhile; a join the server refused shows its reason in the bar (the
    /// standing's `acceptRefused`), and a join that could not be recorded is said, as Decline's is. A decline is followed
    /// to the server's answer; one the server refused (the server notices room, `server_notices.md`) leaves the invite as
    /// it was and a sheet says why. Ask Again opens the request popover ([C66]) under its button, and Send Request knocks
    /// through the refuser's server with the typed message.
    private func standingBar(for room: RoomId) -> RoomStandingBar {
        let actions = actions
        let tasks = standingTasks
        let ui = ui
        let pane = services.pane
        let inform: @MainActor (String) -> Void = { [weak ui, weak pane] message in ui?.inform(message, on: pane?.hostWindow) }
        let watch = JoinWatch(readers: surface.readers, feed: surface.feed, own: surface.account.userId, access: capabilities.current.tokenAccess)
        let bar = RoomStandingBar(
            actions: RoomStandingActions(
                accept: { [weak self] ended in
                    guard let self else {
                        ended()
                        return
                    }
                    guard self.invitationBlocks.value[room] == nil, self.bulkDeclines.value[room] != .pending else {
                        ended()
                        return
                    }
                    guard self.acceptsRunning.insert(room).inserted else {
                        return
                    }
                    let finish: @MainActor () -> Void = { [weak self] in
                        self?.acceptsRunning.remove(room)
                        ended()
                        if self?.shownRoom == room {
                            self?.services.pane.standingBar?.endAccepting()
                        }
                    }
                    // A known space opens its list. Only conversations take focus in the composer.
                    let invitedSpace = self.list.displayed.contains { $0.id == room && $0.kind == .space }
                    self.focusAfterAcceptance = invitedSpace ? nil : room
                    tasks.spawn { [weak self] in
                        let outcome = await InviteAcceptance.run(
                            submit: { () throws(CommandSubmitFailure) in try await actions.accept(room) },
                            follow: { intent in await watch.end(of: intent, in: room, known: .otherOrUnknown) }, inform: inform, ended: finish)
                        guard let self else { return }
                        // A space can be accepted from Activity without a corresponding sidebar row.
                        // Read the joined state, then recheck that the user hasn't navigated away.
                        let isSpace: Bool
                        if invitedSpace || self.rail.displayed.contains(where: { $0.id == room }) {
                            isSpace = true
                        } else {
                            isSpace = outcome == .joined ? await self.surface.admin.isSpace(room) : false
                        }
                        guard outcome == .joined, self.drawsInWindow, self.shownRoom == room else {
                            if self.focusAfterAcceptance == room { self.focusAfterAcceptance = nil }
                            return
                        }
                        if isSpace {
                            self.focusAfterAcceptance = nil
                            // Closing the space browser must not expose a composer for the space itself.
                            self.showNoRoom()
                            self.chooseScope(.space(room))
                        } else {
                            self.revealInvitation(room)
                            self.focusAcceptedComposerIfVisible(room)
                        }
                    }
                },
                decline: { [weak self] in
                    self?.declineInvite(room, inform: inform)
                },
                block: { [weak self] in
                    self?.blockInviter(of: room)
                },
                retryBlock: { [weak self] in
                    self?.retryInvitationBlock(in: room)
                },
                declineWithoutBlocking: { [weak self] in
                    self?.declineWithoutBlocking(in: room)
                },
                retryDecline: { [weak self] in
                    self?.retryInvitationDecline(in: room)
                },
                askAgain: { [weak self] anchor in
                    guard let self, case .requestRefused(let request) = self.standing?.standing, self.standing?.room == room else {
                        return
                    }
                    self.showRequest(of: room, via: [request.refuser.server], from: anchor, inform: inform)
                },
                goToNewRoom: { [weak self] in
                    self?.goToSuccessor(of: room, mayJoin: false, inform: inform)
                },
                joinNewRoom: { [weak self] in
                    self?.goToSuccessor(of: room, mayJoin: true, inform: inform)
                },
                cancelRequest: { [weak self] in
                    guard let self, self.drawsInWindow, self.shownRoom == room, self.showsPendingRequest(in: room),
                          self.capabilities.current.availability(of: .leave) == .offered else {
                        return
                    }
                    self.services.withdrawRoomRequest(room, self)
                },
                rejoin: { [weak self] in
                    guard let self, self.drawsInWindow, self.shownRoom == room,
                          Self.offersJoin(self.standing?.standing), self.capabilities.current.availability(of: .joinRoom) == .offered else {
                        return
                    }
                    self.services.rejoinHeldRoom(room, self)
                },
                askToJoin: { [weak self] anchor in
                    guard let self, self.drawsInWindow, self.shownRoom == room,
                          case .left(_, .askToJoin) = self.standing?.standing, self.capabilities.current.availability(of: .knock) == .offered else {
                        return
                    }
                    self.showRequest(of: room, via: [], from: anchor, inform: inform)
                },
                heldListAction: { [weak self] action in
                    guard let self, self.drawsInWindow, self.shownRoom == room, let standing = self.standing?.standing else {
                        return
                    }
                    let button: StandingBarButton = action == .forget ? .forget : .removeFromList
                    guard case .bar(let content) = Self.standingContent(standing, capabilities: self.capabilities.current), content.buttons.contains(button) else {
                        return
                    }
                    self.services.heldRoomListAction(action, room, self)
                },
                retryEncryption: {
                    tasks.spawn {
                        do {
                            try await actions.retryEncryptionChange(in: room)
                        } catch {
                            Log.ui.error("a retried encryption change could not be recorded: \(cases: error)")
                            inform(RoomAdminCopy.failure(.storage))
                        }
                    }
                },
                keepUnencrypted: {
                    tasks.spawn {
                        do {
                            try await actions.keepUnencrypted(in: room)
                        } catch {
                            Log.ui.error("keeping a conversation unencrypted could not be recorded: \(cases: error)")
                            inform(RoomAdminCopy.failure(.storage))
                        }
                    }
                }))
        bar.beforeAccept = { [weak self, weak bar] in
            self?.retainListFocusBeforeHiding(bar)
        }
        return bar
    }

    /// Opens the request popover for a held conversation or a request the server previously refused.
    private func showRequest(of room: RoomId, via: [ServerName], from anchor: NSView, inform: @escaping @MainActor (String) -> Void) {
        let actions = actions
        let tasks = standingTasks
        let popover = AskToJoinPopoverController { message in
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            tasks.spawn {
                do {
                    try await actions.knock(room, via: via, reason: text.isEmpty ? .none : .stated(text))
                } catch {
                    Log.ui.error("a request to join could not be recorded: \(cases: error)")
                    inform(RoomAdminCopy.failure(.storage))
                }
            }
        }
        askAgainShown = popover
        showAsk(popover, anchor)
    }

    /// Whether `standing` offers a join from the bar: a held room with Rejoin, or a public room read without joining.
    private static func offersJoin(_ standing: RoomStanding?) -> Bool {
        switch standing {
        case .left(_, .rejoin)?, .notJoined?: true
        default: false
        }
    }

    /// The live account gates apply to the current facts as well as to each activation.
    private static func standingContent(_ standing: RoomStanding, capabilities: AccountCapabilities) -> PaneStanding {
        let canForget = capabilities.availability(of: .forget) == .offered && !capabilities.policy.forgetsOnLeave
        let content = RoomStandingBar.content(of: standing, canForget: canForget, canCancelRequest: capabilities.availability(of: .leave) == .offered)
        guard case .bar(var bar) = gated(content, capabilities: capabilities) else {
            return content
        }
        if capabilities.availability(of: .joinRoom) != .offered {
            bar = bar.without(.rejoin).without(.join)
        }
        if capabilities.availability(of: .knock) != .offered {
            bar = bar.without(.askToJoin)
        }
        return .bar(bar)
    }

    /// Declines the invite to `room`, followed to the server's answer: one that could not be recorded, or that the server
    /// refused (the server notices room, `server_notices.md`, which keeps the invite), is said through `inform`.
    package func declineInvite(_ room: RoomId, inform: @escaping @MainActor (String) -> Void) {
        guard !acceptsRunning.contains(room), canDeclineInvitation(in: room) else {
            return
        }
        if let decision = invitationBlocks.value[room] {
            switch decision {
            case .blockRefused, .blockingSlowly: declineWithoutBlocking(in: room)
            case .declineRefused: retryInvitationDecline(in: room)
            case .blocking, .declining: break
            }
            return
        }
        let actions = actions
        let declined = services.followDecline(room, self, true)
        standingTasks.spawn {
            let end: DepartureEnd
            do {
                end = try await actions.decline(room)
            } catch {
                Log.ui.error("an invite's decline could not be recorded: \(cases: error)")
                inform(RoomAdminCopy.failure(.storage))
                return
            }
            switch end {
            case .left: declined()
            case .refused(let refusal): inform(AppCopy.departureRefused(refusal, of: .decline))
            case .stoppedWaiting: break
            }
        }
    }

    /// The combined command is available only where the account can carry out both steps.
    static func gated(_ content: PaneStanding, capabilities: AccountCapabilities) -> PaneStanding {
        guard case .bar(let bar) = content, bar.buttons.contains(.block), !canBlockInvitation(capabilities) else {
            return content
        }
        return .bar(bar.without(.block))
    }

    /// Whether an account can carry out the two commands offered by Block… on an invitation.
    static func canBlockInvitation(_ capabilities: AccountCapabilities) -> Bool {
        capabilities.availability(of: .ignoreUser) == .offered && capabilities.availability(of: .declineInvite) == .offered
    }

    /// Asks by user ID before blocking the sender of the invitation.
    package func blockInviter(of room: RoomId) {
        guard !stopped, !acceptsRunning.contains(room), Self.canBlockInvitation(capabilities.current),
              invitationBlocks.value[room] == nil, bulkDeclines.value[room] != .pending, askingToBlock.insert(room).inserted else {
            return
        }
        standingTasks.spawn { [weak self] in
            guard let self else { return }
            guard let inviter = try? await self.inviter(of: room), !self.stopped, self.drawsInWindow, !self.acceptsRunning.contains(room) else {
                self.askingToBlock.remove(room)
                return
            }
            let question = Confirmation(
                message: L10n.detailsBlockQuestion(name: UserText(inviter.rawValue)), detail: L10n.invitationBlockDetail(name: UserText(inviter.rawValue)),
                confirmTitle: L10n.detailsBlockConfirm(), destructive: true, defaultButton: .cancel)
            self.ui.confirm(question, on: self.services.pane.hostWindow) { [weak self] answer in
                guard let self else { return }
                self.askingToBlock.remove(room)
                guard case .confirmed = answer, self.drawsInWindow, self.invitationBlocks.value[room] == nil else { return }
                self.runInvitationBlock(inviter, in: room)
            }
        }
    }

    /// Reads the invitation again so a delayed response cannot decline a room joined elsewhere or target a new inviter.
    private func inviter(of room: RoomId) async throws(StoreFailure) -> UserId? {
        let own = surface.account.userId
        let reading = try await surface.readers.read { snapshot throws(StoreFailure) in
            try RoomFacts(account: own).ownMembership(of: room, in: snapshot)
        }.value
        guard case .known(.invited(inviter: .named(let inviter))) = reading else { return nil }
        return inviter
    }

    /// Records the choice beside this room and hands off focus before its controls disappear.
    private func setInvitationBlock(_ decision: InvitationBlockDecision?, in room: RoomId) {
        guard invitationBlocks.value[room] != decision else { return }
        if decision?.pending == true, drawsInWindow, shownRoom == room {
            retainListFocusBeforeHiding(services.pane.standingBar)
        }
        invitationBlocks.value[room] = decision
    }

    /// The native menu offers the same remedies as the invitation itself during a split result.
    func invitationDecisionContent(in room: RoomId) -> StandingBarContent? {
        guard let decision = invitationBlocks.value[room] else { return nil }
        return RoomStandingBar.invitationDecision(decision, canBlock: Self.canBlockInvitation(capabilities.current),
                                                  canDecline: capabilities.current.availability(of: .declineInvite) == .offered)
    }

    /// Retries the block the person already chose, without advancing to a decline on refusal.
    func retryInvitationBlock(in room: RoomId) {
        guard case .blockRefused(let inviter, _) = invitationBlocks.value[room] else { return }
        runInvitationBlock(inviter, in: room)
    }

    /// Waits for a confirmed block before starting the dependent decline.
    private func runInvitationBlock(_ inviter: UserId, in room: RoomId) {
        guard !stopped, drawsInWindow, !acceptsRunning.contains(room), bulkDeclines.value[room] != .pending,
              Self.canBlockInvitation(capabilities.current) else { return }
        setInvitationBlock(.blocking(inviter), in: room)
        let clock = OpenedClock.continuous(of: surface.time)
        standingTasks.spawn { [weak self] in
            // A block the server has not answered after a while says so and offers to decline without it (V3N-9).
            do throws(CancellationError) {
                try await clock.sleep(for: InvitationBlockDecision.slowAfter)
            } catch {
                return
            }
            guard let self, !self.stopped, self.invitationBlocks.value[room] == .blocking(inviter) else { return }
            self.setInvitationBlock(.blockingSlowly(inviter), in: room)
        }
        standingTasks.spawn { [weak self] in
            guard let self else { return }
            do {
                guard try await self.inviter(of: room) == inviter else {
                    self.setInvitationBlock(nil, in: room)
                    return
                }
            } catch {
                self.showInvitationRefusal(.blockRefused(inviter, .storage), in: room)
                return
            }
            guard !self.stopped, self.isBlocking(inviter, in: room) else { return }
            let result = await self.surface.ignoredUsers.ignoreAndWait(inviter, capabilities: self.capabilities.current)
            guard !self.stopped, self.isBlocking(inviter, in: room) else { return }
            switch result {
            case .accepted: self.runInvitationDecline(inviter, blocked: true, in: room)
            case .failed(let refusal): self.showInvitationRefusal(.blockRefused(inviter, refusal), in: room)
            case .withdrawn, .stoppedWaiting: self.showInvitationRefusal(.blockRefused(inviter, .connection(.cancelled)), in: room)
            }
        }
    }

    /// Whether the block of `inviter` in `room` is still waiting for the server, slowly or not.
    private func isBlocking(_ inviter: UserId, in room: RoomId) -> Bool {
        switch invitationBlocks.value[room] {
        case .blocking(let user)?, .blockingSlowly(let user)?: user == inviter
        default: false
        }
    }

    /// Sends only the decline after the person explicitly chooses its separate action: after a refused block, or while a
    /// block waits for a server that has not answered.
    func declineWithoutBlocking(in room: RoomId) {
        let inviter: UserId
        switch invitationBlocks.value[room] {
        case .blockRefused(let user, _)?, .blockingSlowly(let user)?: inviter = user
        default: return
        }
        guard drawsInWindow else { return }
        runInvitationDecline(inviter, blocked: false, in: room)
    }

    /// Retries a decline without writing the account's block list again.
    func retryInvitationDecline(in room: RoomId) {
        guard drawsInWindow, case .declineRefused(let inviter, let blocked, let refusal) = invitationBlocks.value[room],
              refusal != .serverNoticeRoom else { return }
        runInvitationDecline(inviter, blocked: blocked, in: room)
    }

    /// Follows an independent or dependent decline and keeps a failed attempt beside the invitation.
    private func runInvitationDecline(_ inviter: UserId, blocked: Bool, in room: RoomId) {
        guard bulkDeclines.value[room] != .pending else { return }
        guard !stopped, !acceptsRunning.contains(room), capabilities.current.availability(of: .declineInvite) == .offered else {
            if blocked { showInvitationRefusal(.declineRefused(inviter, blocked: true, .other(.connection(.cancelled))), in: room) }
            return
        }
        let waiting = InvitationBlockDecision.declining(inviter, blocked: blocked)
        let declined = services.followDecline(room, self, true)
        setInvitationBlock(waiting, in: room)
        standingTasks.spawn { [weak self] in
            guard let self else { return }
            do {
                guard try await self.inviter(of: room) == inviter else {
                    self.setInvitationBlock(nil, in: room)
                    return
                }
                guard !self.stopped, self.invitationBlocks.value[room] == waiting else { return }
                let result = try await self.actions.decline(room)
                guard !self.stopped else { return }
                switch result {
                case .left: declined()
                case .refused(let reason) where self.invitationBlocks.value[room] == waiting:
                    self.showInvitationRefusal(.declineRefused(inviter, blocked: blocked, reason), in: room)
                case .stoppedWaiting where self.invitationBlocks.value[room] == waiting:
                    self.showInvitationRefusal(.declineRefused(inviter, blocked: blocked, .other(.connection(.cancelled))), in: room)
                case .refused, .stoppedWaiting: break
                }
            } catch {
                guard !self.stopped, self.invitationBlocks.value[room] == waiting else { return }
                self.showInvitationRefusal(.declineRefused(inviter, blocked: blocked, .other(.storage)), in: room)
            }
        }
    }

    /// Keeps an inline refusal with its room. A background decline can also be retried on the invoking window.
    private func showInvitationRefusal(_ decision: InvitationBlockDecision, in room: RoomId) {
        guard !stopped else { return }
        setInvitationBlock(decision, in: room)
        guard drawsInWindow, shownRoom != room else { return }
        let window = services.pane.hostWindow
        switch decision {
        case .blockRefused:
            ui.inform(decision.sentence, on: window)
        case .declineRefused(_, _, let reason) where reason != .serverNoticeRoom && capabilities.current.availability(of: .declineInvite) == .offered:
            ui.informRetrying(decision.sentence, on: window) { [weak self] answer in
                guard answer == .tryAgain else { return }
                self?.retryInvitationDecline(in: room)
            }
        default:
            ui.inform(decision.sentence, on: window)
        }
    }

    /// Decline All Invitations… (hostile-input B17): reads from the store, at the press, every invitation the
    /// Invitations section lists (`ShownInvitations`: never a request to join, a dismissed or a hidden invitation, and
    /// not only the rows the sidebar has loaded), asks first with their count, and only after Decline All declines each,
    /// one after another through the departure queue. A changed list or unreadable store is explained at the window
    /// before there is any question or command.
    package func declineAllInvitations() {
        guard drawsInWindow, canDeclineBulkInvitations else { return }
        let readers = surface.readers
        let tasks = standingTasks
        let ui = ui
        let pane = services.pane
        tasks.spawn { [weak self] in
            let rooms: [RoomId]
            do {
                rooms = try await readers.read { snapshot throws(StoreFailure) in try ShownInvitations.rooms(in: snapshot) }.value
            } catch {
                Log.ui.error("the invitations of Decline All could not be read: \(cases: error)")
                guard self?.drawsInWindow == true, self?.capabilities.current.availability(of: .declineInvite) == .offered else { return }
                ui.informRetrying("Fabric couldn’t read your invitations.", on: pane.hostWindow) { [weak self] answer in
                    guard answer == .tryAgain else { return }
                    self?.declineAllInvitations()
                }
                return
            }
            guard self?.drawsInWindow == true, self?.capabilities.current.availability(of: .declineInvite) == .offered else { return }
            guard rooms.count > 1 else {
                ui.inform("Your invitations changed. Fewer than two remain.", on: pane.hostWindow)
                return
            }
            let question = Confirmation(
                message: L10n.invitationsDeclineAllQuestion(count: rooms.count), detail: L10n.invitationsDeclineAllDetail(),
                confirmTitle: L10n.invitationsDeclineAllConfirm(), destructive: true, defaultButton: .cancel)
            ui.confirm(question, on: pane.hostWindow) { [weak self] answer in
                guard case .confirmed = answer else { return }
                self?.performBulkDecline(rooms)
            }
        }
    }

    /// Follows only the invitations that the person confirmed or explicitly chose to retry.
    private func performBulkDecline(_ rooms: [RoomId]) {
        guard !rooms.isEmpty, !bulkDeclineRunning, drawsInWindow,
              capabilities.current.availability(of: .declineInvite) == .offered else { return }
        let presentedRoom = shownRoom
        bulkDeclineRunning = true
        standingTasks.spawn { [weak self] in
            guard let self else { return }
            var failed: [(RoomId, DepartureRefusal)] = []
            for room in rooms {
                guard !self.stopped, !Task.isCancelled else { break }
                if let refusal = await self.bulkDecline(room, announce: presentedRoom == room) {
                    failed.append((room, refusal))
                }
            }
            self.bulkDeclineRunning = false
            self.showBulkDeclineResult(failed)
        }
    }

    /// A stale approval cannot send a leave for a room the account has since joined.
    private func bulkDecline(_ room: RoomId, announce: Bool) async -> DepartureRefusal? {
        guard !acceptsRunning.contains(room), invitationBlocks.value[room]?.pending != true,
              bulkDeclines.value[room] != .refused(.serverNoticeRoom) else { return nil }
        let own = surface.account.userId
        let declined = services.followDecline(room, self, announce)
        let result: DepartureEnd
        do {
            let membership = try await surface.readers.read { snapshot throws(StoreFailure) in
                try RoomFacts(account: own).ownMembership(of: room, in: snapshot)
            }.value
            guard case .known(.invited) = membership else {
                setBulkDecline(nil, in: room)
                return nil
            }
            guard !stopped, !Task.isCancelled, !acceptsRunning.contains(room), invitationBlocks.value[room]?.pending != true,
                  capabilities.current.availability(of: .declineInvite) == .offered else { return nil }
            setInvitationBlock(nil, in: room)
            setBulkDecline(.pending, in: room)
            result = try await actions.decline(room)
        } catch {
            result = .refused(.other(.storage))
        }
        guard !stopped, !Task.isCancelled else { return nil }
        switch result {
        case .left:
            setBulkDecline(nil, in: room)
            declined()
            return nil
        case .stoppedWaiting:
            setBulkDecline(nil, in: room)
            return nil
        case .refused(let refusal):
            setBulkDecline(.refused(refusal), in: room)
            return refusal
        }
    }

    /// Restyles this invitation without reopening the room list or moving its selection.
    private func setBulkDecline(_ state: BulkInvitationDecline?, in room: RoomId) {
        guard bulkDeclines.value[room] != state else { return }
        if state == .pending, drawsInWindow, shownRoom == room {
            retainListFocusBeforeHiding(services.pane.standingBar)
        }
        bulkDeclines.value[room] = state
        list.showInvitationDecline(state?.rowStatus, in: room)
    }

    /// The native menu leaves out a decline already pending or known to be unavailable.
    func canDeclineInvitation(in room: RoomId) -> Bool {
        switch bulkDeclines.value[room] {
        case .pending, .refused(.serverNoticeRoom): false
        case .refused, nil: capabilities.current.availability(of: .declineInvite) == .offered
        }
    }

    /// A second bulk action is unavailable while this account is already declining invitations.
    var canDeclineBulkInvitations: Bool {
        !bulkDeclineRunning && capabilities.current.availability(of: .declineInvite) == .offered
    }

    /// Gives one summary and keeps the retry scoped to the failed invitations that can still be declined.
    private func showBulkDeclineResult(_ failed: [(RoomId, DepartureRefusal)]) {
        guard !failed.isEmpty, drawsInWindow else { return }
        let message = failed.count == 1 ? "Fabric couldn’t decline one invitation." : "Fabric couldn’t decline \(failed.count) invitations."
        let retry = failed.compactMap { room, refusal in refusal == .serverNoticeRoom ? nil : room }
        guard !retry.isEmpty, capabilities.current.availability(of: .declineInvite) == .offered else {
            ui.inform(message, on: services.pane.hostWindow)
            return
        }
        ui.informRetrying(message, on: services.pane.hostWindow) { [weak self] answer in
            guard let self, answer == .tryAgain else { return }
            self.performBulkDecline(retry.filter { self.bulkDeclines.value[$0] != nil })
        }
    }

    /// Go to New Room or Join New Room on the replaced `room`: the successor at once when the account is in it;
    /// otherwise, for Join New Room only, joined through the tombstone sender's server first, then shown
    /// (`RoomUpgradeNavigation.goToSuccessor`); a refused join is said. Go to New Room on a successor the account is no
    /// longer in sends nothing, and the bar reads the offer again, so it says Join where a press would join.
    private func goToSuccessor(of room: RoomId, mayJoin: Bool, inform: @escaping @MainActor (String) -> Void) {
        let upgrades = surface.upgrades
        let server = surface.account.userId.server.rawValue
        let access = capabilities.current.tokenAccess
        standingTasks.spawn { [weak self] in
            let navigation = await upgrades.goToSuccessor(from: room, access: access, mayJoin: mayJoin)
            guard let self, self.drawsInWindow, self.shownRoom == room else {
                return
            }
            switch navigation {
            case .open(.successor(let successor)), .joined(.successor(let successor)):
                self.open(successor, origin: .keyboard)
            case .refused(let refusal):
                inform(GuestCopy.joinRefusal(refusal, server: server))
            case .notRecorded:
                inform(RoomAdminCopy.failure(.storage))
            case .wouldJoin:
                let updated = await upgrades.offer(for: room, access: access)
                guard self.drawsInWindow, self.shownRoom == room, let model = self.standing, model.room == room else {
                    return
                }
                switch (model.standing, updated) {
                case (_, .askToJoin(let link)), (.left(_, .successor), .join(let link)):
                    self.services.previewSuccessor(link.room, link.via, self)
                case (.replaced, _):
                    self.services.pane.showStanding(RoomStandingBar.replacedContent(offering: updated))
                default:
                    break
                }
            case .open, .joined, .stoppedWaiting, .noLink:
                break
            }
        }
    }

    /// Returns once every Accept and Decline the standing bar started has ended, the ones started meanwhile included:
    /// recorded or not, refused and told or accepted. A caller reads what the bar's answers did once, instead of waiting
    /// for the one effect it expects, which an answer that ended another way would never bring.
    @discardableResult
    package func standingActionsSettled() async -> TasksWaitEnd {
        await standingTasks.settled()
    }

    /// Follows where the account stands in `room` while it is shown, and gives the pane the composer or the bar.
    private func watchStanding(of room: RoomId) {
        let model = RoomStandingModel(
            room: room, own: surface.account.userId, capabilities: capabilities, reader: surface.readers, feed: surface.feed,
            scheduler: services.scheduler)
        standing = model
        applyStanding(of: model)
    }

    /// Whether the bar shows `room`'s request as pending: its read standing says so, or, before the standing is read, the
    /// list row's knock does (the bar's Cancel Request is offered from that row at once).
    private func showsPendingRequest(in room: RoomId) -> Bool {
        switch standing?.standing {
        case .requestPending?:
            return true
        case .notRead?, nil:
            if case .knocked? = list.displayed.first(where: { $0.id == room })?.standing { return true }
            return false
        default:
            return false
        }
    }

    /// Gives the pane what `model` says now, and again at its next change while it is the shown room's; the pane is the
    /// window's, so a session whose room the pane no longer shows (another room, another account) leaves it alone.
    private func applyStanding(of model: RoomStandingModel) {
        let (standing, blockDecision, bulkDecline) = withObservationTracking {
            (model.standing, invitationBlocks.value[model.room], bulkDeclines.value[model.room])
        } onChange: { [weak self, weak model] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self, weak model] in
                    guard let self, let model, self.standing === model else {
                        return
                    }
                    self.applyStanding(of: model)
                }
            }
        }
        guard case .room(let room, _, let composer) = shown, room == model.room, services.pane.composer === composer else {
            return
        }
        // A store a newer version wrote cannot be written here: no message box, and the reason in its place.
        if health.storeIsNewer {
            services.pane.showStanding(.bar(StandingBarContent(line: AppCopy.newerStoreLine, buttons: [])))
            return
        }
        let resolved: RoomStanding
        if standing == .notRead {
            let row = list.displayed.first { $0.id == room }
            switch (row?.standing, row?.preview) {
            case (.held(.banned)?, _): resolved = .banned
            case (.knocked?, _): resolved = .requestPending
            case (_, .invitation?): resolved = .invited(.open(nil))
            case _ where blockDecision != nil || bulkDecline != nil: resolved = .invited(.open(nil))
            default: resolved = standing
            }
        } else {
            resolved = standing
        }
        let content: PaneStanding
        if let blockDecision, case .invited(let invitation) = resolved,
           invitation.belongsTo(blockDecision.inviter) {
            content = .bar(RoomStandingBar.invitationDecision(
                blockDecision, canBlock: Self.canBlockInvitation(capabilities.current),
                canDecline: capabilities.current.availability(of: .declineInvite) == .offered))
        } else {
            if let blockDecision, invitationBlocks.value[room] == blockDecision {
                setInvitationBlock(nil, in: room)
            }
            let base = Self.standingContent(resolved, capabilities: capabilities.current)
            if let bulkDecline, case .invited = resolved, case .bar(let bar) = base {
                content = .bar(bulkDecline.content(replacing: bar))
            } else {
                if let bulkDecline, bulkDeclines.value[room] == bulkDecline { setBulkDecline(nil, in: room) }
                content = base
            }
        }
        switch (services.pane.standing, content) {
        case (.composer, .bar):
            retainListFocusBeforeHiding(services.pane.composerSurface)
        case (.bar, .composer):
            retainListFocusBeforeHiding(services.pane.standingBar)
        default:
            break
        }
        switch (resolved, content) {
        case (.replaced, _):
            showReplacedBar(of: model)
        case (.left(_, .successor), .bar(let held)):
            showReplacedBar(of: model, held: held)
        default:
            let reviewingInvitation: Bool = if case .invited = resolved { true } else { false }
            services.pane.showStanding(content, reviewingInvitation: reviewingInvitation)
        }
        focusAcceptedComposerIfVisible(room)
    }

    /// Hands the keyboard to the list before AppKit chooses a new field for a removed room control.
    private func retainListFocusBeforeHiding(_ view: NSView?) {
        guard let view, let window = services.pane.hostWindow, let responder = window.firstResponder as? NSView,
              responder === view || responder.isDescendant(of: view)
        else {
            return
        }
        if services.focus.focus(.roomList) == .notRegistered {
            window.makeFirstResponder(nil)
        }
    }

    /// Focuses the composer once both the accepted join and its visible editor are available.
    private func focusAcceptedComposerIfVisible(_ room: RoomId, turnsLeft: Int = 10) {
        guard focusAfterAcceptance == room, case .composer = services.pane.standing else { return }
        guard !services.focus.hasKeyboard(.searchField) else {
            focusAfterAcceptance = nil
            return
        }
        switch services.focus.current {
        case .transient?, .rightCard?:
            focusAfterAcceptance = nil
        default:
            // The joined conversation's composer may be drawn a turn after the pane shows it: wait for it rather than
            // leave the keyboard in the list (A74). Its editor shows only once the surface lays out after the bar left,
            // so lay it out now; nothing else does before the next display pass.
            services.pane.composerSurface.layoutSubtreeIfNeeded()
            if services.focus.focus(.mainComposer(room)) == .focused {
                focusAfterAcceptance = nil
                services.focus.roomOpened(room)
            } else if turnsLeft > 0 {
                tasks.onNextTurn { [weak self] in self?.focusAcceptedComposerIfVisible(room, turnsLeft: turnsLeft - 1) }
            } else {
                focusAfterAcceptance = nil
                services.focus.roomOpened(room)
            }
        }
    }

    /// Shows the successor's live offer without losing the held room's departure caption or cleanup action.
    private func showReplacedBar(of model: RoomStandingModel, held: StandingBarContent? = nil) {
        let room = model.room
        let standing = model.standing
        let waiting = held.map { .bar($0.without(.goToNewRoom)) } ?? RoomStandingBar.replacedContent(offering: nil)
        services.pane.showStanding(waiting)
        let upgrades = surface.upgrades
        let access = capabilities.current.tokenAccess
        standingTasks.spawn { [weak self, weak model] in
            let offer = await upgrades.offer(for: room, access: access)
            guard let self, let model, self.drawsInWindow, self.standing === model, model.standing == standing, self.shownRoom == room else {
                return
            }
            if let held {
                switch offer {
                case .open, .join, .askToJoin: self.services.pane.showStanding(.bar(held))
                case .caption, .none: self.services.pane.showStanding(waiting)
                }
            } else {
                self.services.pane.showStanding(RoomStandingBar.replacedContent(offering: offer))
            }
        }
    }

    /// Quit must include typing behind Return. Only local recording can delay
    /// that handoff. Delivery and network uploads run independently.
    package func keepDrafts() -> [ComposerController] {
        let editors = composers.allObjects
        for composer in editors { composer.keepDraftNow() }
        return editors.filter(\.handingOffSend)
    }

    /// Puts `text`, a notification's Reply that could not be recorded, into the shown conversation's message box.
    package func keepUnsentReply(_ text: UserText, otherwise: @escaping @MainActor () -> Void) {
        guard case .room(_, _, let composer) = shown else {
            otherwise()
            return
        }
        tasks.spawn {
            let kept = await composer.keepUnsentReply(text)
            if !kept { otherwise() }
        }
    }

    /// Shows the status line instead of a room. A session the window does not show forgets its room without touching
    /// the window, and one whose account left does nothing.
    package func showNoRoom() {
        guard ui.isLive else {
            return
        }
        if drawsInWindow { rememberReadingStop(services.readingPlaces().main) }
        shownTyping?.end()
        shownTyping = nil
        if case .room(_, _, let leaving) = shown {
            leaving.keepDraftNow()
        }
        shown = .none
        standing = nil
        guard drawsInWindow else {
            return
        }
        services.pane.showStatus(AppCopy.noRoomSelected)
        if listView.tab == .directMessages, case .browsing = directVisit {
            updateFirstConversationCard()
        } else {
            // Account and draft navigation reset tabs before the replacement takes its slot.
            tasks.onNextTurn { [weak self] in self?.updateFirstConversationCard() }
        }
    }

    /// Selects `room`'s row in the list (once it shows it), without opening it again.
    private func selectRow(of room: RoomId) {
        list.select(room)
    }

    /// Reports the event of an `around` anchor once the timeline shows its row.
    private func watchForEvent(of anchor: TimelineAnchor, in room: RoomId) {
        guard case .around(let event) = anchor else {
            eventWatch = nil
            return
        }
        let watch = EventShownWatch(scheduler: services.scheduler, timeline: services.timeline, room: room, event: event) { [weak self] shown in
            self?.services.recording.record(.eventShown(room: room, event: shown))
            self?.eventWatch = nil
        }
        eventWatch = watch
        watch.arm()
    }

    /// A search hit in the same main transcript leaves the composer, draft and live subscriptions in place.
    func previewLoaded(_ event: EventId, in room: RoomId) -> Bool {
        guard drawsInWindow, case .room(let current, let model, _) = shown, current == room, model.thread == .main,
            services.timeline.model === model, services.timeline.revealLoadedPreview(of: event)
        else { return false }
        watchForEvent(of: .around(event), in: room)
        return true
    }

    /// Scrolls the shown timeline of `room` to `transaction`'s row once it shows it: the Dock's Not Delivered item
    /// (DESIGN.md 3.28.2). Showing another room ends the watch.
    package func scrollTo(undelivered transaction: TransactionId, in room: RoomId) {
        let watch = UndeliveredScrollWatch(scheduler: services.scheduler, timeline: services.timeline, room: room, transaction: transaction) { [weak self] in
            self?.undeliveredWatch = nil
        }
        undeliveredWatch = watch
        watch.arm()
    }

    /// The migration's progress changed: the window draws the footer again.
    private func migrationChanged(_ progress: MigrationProgress) {
        health.changed()
    }

    /// Whether `room` of `account` sends typing notifications: as its Send Read Receipts switch reads, the conversation's
    /// own value where it was turned, else the account's receipt choice, which covers typing notifications too ([D17]).
    /// Before the choice is read (the session reads it once the first frame is drawn), none is sent.
    static func sendsTyping(in room: RoomId, of account: AccountKey, conversations: ConversationPreferences, choice: AccountReceiptChoice) -> Bool {
        conversations.value(.readReceipts, of: room, account: account) ?? choice.sendsPublic ?? false
    }
}

/// The process parts an account session's Settings and health banner read.
package struct SessionContext {
    /// The Settings panes' parts.
    package let settings: SettingsContext
    /// The health banner's facts.
    package let health: HealthInputs
    /// The banners' fixes.
    package let bannerActions: any BannerActions
}

/// The room a session shows.
package enum ShownRoom {
    case none
    /// This room, its timeline model and its composer.
    case room(RoomId, TimelineModel, ComposerController)
}

/// The main window's parts every session uses.
package struct SessionServices {
    package let scheduler: any FrameScheduling
    /// Access to saved sidebar disclosures for each account on this Mac.
    package let sidebarDisclosure: ((AccountKey) -> SidebarDisclosureMemory)?
    package let timeline: TimelineViewController
    /// The window's content pane.
    package let pane: RoomPaneController
    /// The window's focus owners.
    package let focus: FocusCoordinator
    /// Accessibility notifications.
    package let poster: any AccessibilityPosting
    /// Whether VoiceOver runs: the view, scope and filter changes are announced only then (DESIGN.md 3.32.6).
    package let screenReader: any ScreenReaderStatus
    /// The continuous clock of pointer holds.
    package let clock: any InstantClock
    /// The clock the timelines stamp echoes with and wake their pending look on: the window's (the Mac's wall clock in the
    /// running app), or the wall time moved on by `clock` when none is given.
    package let echoClock: any EchoClock
    /// The locale texts are formatted in.
    package let locale: Locale
    /// The freshness reports of the accounts.
    package let freshness: FreshnessBoard
    /// The warm windows of recently shown rooms.
    package let warm: WarmTimelines
    /// The composer's drafts in `ui.sqlite`.
    package let drafts: any DraftStoring
    /// The window's selection in `ui.sqlite`.
    package let selection: SelectionStore
    /// Where navigation milestones go.
    package let recording: any LaunchRecording
    /// Hears every room the window shows, for Go › Back and Forward, with where the person was reading what it left.
    package let visited: (HistoryEntry, LeftPlaces) -> Void
    /// Where the person reads the window now: the conversation and the thread card beside it.
    package let readingPlaces: () -> LeftPlaces
    /// The window's account scopes: the session's own is its account's (`AccountUIScope`).
    package let scopes: AccountScopes
    /// The session the window shows now, if any: only that one draws into the window's timeline and pane.
    package let shownSession: @MainActor () -> AccountSession?
    /// The window's automatic download limit, which the account's image rows fetch under.
    package let downloadLimit: AutomaticDownloadLimit
    /// Whether the composer's autocomplete popup goes on screen or is recorded off screen.
    package let presentation: SurfacePresentation
    /// Where the window's attention facts come from (a test copy's stand-in, or what AppKit observes).
    package let attention: AttentionReading
    /// Each conversation's switches of this Mac: the activity lines the timelines leave out and the composers' typing notifications follow them.
    package let conversations: ConversationPreferences
    /// Announces who types in the shown conversation (DESIGN.md 3.32.6); none in a window that announces nothing.
    package let typing: TypingAnnouncer?
    /// Whether the window offers a conversation's own activity line choices and carries the old per-conversation
    /// switches into them (`InterfaceParts.conversationActivityOffered`).
    package let activityLinesOffered: Bool
    /// Returns to a held room through the same join route as a preview.
    package let rejoinHeldRoom: (RoomId, AccountSession) -> Void
    /// Withdraws the pending request through the sidebar's route.
    package let withdrawRoomRequest: (RoomId, AccountSession) -> Void
    /// Captures where a decline began. The completion leaves the declined room and can also confirm the result.
    package let followDecline: @MainActor (RoomId, AccountSession, _ announce: Bool) -> @MainActor () -> Void
    /// Shows the same destination preview as a link from this account.
    package let previewSuccessor: (RoomId, [ServerName], AccountSession) -> Void
    /// The sidebar's confirm-before-removing routes.
    package let heldRoomListAction: (HeldRoomListAction, RoomId, AccountSession) -> Void
    /// The window cap of a test copy (`InterfaceParts.storedRowCap`); nil keeps the shipped cap.
    package let storedRowCap: Int?
    /// Reads Activity's reply context at a send press in the active conversation or thread composer.
    package let activityOccurrences: (ComposerController, ComposerMode) -> Set<String>

    /// Parts from their values.
    package init(
        scheduler: any FrameScheduling, timeline: TimelineViewController, pane: RoomPaneController, focus: FocusCoordinator,
        poster: any AccessibilityPosting, screenReader: any ScreenReaderStatus, clock: any InstantClock, locale: Locale, freshness: FreshnessBoard,
        warm: WarmTimelines,
        drafts: any DraftStoring, selection: SelectionStore, recording: any LaunchRecording, downloadLimit: AutomaticDownloadLimit,
        presentation: SurfacePresentation, visited: @escaping (HistoryEntry, LeftPlaces) -> Void,
        readingPlaces: @escaping () -> LeftPlaces = { LeftPlaces(main: nil) },
        scopes: AccountScopes,
        shownSession: @escaping @MainActor () -> AccountSession?, conversations: ConversationPreferences = .memory(), echoClock: (any EchoClock)? = nil,
        typing: TypingAnnouncer? = nil, attention: AttentionReading = .observed, activityLinesOffered: Bool = false, storedRowCap: Int? = nil,
        activityOccurrences: @escaping (ComposerController, ComposerMode) -> Set<String> = { _, _ in [] },
        sidebarDisclosure: ((AccountKey) -> SidebarDisclosureMemory)? = nil,
        rejoinHeldRoom: @escaping (RoomId, AccountSession) -> Void,
        withdrawRoomRequest: @escaping (RoomId, AccountSession) -> Void,
        followDecline: @escaping @MainActor (RoomId, AccountSession, _ announce: Bool) -> @MainActor () -> Void = { _, _, _ in {} },
        previewSuccessor: @escaping (RoomId, [ServerName], AccountSession) -> Void,
        heldRoomListAction: @escaping (HeldRoomListAction, RoomId, AccountSession) -> Void
    ) {
        self.sidebarDisclosure = sidebarDisclosure
        self.storedRowCap = storedRowCap
        self.activityOccurrences = activityOccurrences
        self.activityLinesOffered = activityLinesOffered
        self.scheduler = scheduler
        self.timeline = timeline
        self.pane = pane
        self.focus = focus
        self.poster = poster
        self.screenReader = screenReader
        self.clock = clock
        self.echoClock = echoClock ?? InstantEchoClock(clock: clock)
        self.locale = locale
        self.freshness = freshness
        self.warm = warm
        self.drafts = drafts
        self.selection = selection
        self.recording = recording
        self.downloadLimit = downloadLimit
        self.presentation = presentation
        self.visited = visited
        self.readingPlaces = readingPlaces
        self.scopes = scopes
        self.shownSession = shownSession
        self.conversations = conversations
        self.typing = typing
        self.attention = attention
        self.rejoinHeldRoom = rejoinHeldRoom
        self.withdrawRoomRequest = withdrawRoomRequest
        self.followDecline = followDecline
        self.previewSuccessor = previewSuccessor
        self.heldRoomListAction = heldRoomListAction
    }

    /// The timeline context of `surface`'s account, whose rows offer what `capabilities` allow and Forward… as
    /// `forwarding` answers, and whose echoes follow their uploads on the process's transfer board.
    func context(for surface: AccountSurface, capabilities: LiveCapabilities, forwarding: ForwardReachModel?) -> TimelineContext {
        TimelineContext(
            account: surface.key, ownUser: surface.account.userId, ownDevice: surface.account.deviceId, reader: surface.readers, feed: surface.feed, scheduler: scheduler,
            pagination: surface.pagination, events: surface.events, retryClock: surface.time.continuous, echoes: surface.echoes, freshness: freshness, warm: warm,
            formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale), capabilities: capabilities, uploads: surface.uploads,
            clock: echoClock, forwarding: forwarding, storedRowCap: storedRowCap ?? TimelineRows.storedCap)
    }
}

/// Reports once that the timeline shows an event's row (PN-S40: the clicked event is rendered from the store).
///
/// It checks the table at frames while the timeline is still loading or its focus is still being placed (DC 7.5),
/// and stops when the row is shown or the timeline shows rows without it once the focus settled, so it never keeps
/// the display link running. The row watched is the one the focus centres: the original when the link named an edit.
package final class EventShownWatch: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The re-arms after a focus change, on a later main-actor turn.
    private let tasks = ModelTasks()
    private let timeline: TimelineViewController
    private let room: RoomId
    private let event: EventId
    /// Called once when the row is shown, with the event shown.
    private let shown: (EventId) -> Void

    package init(scheduler: any FrameScheduling, timeline: TimelineViewController, room: RoomId, event: EventId, shown: @escaping (EventId) -> Void) {
        self.scheduler = scheduler
        self.timeline = timeline
        self.room = room
        self.event = event
        self.shown = shown
    }

    /// Starts watching at the next frame.
    package func arm() {
        scheduler.requestFrame(for: self)
    }

    /// Arms again once `model`'s focus changes, rather than at every frame while it waits for ownership, which may take
    /// as long as a handover does.
    private func armOnFocusChange(of model: TimelineModel) {
        _ = withObservationTracking {
            model.focus
        } onChange: { [weak self] in
            MainActor.assumeIsolated {
                self?.tasks.onNextTurn { [weak self] in
                    self?.arm()
                }
            }
        }
    }

    /// One frame: reports the row, waits for the window, or stops.
    package func frame(_ tick: FrameTick) {
        guard let model = timeline.model, model.room == room else {
            return
        }
        // Moving to a nearby search result keeps the original store window and its
        // focus. Prefer the requested row when it is already here. A permalink to
        // an edit has no row of its own, so it still reports the placed original.
        if TimelineItem.contains(row: .item(.event(event)), in: timeline.displayed) {
            shown(event)
            return
        }
        if let centred = model.focus.placedEvent, centred != event,
            TimelineItem.contains(row: .item(.event(centred)), in: timeline.displayed)
        {
            shown(centred)
            return
        }
        switch (model.content, model.focus) {
        case (.loading, _), (_, .placing):
            scheduler.requestFrame(for: self)
        case (_, .waitingForOwner):
            armOnFocusChange(of: model)
        case (.loaded, _), (.failedKeeping, _), (.failed, _):
            if timeline.displayed.isEmpty || timeline.displayed.count != model.rows.count {
                scheduler.requestFrame(for: self)
            } else {
                Log.ui.notice("a navigation's event is not among the rows the store holds around it")
            }
        }
    }
}

/// Which rail view a session's list shows and what its Home view was showing (DESIGN.md 3.5.1, 3.5.6).
///
/// The DMs and Mentions views are account-wide, so the Home view's scope and filter are put aside when another view is
/// chosen and given back when Home is chosen again; choosing Home while it is shown returns the scope to the whole
/// account and keeps the filter. A space chosen in any view becomes the Home view's scope and shows the Home view.
package final class SessionListView {
    package private(set) var tab = RailTab.home
    /// The Home view's filter while another view is shown.
    package private(set) var home = RoomListFilter.all
    /// Whether View › All Unreads shows the account's unread messages over the list or in the reading pane; choosing any
    /// view, Home included, or a space ends it.
    package var showsUnreads = false

    /// Home, showing every conversation.
    package init() {}

    /// A space tile or Go › Space chose `scope`: the Home view's scope, and the Home view shows (3.5.1).
    package func scoped(_ scope: RoomListFilter) {
        showsUnreads = false
        tab = .home
        home = scope
    }

    /// Chooses `tab` while the list shows `current`, and returns the filter the list shows next. Home, from any view
    /// and by any route (its tab, View › Home, the keyboard), shows the whole account, so its tile is the one lit; a space
    /// is shown by its own tile (DESIGN.md 3.5.1). Home's filter (Unread) is kept: it comes back with Home after DMs or
    /// Mentions, and stays when Home is chosen while shown (3.5.6).
    package func choose(_ tab: RailTab, showing current: RoomListFilter) -> RoomListFilter {
        let leaving = self.tab
        self.tab = tab
        showsUnreads = false
        if leaving == .home, tab != .home {
            home = current
        }
        switch tab {
        case .home:
            let kept = leaving == .home ? current : home
            if case .space = kept {
                return .all
            }
            return kept
        case .directMessages: return .people
        case .mentions: return current
        }
    }
}

/// A held new conversation and the names of its people, as one read gives them.
private struct HeldConversationLine: Sendable {
    let held: HeldConversation
    /// Its people's names, in its order.
    let names: [String]
}

/// Rooms and threads keep separate four-page budgets. A new snapshot supersedes the old one,
/// and a visit consumes its snapshot even when navigation supplied a more specific page.
extension Array where Element == PreparedTimelineOpening {
    /// Keep the latest snapshot per timeline and evict the oldest page first.
    mutating func remember(_ opening: PreparedTimelineOpening) {
        removeAll { !$0.isCurrent || $0.key == opening.key }
        append(opening)
        if count > AccountSession.preparedRoomLimit { removeFirst() }
    }

    /// Consume a visit, returning only a fresh page at the requested anchor.
    mutating func takeOpening(for key: TimelineKey, at anchor: TimelineAnchor? = nil) -> PreparedTimelineOpening? {
        defer { removeAll { $0.key == key || !$0.isCurrent } }
        return first { $0.key == key && (anchor == nil || $0.anchor == anchor) && $0.isCurrent }
    }
}
