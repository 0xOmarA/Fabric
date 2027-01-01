internal import FabricPlatform
package import AppKit
package import FabricComponents
package import FabricCore
package import FabricPresentation
internal import FabricAPI
internal import FabricMedia
package import FabricRuntime
internal import FabricRichText
internal import FabricStore
internal import FabricStrings
internal import FabricSync
package import FabricAccount
internal import FabricTextLayout
package import FabricUI
internal import os

/// The main window (ES 1.8.2, 1.8.10, 1.9): created in `applicationWillFinishLaunching` with the effective appearance,
/// the window background and its autosaved frame, before any content exists, so the first paint is never a white
/// flash; the account's room list, timeline and composer are put into it once the stores are open.
///
/// It owns the window's frame scheduler (one display link, paused while nothing waits), the attention publisher, the
/// focus coordinator, the timeline controller and the content pane, and it is the window's navigator for the activation
/// queue and the handler for the window's menu commands.
///
/// ```swift
/// let window = MainWindowController(parts: parts)
/// window.present()
/// window.show(session: AccountSession(surface: surface, services: window.services(drafts: drafts, selection: selection)))
/// ```
package final class MainWindowController: NSWindowController {
    package static let frameAutosaveName = "FabricMainWindow"
    /// The window's first content size (2.5 `windowDefault`).
    package static let initialSize = FabricMetric.windowDefault

    /// The AppKit parts of the composition.
    package let parts: InterfaceParts
    package let scheduler: FrameScheduler
    package let publisher: AttentionPublisher
    /// Where the publisher's facts go once the runtime exists.
    package let attention = AttentionForwarder()
    /// The window's focus owners.
    package let focus = FocusCoordinator()
    /// Announces who types in the shown conversation while it has keyboard focus (DESIGN.md 3.32.6), fed by the shown
    /// room's typing line.
    package private(set) lazy var typingAnnouncer = makeTypingAnnouncer()
    /// The timeline controller, shared by every room the window shows.
    package let timeline: TimelineViewController
    package let pane: RoomPaneController
    /// Whether Activity is presenting a conversation or thread as its detail.
    var activitySourceShown = false {
        didSet {
            guard activitySourceShown != oldValue else { return }
            threadCard.header.closesToActivity = activitySourceShown
            followBesideClose()
        }
    }
    /// The captured Activity membership awaiting its explicitly opened source's first visible frame.
    var activitySourceReading: ActivitySourceReading?
    var activityReplySource: ActivityReplySource?
    var activityWindows: [AccountKey: NSWindowController] = [:]
    /// The thread card (DESIGN.md C54), shown in the right card while a thread is open.
    package let threadCard: ThreadCardController
    package let sidebar = SidebarController()
    /// The right card's content: a thread, a profile, members, room information or search results.
    package let inspector = InspectorController()
    /// The details sheet or the profile panel while one is open (DESIGN.md 3.13).
    package let details = WindowDetails()
    /// The right card: its header slot (the card's own header until W14.6 and W14.8 fill it) over the inspector.
    package let sideCard: SideCardController
    /// The window's content: the field with the rail and the split view of the list pane and the cards (DESIGN.md 3.3).
    package let shell: ShellRootController
    /// The list pane, the conversation card and the right card.
    package var split: MainSplitViewController {
        shell.split
    }
    /// The right card's split item, collapsed until a thread, a profile or another of its contents opens.
    package var inspectorItem: NSSplitViewItem {
        split.rightCardItem
    }
    /// The conversation card's content: the header, the slots and the room pane.
    package let conversationCard: ConversationCardController
    /// The conversation header [C35], in the card's header slot.
    package let header = ConversationHeaderView()
    /// The toolbar of 3.3.2.
    package let toolbar = MainToolbar()
    /// The toolbar's search field, its scope and its suggestions panel (3.6.1, 3.6.2).
    package let searchField: SearchFieldController
    /// The shown account's search: the model and the results card (3.6.3).
    package internal(set) var search: WindowSearch?
    /// The window delegate and its menu target.
    package let router = FabricMenuRouter()
    /// The menu bar, whose Conversation and Help menus ask this window what to show.
    package let menuBar = MainMenuBuilder.build()
    /// The conversation card's slots, which later packages fill.
    package var slots: ContentPaneSlots {
        conversationCard.slots
    }
    /// The stand-ins of a locked account.
    package let lockedSlots: LockedAccountSlots
    /// The shown account's card, footer lines and locked views (DESIGN.md 3.20).
    package private(set) lazy var windowHealth = WindowHealth(window: self)
    /// The alerts of the shown account's suspension or lock (DESIGN 3.24.8).
    private(set) lazy var restrictionAlerts = RestrictionAlerts(window: self)
    /// The shown conversation's facts, as the menu and the header read them.
    package internal(set) var conversation = MenuConversation.none
    /// The shown conversation's facts as last read (the header and the title change only once they are read).
    package internal(set) var shownFacts: ShownConversationFacts?
    /// The signed-in accounts in Settings > Accounts' order, which the account tile's menu lists (3.19); only these (and
    /// an account whose session opened after the registry listed it) have a live UI scope (`AccountScopes.list(_:)`).
    package var signedInAccounts: [RegisteredAccount] = [] {
        didSet {
            scopes.list(Set(signedInAccounts.map(\.key)))
            followSignedInAccounts()
        }
    }
    /// Each signed-in account's Dock badge value as the Dock last read it, which the account tile's menu shows (3.19).
    package var accountBadges: [AccountKey: BadgeValue] = [:]
    /// Each open account's own photo as its profile names it: the subscription to its picture and the picture once
    /// decoded, which the rail's own avatar and the account and profile menus show (3.3.4, 3.19).
    package internal(set) var ownPhotos: [AccountKey: OwnPhotoShown] = [:]
    /// The Dock tile's badge and menu, once the composition made them: an account that leaves goes from them at once.
    package weak var dock: DockController?
    /// How many times the search field's placeholder was named, so only the latest naming's registry read names it.
    var searchNamings = 0
    /// Each account's recent searches for the new suggestions panel, in memory until their store step (O6, V4).
    var panelRecentSearches: [AccountKey: InMemoryRecentSearches] = [:]
    /// Follows every menu's tracking, so each menu the window opens is registered with the scope of the accounts it may
    /// name while it is open (`menuBegan(_:)`).
    private var menuObservations: [NotificationObservation] = []
    /// The menus open now that name an account, each with its registrations.
    var openMenus: [OpenMenu] = []
    /// The window a menu that begins tracking opened in: `menuWindow(eventWindow:keyWindow:)` of the window of the event
    /// at hand and the key window. Tests stand in for the event, which an offscreen window never gets.
    package var menuWindow: @MainActor (NSMenu) -> NSWindow? = { _ in
        MainWindowController.menuWindow(eventWindow: NSApplication.shared.currentEvent?.window, keyWindow: NSApplication.shared.keyWindow)
    }

    /// The window a menu opened in, from `eventWindow`, the window the event at hand names when the menu began tracking,
    /// and `keyWindow`: the event's window (the click on a pop-up, the key that opened a context menu), else the key
    /// window (an event that names no window, or none).
    package static func menuWindow(eventWindow: NSWindow?, keyWindow: NSWindow?) -> NSWindow? {
        eventWindow ?? keyWindow
    }
    /// Follows the shown conversation's facts.
    var conversationWatch: ConversationWatch?
    /// The picture that covers an explicit room or search preview while its replacement gets ready.
    var paneCurtain: PaneCurtain?
    /// Follows the shown one-to-one conversation's person's presence.
    var peerPresenceWatch: PeerPresenceWatch?
    /// Follows the trust of the shown conversation's people and of an open profile's person (DESIGN.md 3.14.5).
    var peopleTrust: PeopleTrustWatch?
    /// The shown conversation's pinned messages, which the header's Pins tab counts and lists (DESIGN.md 3.7.3, 3.13.7).
    var shownPins: ShownPins?
    var preparedTabs: PreparedConversationTabs?
    /// Only the selected tab may consume input while the previous one is still painted.
    weak var incomingTab: ReturningComposer?
    /// Keep one alternate for a trip to another room and back. Its queries collect
    /// invalidations but neither scan history nor request older pages while away.
    var previousTabs: PreparedConversationTabs?
    var preparedThreadOpenings: [PreparedTimelineOpening] = []
    var threadOpeningPreparation: ModelTask?
    /// The bell's choice the server has not answered yet, with its conversation: the bell's menu checks it and says it
    /// is being saved until the answer (C-392).
    var pendingNotificationLevel: (room: RoomId, level: DetailsNotificationLevel)?
    /// The pictures the conversation header draws.
    let headerImages = HeaderAvatarImages()
    /// Slack's peek card beside a rail tab that is not the shown page.
    let railPeek = RailPeek()
    /// The page of a store that cannot open, while it is up ([S31]).
    package private(set) var storePage: FullPageStateView?
    /// Replaces the conversation body while a store error takes over the card.
    private lazy var storePageSlot = ContentStateView.BlockingSlot(view: pane.view, body: pane.body)
    /// The account the store page stands for, while it is up for a known account: the account tile shows it and the
    /// account menu checks it (3.3.5, 3.19).
    package private(set) var storePageAccount: AccountKey?
    /// Whether the store page collapsed the list pane, which showing an account expands again.
    private var storePageCollapsedTheList = false
    /// The store page's following of the display options, while it is up: Increase Contrast turned on or off gives the
    /// page that contrast's colours.
    private var storePageOptions: DisplayOptionsRegistration?
    /// The account Fabric says it is opening while another process holds its store (`showStoreBusy(of:)`).
    private var storeBusyAccount: AccountKey?
    /// The tries of the store the window waits for (`awaitStore(of:now:)`).
    private var storeRetry: ModelTask?
    /// Applies changes to the typing line's motion and the sidebar's contrast.
    private var windowDisplayOptions: DisplayOptionsRegistration?
    /// The account the window showed when it left (`forget(_:)`), until the window shows another account or the
    /// sign-in: the composition moves on from it to the next account in the menu's order (3.19).
    package private(set) var departedShownAccount: AccountKey?
    /// The sign-in, while no account is shown: Slack's sign-in page over the window's whole content (3.22).
    package private(set) var signInPage: NSViewController?
    /// Keeps the shell's views under the sign-in page while it is up (the rail, the split view, and a docked call bar
    /// or search's suggestions added meanwhile) in a hidden holder, so nothing draws over the page and neither VoiceOver
    /// nor the key-view loop reaches what it hides; when it goes, each view is back as its owner left it.
    private lazy var signInCover = FieldCover(field: shell.field)
    /// The timeline's text layout, restyled by the text size commands.
    package let textLayout: TimelineTextLayout
    /// The rooms the window showed in each account, for Go › Back and Forward: history is kept per account, and
    /// switching accounts adds no entry (3.3.2, 3.19).
    package internal(set) var histories: [AccountKey: NavigationHistory] = [:]
    /// How each conversation the window showed was listed then, for the History card.
    var recentItems: [RoomId: RoomListItem] = [:]
    /// The DMs page's names of the group conversations the window showed, which the History card writes as Slack does.
    var recentGroupTitles: [RoomId: String] = [:]
    /// The history entry a Go › Back or Forward step is showing, whose own visit adds nothing.
    var stepping: HistoryEntry?
    /// The history entry of another conversation's tab a Back or Forward step is showing: its tab is selected once the
    /// header shows that conversation (`selectArrivalTab()`).
    var arrivalTab: HistoryEntry?
    /// The question a link asked and that still shows (look it up, which account, start a chat): a newer link takes it
    /// down, so one link is asked about at a time.
    var linkQuestion: ShownPrompt?
    /// The notice of a link from outside Fabric that opened nothing, while it shows: a newer link takes it down.
    var refusalNotice: ShownPrompt?
    package internal(set) var history: NavigationHistory {
        get {
            session.flatMap { histories[$0.surface.key] } ?? NavigationHistory()
        }
        set {
            if let key = session?.surface.key {
                histories[key] = newValue
            }
        }
    }
    /// The form sheet shown, if any.
    package internal(set) var form: PresentedForm?
    /// An operation's password sheet waiting for the form shown, which holds what the person typed, to close (S-B1).
    package internal(set) var heldStage: HeldStage?
    /// The New Message pane over the conversation card, while it shows (3.17.1).
    package internal(set) var newMessage: NewMessagePresence?
    /// The room directory or preview mounted in the conversation card.
    var roomBrowser: RoomBrowserPresence?
    /// The View Source windows opened.
    package internal(set) var sources: [SourceWindowController] = []
    /// The quit question's model while it asks.
    package internal(set) var quitSheet: QuitSheetModel?
    /// The quit alert while it asks (DESIGN.md 3.30.4).
    package internal(set) var quitAlert: QuitAlert?
    /// The drafts of every composer of the window, held in memory until the file has them, made over the first store the
    /// window's sessions are given (`DraftKeeper`).
    package internal(set) var draftKeeper: DraftKeeper?
    /// The verification sheet shown, if any.
    package internal(set) var verificationSheet = VerificationSheetPresence.none
    /// The window or sheet the verification sheet is on, while one shows.
    var verificationParent: NSWindow?
    /// What the verification sheet's own close does (its Cancel and close ×), while one shows: it ends the sheet and
    /// cancels its flow at the other device while the flow is open. A quit closes the sheet through it.
    var verificationClose: (@MainActor () -> Void)?
    /// The timeline's image interest, sent to the shown account's media repository.
    package let mediaInterest = WindowMediaInterest()
    /// The inline pictures and custom emotes of the timeline's text, sent to the shown account's media repository.
    package let inlineImages = WindowInlineImages()
    /// The people's pictures the conversation and the thread card show, sent to the shown account's avatars (C28).
    package let peoplePhotos = WindowPeoplePhotos()
    /// The link previews of the conversation and the thread card, asked of the shown account's media repository.
    package let linkPreviewSource: WindowLinkPreviews
    /// Settings › Messages & Media › Link previews, as the window's timelines read them.
    package let linkPreviewSettings: LinkPreviewSettingsSource
    /// The link previews the person hid, kept in the window preferences.
    package let hiddenLinkPreviews: HiddenLinkPreviews
    /// The reactions the hover bars of the conversation and the thread card and the reaction picker offer first: the
    /// shown account's `m.recent_emoji`, then Slack's one-click defaults (DESIGN.md C50, C51).
    package let recentReactions = RecentReactions()
    /// The follower of the shown account's `m.recent_emoji`, which fills `recentReactions`.
    package private(set) var recentEmoji: AccountRecentEmoji?
    /// Whether the launch's first frame is drawn: the recent emoji and the unreadable rows' remedies are read only after
    /// it, so their reads never delay the launch (ES 1.9, ES-B1's fixed list of statements before the first frame).
    private(set) var launchFrameShown = false
    /// Whether the window was made and placed but waits for the launch's end to be ordered in (B54).
    package private(set) var orderInWaitsForLaunchEnd = false
    /// The automatic download limit the timeline and the galleries fetch under (Settings › Media).
    package let downloadLimit: AutomaticDownloadLimit
    package private(set) var session: AccountSession? {
        didSet {
            if session !== oldValue {
                if oldValue != nil { toasts.dismiss() }
                accountPresentationRevision &+= 1
            }
        }
    }
    /// The revision of the account presentation, including switches away and back to the same session.
    package private(set) var accountPresentationRevision: UInt64 = 0
    /// The Export Logs sheet while it is presented.
    package private(set) var exportSheet: ExportLogsSheet?
    /// The Settings window, once opened.
    package internal(set) var settings: SettingsWindowController?
    var softwareUpdates: UpdateCoordinator?
    /// The settings model the Settings window shows, its chosen row and tabs kept in the window's preferences.
    package let settingsModel: SettingsModel
    /// First run of the account this window just signed in (`FirstRunCoordinator`), while it runs.
    package var firstRun: FirstRunCoordinator?
    /// The process's parts Settings and the banners act through, once the composition opened the process; Settings asked
    /// for before then opens now.
    package var processParts: WindowProcessParts? {
        didSet {
            guard processParts != nil, settingsPending else {
                return
            }
            settingsPending = false
            showSettingsWindow(on: settingsModel.pane)
        }
    }
    /// Whether Settings was asked for before the process was open.
    var settingsPending = false
    /// The sessions the composition opened, for the panes that cover every opened account (the media caches).
    package var openedSessions: () -> [AccountSession] = { [] }
    /// A media cache over the folder of each account signed in on this Mac whose session is not open, so Clear Media
    /// Cache… clears, and Settings measures, what is on this Mac (fourth audit S-C7).
    var unopenedMediaCaches: () async -> [DiskMediaCache] = { [] }
    /// The users of every account signed in on this Mac (the registry's ownable accounts), opened or not, which the
    /// search field's placeholder reads (3.6.1): one entry per account, so two accounts of one user count twice; nil
    /// while the registry cannot be read.
    package var signedInUsers: () async -> [UserId]? = { [] }
    /// Where the window is, as the ring mirror's placement reads it (DESIGN.md 3.25.3): the window's own state unless a
    /// test stands in for the window server, which an off-screen window never reaches.
    package var presence: () -> MainWindowPresence = { .unknown }
    /// Opens the session of another account for a navigation, or says why there is none.
    package var openAccount: (AccountKey) async -> AccountOpening = { _ in .unreadable }
    /// Told when the window is about to show an account's session: the composition no longer waits for the accounts to
    /// read. Opening a session, or refusing one, changes nothing.
    package var accountShown: (AccountKey) -> Void = { _ in }
    /// Opens the text of a link to a message, a conversation or a person that came in through the window (File › Open
    /// Link…, the search field's "Go to message"): the composition hands it to the activation queue's `open(urls:)`,
    /// the call `application(_:open:)` makes for a `matrix:` URI from another app, so it lands the same way. Nothing by
    /// default (tests that do not open links).
    package var openLink: (String) async -> Void = { _ in }
    /// Window-tracking and input monitors of the attention publisher.
    private var attentionTracker: WindowAttentionTracker?
    /// The local input monitor, made when the window is first presented.
    private var input: InputActivityMonitor?
    /// The conversation shown when the window last followed it: another one closes an open menu card.
    var menuCardRoom: RoomId?
    /// The conversation the app showed by itself at launch (the one last open on this Mac), until the person scrolls,
    /// clicks or types in the conversation card, or goes anywhere: it is shown but counts as not yet seen
    /// (`AttentionPublisher.showsUnchosenConversation`).
    var unchosenRoom: RoomId? {
        didSet {
            publisher.showsUnchosenConversation = unchosenRoom != nil
        }
    }
    /// Follows the window's appearance, so the transcript's baked ink follows light and dark.
    private var appearanceObservation: NSKeyValueObservation?
    /// What the window gives the media viewer showing now (DESIGN.md C71), kept while it shows.
    var mediaViewerSource: WindowMediaViewerSource?
    /// Navigations waiting for another account's session, and the work the window's commands start: tasks of the
    /// process's activity (`parts.time`), so on a manual clock the work a test's command starts is part of what the
    /// clock's rest waits for, wherever the command was given.
    let tasks: ModelTasks
    /// The themes of this Mac and the one every open window draws with (DESIGN.md 2.7.6).
    package private(set) lazy var themes = makeThemes()

    /// The window's themes: every window of the app follows them, Import Theme… and Export… ask on Settings.
    private func makeThemes() -> AppThemes {
        let chooser = parts.chooser
        return AppThemes(
            windows: { NSApplication.shared.windows }, chooser: { chooser }, host: { [weak self] in self?.settings?.window }, tasks: tasks,
            running: parts.runningTheme,
            copyText: { [weak self] text in
                guard let pasteboard = self?.pane.pasteboard else {
                    return
                }
                pasteboard.clearContents()
                pasteboard.setString(text, forType: .string)
            })
    }
    /// The secrets the window put on its pasteboard, each taken off after its time or when Fabric quits.
    package let secretCopies = SecretCopies()
    /// A thread waiting for its root before it replaces the right card.
    var threadCardOpening: ThreadCardOpening?
    /// The editor that had focus when the thread opened. Never follows the room across editor replacements.
    weak var interruptedRoomEditor: ComposerTextView?
    /// The number of the person's latest navigation (`startNavigation()`): a navigation that waits (another account's
    /// session to open, an event's place in its thread to be read) lands only while it is still the latest, so the
    /// window never jumps back to an older destination after the person moved on.
    private(set) var navigationTicket = 0
    /// The skeletons standing in for the panes while another account opens (C-134), and the wait before they show.
    var accountSwitchCover: AccountSwitchCover?
    /// The loading delay before `accountSwitchCover` shows.
    var accountSwitchCoverDelay: ModelTask?
    /// The questions shown about one conversation, closed when the window shows another (`ask(about:of:_:answer:)`).
    var conversationPrompts: [ConversationPrompt] = []
    /// Each signed-in account's UI scope (`AccountUIScope`, DESIGN.md 3.19): its session's, and the one Settings acts
    /// through for an account whose session is not open. Departure tears it down.
    package let scopes: AccountScopes
    /// The composer's moderation commands, recorded in the order they were typed; tests read whether any is still
    /// running.
    package let moderations = OrderedJobs()
    /// The window's confirmations are announced through the
    /// window's poster and gone after `ToastView.onScreen` on the window's clock (`parts.time`).
    package private(set) lazy var toasts = ToastPresenter(
        host: pane.body, schedule: Self.toastSchedule(on: tasks, time: parts.time), announce: Self.toastAnnouncer(parts.poster, screenReader: parts.screenReader, from: pane.body))
    /// Counts for tests and diagnostics.
    package internal(set) var statistics = MainWindowStatistics()
    /// The sticker picker open from a composer of the window (DESIGN.md C57), until it closes.
    package internal(set) var stickerPicker: StickerPickerController?
    /// The names the timeline's pills show (`TimelineMentionNames`), taught by the conversations and the room list shown.
    package let mentionNames = TimelineMentionNames()
    /// Where a click on a person landed in the window's content when a row asks for their profile, in place of the event
    /// being handled: nil reads that event (the app); a test gives the point its click would have.
    package var personClick: (@MainActor () -> CGPoint?)?
    /// The unsent messages whose Send as File runs now (DESIGN 3.12.3), by transaction ID (random per item, so unique
    /// across accounts): another Send as File of one is ignored until it ended, when the stored state answers instead.
    var sendingAsFile: Set<TransactionId> = []
    /// Drops the unsent message a file replaced (Send as File): the account's `discardOutgoing`. Tests make it fail, as
    /// an inbox that cannot be written would.
    package var dropReplacedMessage: @MainActor (AccountSession, TransactionId, RoomId) async throws -> Void = { session, transaction, room in
        try await session.actions.discardOutgoing(transaction, in: room)
    }
    /// Runs once New Message looked up the conversation with the people in "To:" and before the answer shows
    /// (`showConversation(with:in:)`); nothing in the app. Tests hold a lookup here, as a slow store would, and let a later
    /// one land first.
    package var newMessageLookup: @MainActor ([UserId]) async -> Void = { _ in }
    /// Runs once a profile card's person was read and before the card shows (`showProfileCard`); nothing in the app. Tests
    /// hold the read here, as a slow store would, and let a later card's read land first.
    package var profileCardRead: @MainActor (UserId) async -> Void = { _ in }
    /// Runs once Location read a position for `room` and before the window shows it (`shareLocation(from:)`); nothing in the
    /// app. Tests hold it here, as macOS's first permission prompt or a slow fix would, and move the window meanwhile.
    package var positionRead: @MainActor (RoomId) async -> Void = { _ in }
    /// Reads the stored JSON View Source shows: the account's `source(of:)`. Tests hold it, as a slow store would, so the
    /// account can leave while it reads.
    package var sourceRead: @MainActor (RoomActions, EventId) async -> EventSourceReading = { actions, event in
        await actions.source(of: event)
    }
    /// Prepares the re-authentication sheet's model of an account: its registry row, device keys and homeserver read
    /// (`prepareReauthentication`). Tests hold it, so the account can leave while it is prepared.
    package var reauthenticationPreparation: @MainActor (AccountSurface, ReauthenticationParts) async -> ReauthenticationPreparation = { surface, parts in
        await MainWindowController.prepareReauthentication(of: surface, with: parts)
    }

    /// The window shell over `parts`: appearance, background, autosaved frame, an empty sidebar and content.
    package init(parts: InterfaceParts) {
        self.parts = parts
        let taskActivity = parts.time.activity
        tasks = ModelTasks(taskActivity: taskActivity)
        scopes = AccountScopes(
            prompts: parts.prompts, presentation: parts.presentation, tasks: tasks, sheets: parts.sheets, screen: parts.screen)
        downloadLimit = AutomaticDownloadLimit(bytes: parts.preferences.automaticDownloadLimit)
        linkPreviewSettings = LinkPreviewSettingsSource(parts.preferences.linkPreviewSettings)
        hiddenLinkPreviews = HiddenLinkPreviews(store: parts.preferences)
        let echoClock = parts.echoClock
        linkPreviewSource = WindowLinkPreviews(support: LinkPreviewServerSupport(store: parts.preferences) { echoClock.now() })
        settingsModel = SettingsModel(memory: parts.preferences.settingsMemory)
        let window = ShellWindow(size: Self.initialSize, shortcuts: ShortcutDispatcher(bindings: parts.shortcutBindings))
        window.title = AppCopy.windowTitle
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // The Window menu's own Fabric item brings this window forward; AppKit's list of open windows would name it a
        // second time, as "Fabric" or as its conversation (N28M-22).
        window.isExcludedFromWindowsMenu = true
        let content = NSView(frame: NSRect(origin: .zero, size: Self.initialSize))
        window.contentView = content
        scheduler = FrameScheduler(source: parts.frames.makeSource(for: window))
        let forwarder = attention
        publisher = AttentionPublisher(scheduler: scheduler, clock: parts.clock, sink: forwarder, reading: parts.attention)
        let poster = parts.poster
        let focusCoordinator = focus
        let layout = TimelineTextLayout(
            heights: HeightCache(), prepared: PreparedTextCache(), names: mentionNames,
            style: .transcript(textSize: parts.preferences.textSize, appearance: StyleSheet.standard.appearance),
            alignmentDirection: content.userInterfaceLayoutDirection == .rightToLeft ? .rightToLeft : .leftToRight)
        textLayout = layout
        let media = mediaInterest
        let people = peoplePhotos
        let reactions = recentReactions
        reactions.oneClick = parts.preferences.showsOneClickReactions
        reactions.quick = parts.preferences.quickReactions
        let previewSource = linkPreviewSource
        let previewSettings = linkPreviewSettings
        let hiddenPreviews = hiddenLinkPreviews
        let frameScheduler = scheduler
        let attentionPublisher = publisher
        let pictures = inlineImages
        // Each timeline owns its viewport requests. Seen rows go to separate receipt slots.
        func makeTimeline(_ slot: TimelineSlot) -> TimelineViewController {
            let environment = TimelineEnvironment(
                scheduler: frameScheduler, textLayout: layout, publisher: attentionPublisher, clock: parts.clock,
                announcer: NewMessageAnnouncer(clock: parts.clock, screenReader: parts.screenReader, poster: poster), poster: poster,
                media: TimelineMediaInterest(source: media), inlineImages: TimelineInlineImages(source: pictures, scale: window.backingScaleFactor),
                locale: parts.locale, taskActivity: taskActivity, today: ClockTranscriptDay(clock: parts.echoClock),
                people: TimelinePeoplePhotos(source: people), reactions: reactions, options: parts.displayOptions, slot: slot,
                previews: TimelineLinkPreviews(source: previewSource, settings: previewSettings, hidden: hiddenPreviews, clock: parts.time.continuous, taskActivity: taskActivity),
                animationTime: parts.time)
            let controller = TimelineViewController(environment: environment)
            controller.showsMessageReceipts = parts.preferences.showsMessageReceipts
            return controller
        }
        timeline = makeTimeline(.conversation)
        timeline.typing = { event in focusCoordinator.forwardTyping(event) == .forwarded ? .handled : .notHandled }
        // One formatting bar choice for every box of the app's windows, the conversation's, the thread's and every edit's,
        // kept in the window preferences so it comes back after a relaunch.
        let formatting = parts.formatting
        pane = RoomPaneController(timeline: timeline, formatting: formatting)
        let panels = parts.panels
        pane.composerSurface.choose = { visual, window, chosen in panels.choose(.openFiles(visual: visual), on: window, chosen: chosen) }
        threadCard = ThreadCardController(timeline: makeTimeline(.thread), formatting: formatting)
        threadCard.composerSurface.choose = pane.composerSurface.choose
        conversationCard = ConversationCardController(pane: pane)
        sideCard = SideCardController(body: inspector)
        shell = ShellRootController(list: sidebar, conversation: conversationCard, right: sideCard, options: parts.displayOptions)
        let preferences = parts.preferences
        shell.split.preferredRightCardWidth = preferences.rightCardWidth
        shell.split.rightCardWidthChanged = { preferences.rightCardWidth = $0 }
        let threadHeader = threadCard.header
        lockedSlots = LockedAccountSlots(sidebar: LockedAccountHost(view: sidebar.view, body: sidebar.body), pane: LockedAccountHost(view: pane.view, body: pane.body))
        searchField = SearchFieldController(field: toolbar.searchField, taskActivity: taskActivity)
        super.init(window: window)
        inspector.contentChanged = { [weak self] content in
            self?.shell.rightCardDocks = content == .shortcuts
            self?.threadsTab?.showPanel(content)
        }
        shell.split.rightCardStackChanged = { [weak self] stacked in
            threadHeader.stacked = stacked
            guard !stacked, let self, let directory = directoryPage, details.panel != nil else { return }
            tasks.onNextTurn { [weak self, weak directory] in
                guard let self, self.directoryPage === directory, self.details.panel != nil,
                      self.split.isRightCardShown, !self.split.rightCardStacked else { return }
                directory?.resumeBesideProfile()
            }
        }
        // Slack's menus close when the right pane changes.
        inspector.contentWillChange = { [weak window] in MenuCard.showing(in: window)?.close(.cancelled) }
        attention.onPublication = { [weak self] facts in self?.acknowledgeActivitySource(in: facts) }
        settingsModel.showMainWindow = { [weak self] in
            self?.bringForward()
        }
        pane.hostWindow = window
        timeline.offerLatest = { [weak self] earlier, count in self?.header.offerLatest(onEarlierPage: earlier, newMessages: count) }
        header.onLatest = { [weak self] in self?.timeline.jumpToLatestRows(nil) }
        timeline.conversationHeader = header
        header.onUnread = { [weak self] in self?.timeline.jumpToNewLine(nil) }
        header.onMention = { [weak self] in self?.timeline.jumpToMention(nil) }
        timeline.willJumpToLatest = { [weak self] key in self?.keepSearchLanding(beforeLeaving: key) }
        timeline.onDatePillJump = { [weak self] jump, model in
            self?.handleDatePillJump(jump, in: model)
        }
        timeline.onIntroSetup = { [weak self] action, model in
            guard let self, let session = self.session, self.timeline.model === model,
                session.shownRoom == model.key.room, case .joined = self.conversation
            else { return }
            switch action {
            case .invite: self.presentInvite(to: model.key.room)
            case .topic: self.presentTopic(for: model, in: session)
            }
        }
        pane.accountUI = { [weak self] in self?.session?.ui }
        threadCard.hostWindow = window
        window.toolbar = toolbar.toolbar
        window.toolbarContent = toolbar.band
        toolbar.window = window
        shouldCascadeWindows = false
        // Restore the empty window first. Resizing an attached split lays out every pane at
        // the default width, then repeats the work for the person's saved display and size.
        if let size = parts.windowSize, size != content.frame.size { window.setContentSize(size) }
        if case .onScreen = parts.presentation, !parts.screen.isRequested {
            MainWindowPlacement.restore(window)
        }
        parts.screen.place(window)
        // AppKit adopts the root view's frame when the controller is installed.
        shell.field.frame.size = content.frame.size
        window.contentViewController = shell
        installLinkDrop(on: window)
        connectHistoryButton()
        header.options = parts.displayOptions
        conversationCard.slots.fill(.header, with: ViewSlotController(content: header))
        timeline.firstRowsShown = { [weak self] in
            self?.liftPaneCurtainIfReady()
            self?.session?.prepareNearbyConversations()
            self?.prepareConversationTabs()
            self?.keepPreparedActivityPageAttached()
        }
        timeline.visibleThreadsChanged = { [weak self] roots in
            self?.prepareVisibleThreads(roots)
        }
        timeline.firstScreenChanged = { [weak self] in
            self?.liftPaneCurtainIfReady()
        }
        let recording = parts.recording
        timeline.messageRowsChanged = { room, messages in
            recording.record(.transcriptRows(room: room, messages: messages, .now()))
        }
        sideCard.header.onClose = { [weak self] in
            self?.closeRightCard()
        }
        router.handler = self
        window.delegate = router
        router.closing = { [weak self, weak window] in
            self?.closeRoomBrowser()
            self?.firstRun?.finished()
            if let window {
                var dialog = window.attachedSheet
                while let current = dialog {
                    if (current as? SheetWindow)?.centeredSize != nil {
                        SheetsAtQuit.end(sheetsOf: window)
                        break
                    }
                    dialog = current.attachedSheet
                }
            }
            self?.releaseTyping()
            // The ring mirrors leave the closing window for the screen's corner (3.25.3).
            self?.placeRingMirrors(at: .screen)
        }
        router.moved = { [weak self] in
            self?.placeRingMirrors()
        }
        let sheets = parts.sheets
        window.holdsSheet = { [weak window] in
            window.map { sheets.holder(of: $0).attachedSheet != nil } ?? false
        }
        router.windowUnderSheet = { [weak window] in
            window?.isUnderSheet ?? false
        }
        router.sheetOwnActions = { [weak self] in
            self?.actionsOfTheAttachedSheet ?? []
        }
        menuBar.facts = self
        menuBar.fillTags = { [weak self] menu in
            self?.fillShownTags(menu)
        }
        focus.register(toolbar.searchField, as: .searchField, in: window)
        searchField.band = toolbar.band
        searchField.attach(to: window, host: shell.field)
        header.onClose = { [weak self] in self?.closeBesideCard() }
        // The band's search starts at the conversation's leading edge while the list pane takes Slack's share of the
        // window, and stays where it was once the person has set the pane's width, as it stays while the pane is hidden.
        shell.windowWidthChanged = { [weak self] width in
            guard let self else { return }
            toolbar.band.windowWidth = width
            if split.listFollowsWindow {
                toolbar.band.contentLeading = FabricMetric.railWidth + MainSplitViewController.listWidth(forWindowWidth: width)
            }
        }
        // The one hook of the split view's layout the results card follows; each account's presenter is reached through
        // `search`, so switching accounts adds nothing to the hook.
        let placeCards = split.layoutChanged
        split.layoutChanged = { [weak self] in
            self?.search?.presenter.followLayout()
            placeCards()
        }
        let typingFocus = focus
        window.keyboardInputBegan = { [weak self] in
            guard let self else { return }
            timeline.pauseReadingHover()
            threadCard.timeline.pauseReadingHover()
            session?.list.hover.recompute()
            filesTab?.hover.recompute()
            session?.activityPage?.pauseReadingHover()
        }
        window.typing = { [weak self] event in
            if self?.keyboardList?.takeTyping(event) == true { return .handled }
            guard self?.roomBrowser == nil else { return .notHandled }
            // The thread's table owns its selection keys and routes typing
            // to its own reply box. Don't intercept them for the parent room.
            if let self, case .thread = inspector.content, focusedRegion == .rightCard {
                if self.window?.firstResponder === threadCard.timeline.table || event.characters == " " { return .notHandled }
                return threadCard.forwardTyping(event) == .handled ? .handled : .notHandled
            }
            // A conversation preview can reuse the original room's composer.
            // Typing in results should never depend on which room it is.
            if let self, let search, search.isOpen {
                guard self.window?.firstResponder === search.page.document, event.characters != " " else { return .notHandled }
                searchField.replaceQuery(startingWith: event)
                return .handled
            }
            if let self, let list = unreadsList, self.window?.firstResponder === list.keyboardTarget,
               let editor = list.interruptedEditor {
                guard resumeFromUnreads(editor) else { return .notHandled }
                TypingForward.deliver(event, to: editor, in: self.window)
                return .handled
            }
            let intent: ReturningComposer.Intent
            if let self, let inbox = activityInbox, inbox.ownsKeyboardFocus {
                guard activitySourceShown, inbox.activityFeed.canTypeInDetail else { return .notHandled }
                // A space can be the first character added to a visible reply.
                // Shift-Space still extends a selection in the feed.
                if event.characters == " ", event.modifierFlags.contains(.shift) { return .notHandled }
                if case .thread = inspector.content {
                    return threadCard.forwardTyping(event) == .handled ? .handled : .notHandled
                }
                intent = .answer
            } else {
                // Let the focused control use Space first (e.g. preview selected media).
                guard event.characters != " " else { return .notHandled }
                intent = .resume
            }
            self?.session?.finishOpeningForTyping()
            // Without a conversation there is no one to address. Type to
            // narrow the focused list, using its ordinary native field editor.
            if let self, let window = self.window, let session = self.session, session.shownRoom == nil,
               window.firstResponder === session.list.table, !session.list.findField.isHiddenOrHasHiddenAncestor,
               window.makeFirstResponder(session.list.findField), let editor = session.list.findField.currentEditor() {
                editor.keyDown(with: event)
                return .handled
            }
            return typingFocus.forwardTyping(event, intent: intent) == .forwarded ? .handled : .notHandled
        }
        registerComposerShortcuts(in: window)
        window.keyEquivalents = { [weak self] event in
            guard let self else {
                return .notHandled
            }
            if self.answerUndoSend(event) == .handled { return .handled }
            return self.answerHiddenKey(event)
        }
        // Escape clears a directory search before leaving. Threads and Drafts & sent are destinations and stay.
        window.paneEscape = { [weak self] in
            guard let self, directoryPage != nil || roomBrowser?.page.isDestination != true else { return false }
            // A compact profile can leave the window itself focused, even
            // after the results reappear beside it on resize.
            if let search, search.isOpen, search.page.selectedPerson != nil,
                search.presenter.item.isCollapsed || self.window?.firstResponder === self.window,
                details.panel?.pages.isEmpty == true, split.isRightCardShown, !searchField.focused {
                closeRightCard()
                return true
            }
            if directoryPage != nil, details.panel != nil, split.isRightCardShown {
                closeRightCard()
                return true
            }
            if directoryPage?.leavePeopleResults() == true { return true }
            if directoryPage?.clearSearch() == true { return true }
            return leaveRoomBrowserPage()
        }
        installNavigationShortcuts(on: window)
        window.keyViewRegions = { [weak self] in
            self?.keyViewRegions() ?? []
        }
        installSearchShortcuts(in: window.shortcuts)
        installCallShortcuts(in: window.shortcuts)
        configureShell()
        registerMessageShortcuts(in: window)
        router.fullScreenChanged = { [weak self] fullScreen in
            guard let self else { return }
            shell.isFullScreen = fullScreen
            toolbar.useFullScreenField(fullScreen ? shell.field : nil)
        }
        followMenus()
        appearanceObservation = window.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                let dark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                self?.followAppearance(dark ? .dark : .light)
                self?.windowHealth.refreshSidebarPalette()
            }
        }
        refreshShell()
        showLoadingSidebar()
        pane.showStatus(AppCopy.noRoomSelected)
        pane.navigate = { [weak self] resolution in
            self?.open(resolution)
        }
        pane.openLink = { [weak self] link in
            self?.openMessageLink(link)
        }
        pane.openExternal = { [weak self] url in
            self?.openExternal(url)
        }
        pane.showPerson = { [weak self] user, timeline in
            self?.statistics.navigations += 1
            self?.showProfile(user, of: timeline.account, click: nil, in: timeline.room)
        }
        pane.react = { [weak self] event, timeline in
            self?.react(to: event, in: timeline)
        }
        pane.interaction = { [weak self] interaction, item, timeline, anchor in
            self?.interact(interaction, on: item, in: timeline, anchor: anchor)
        }
        pane.openThread = { [weak self] root, timeline in
            self?.openThread(root, in: timeline)
        }
        configureThreadCard()
        configureTabs()
        pane.delete = { [weak self] event, timeline in
            self?.deleteEvent(event, in: timeline)
        }
        pane.endPoll = { [weak self] event, timeline in
            self?.endPoll(event, in: timeline)
        }
        pane.forward = { [weak self] event, timeline in
            self?.forwardEvent(event, in: timeline)
        }
        let typingLine = pane.composerSurface.typingLine
        typingLine.options = shell.options.options
        windowDisplayOptions = shell.options.observe { [weak self, weak typingLine] options in
            typingLine?.options = options
            self?.followSidebarPalette()
            self?.refreshActivityStyle()
        }
        pane.editPins = { [weak self] event, choice, timeline in
            self?.editPins(event, choice, in: timeline)
        }
        pane.markConversationRead = { [weak self] timeline in
            self?.markConversationRead(timeline)
        }
        pane.showSource = { [weak self] event, timeline in
            self?.showSource(of: event, in: timeline)
        }
        pane.reportEvent = { [weak self] event, timeline in
            self?.presentReport(.event(timeline.room, event))
        }
        pane.markUnreadFrom = { [weak self] event, timeline in
            self?.markConversationUnread(from: event, timeline)
        }
        pane.repliesNotificationItem = { [weak self] root, timeline in
            await self?.repliesNotificationItem(root: root, in: timeline)
        }
        pane.retryOutgoing = { [weak self] transaction, timeline in
            self?.retryOutgoing(transaction, in: timeline)
        }
        pane.sendUnencrypted = { [weak self] transaction, timeline in
            self?.sendUnencrypted(transaction, in: timeline)
        }
        pane.retryHeldAct = { [weak self] intent, timeline in
            self?.heldAct(intent, in: timeline, .tryAgain)
        }
        pane.dropHeldAct = { [weak self] intent, timeline in
            self?.heldAct(intent, in: timeline, .drop)
        }
        pane.discardOutgoing = { [weak self] transaction, timeline in
            self?.discardOutgoing(transaction, in: timeline)
        }
        pane.openMedia = { [weak self] item, timeline in
            self?.openMedia(item, in: timeline)
        }
        pane.saveMedia = { [weak self] item, timeline in
            self?.saveMedia(item, in: timeline)
        }
        pane.sendFiles = { [weak self] files, room, placement, account, unrecorded, finished in
            guard let self else {
                files.forEach { unrecorded($0.transaction) }
                finished()
                return
            }
            self.sendFiles(files, in: room, placement: placement, for: account, finished: finished, unrecorded: unrecorded)
        }
        for composerSurface in [pane.composerSurface, threadCard.composerSurface] {
            composerSurface.openDrafts = { [weak self] in self?.presentDraftsPage() }
            composerSurface.attachmentLimit = { [weak self] in self?.session?.surface.media.uploadLimit }
            composerSurface.attachmentLimitReason = { limit in AppCopy.fileNotSent(.tooLarge(limit: limit)) }
            composerSurface.chooseSticker = { [weak self] composer, anchor in
                self?.chooseSticker(for: composer, from: anchor)
            }
        }
        pane.composerSurface.resumeReply = { [weak self] key in
            guard let self, session?.surface.key == key.account, session?.shownRoom == key.room,
                case .thread(let root) = key.thread, let room = pane.composer?.draftKey,
                room.account == key.account, room.room == key.room, room.thread == .main else { return }
            _ = startNavigation()
            openThread(root, in: room)
        }
        pane.composerSurface.shareLocation = { [weak self] composer in
            self?.shareLocation(from: composer)
        }
        pane.composerSurface.sendPoll = { [weak self] composer, poll in
            self?.startPoll(poll, from: composer)
        }
        threadCard.composerSurface.sendPoll = { [weak self] composer, poll in
            self?.startPoll(poll, from: composer)
        }
        pane.threadCardTimeline = { [weak self] composer in
            guard let self else { return nil }
            if composer === self.threadCard.composer { return self.threadCard.composerTimeline }
            for case let list? in [self.threadsTab, self.threadsPage?.threads] where composer === list.replyComposer {
                return list.liveReply?.model
            }
            return nil
        }
        for transcript in [timeline, threadCard.timeline] {
            transcript.requestServerSupport = { [weak self] key in
                guard let self, let session = self.session, session.surface.key == key.account else { return }
                restrictionAlerts.readSupportForResourceLimit(in: session)
            }
        }
        pane.contactServerSupport = { [weak self] key in
            guard let self, let session = self.session, session.surface.key == key.account, restrictionAlerts.offersSupport(for: key.account) else { return }
            let restriction: AccountRestriction? =
                if case .restricted(let kind, _) = session.health.restriction { kind } else { nil }
            restrictionAlerts.showSupport(for: session, restriction: restriction)
        }
        pane.sendAsFile = { [weak self] file, placement, transaction, timeline in
            self?.sendAsFile(file, placement: placement, replacing: transaction, in: timeline)
        }
        pane.chooseSmallerFile = { [weak self] key in
            guard let self else { return }
            if threadCard.composerTimeline?.key == key {
                threadCard.composerSurface.chooseAttachments()
            } else if pane.timeline.model?.key == key {
                pane.composerSurface.chooseAttachments()
            }
        }
        pane.reviewDevices = { [weak self] transaction, people, timeline in
            self?.reviewHeldDevices(of: transaction, holding: people, in: timeline)
        }
        pane.reviewChangedIdentities = { [weak self] timeline in
            self?.reviewChangedIdentities(in: timeline)
        }
        pane.conversations = parts.conversations
        pane.showUnverifiedPeople = { [weak self] people in
            self?.showMembers(withUnverifiedDevices: people)
        }
        pane.sendAnyway = { [weak self] transaction, people, timeline in
            self?.sendHeldAnyway(transaction, accepting: people, in: timeline)
        }
        pane.slashCommand = { [weak self] action, room in
            self?.performSlashCommand(action, in: room)
        }
        pane.needsFullAccount = { [weak self] action in
            self?.explainNeedsFullAccount(action)
        }
        pane.openEncryptionSettings = { [weak self] in
            self?.openSettings(.privacyAndSecurity, focus: .thisMac)
        }
        pane.openUnreadableFix = { [weak self] action in
            self?.openUnreadableFix(action)
        }
        pane.messageLinkCopied = { [weak self] in self?.showToast(.messageLinkCopied) }
        pane.permalinkServers = { [weak self] room in
            guard let links = self?.session?.surface.links else {
                return []
            }
            return await links.permalinkServers(of: room)
        }
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Follows the tracking of every menu: a menu that begins tracking is registered with the scope of each account it
    /// may name (`menuBegan(_:)`), and one that ends is forgotten.
    private func followMenus() {
        menuObservations = [
            NotificationObservation(center: parts.menuTracking, duringPostOf: [NSMenu.didBeginTrackingNotification]) { [weak self] menu in
                if let menu = menu as? NSMenu {
                    self?.menuBegan(menu)
                }
            },
            NotificationObservation(center: parts.menuTracking, duringPostOf: [NSMenu.didEndTrackingNotification]) { [weak self] menu in
                if let menu = menu as? NSMenu {
                    self?.menuEnded(menu)
                }
            },
        ]
    }

    /// Puts the window on screen (unless the composition keeps windows off screen), placed first on the display the run
    /// asks for (`InterfaceParts.screen`), and starts tracking its attention. A window kept off screen is placed too (it
    /// was placed when it was made, and may have been moved since): its first responder still takes text, and what the
    /// system attaches to the window for it (the text input bubble beside the insertion point, a child window, a
    /// popover) opens where AppKit believes the window is; unplaced, that is the main display, which the person running
    /// the tests works on (2026-11-13).
    /// With `orderingIn` false the window is made and placed but ordered in only by `orderInAtLaunchEnd()`: a copy
    /// started for a suite run (B54) must not have a window on screen while AppKit is still launching it, because
    /// AppKit's end of launch (the window restore before `applicationDidFinishLaunching`) makes an app that already shows
    /// a window the front process, an accessory or not, whenever macOS has just seen real input. An Accessibility
    /// request that arrives during the launch brings a window ordered in earlier onto the screen at once (gate 104, run
    /// 7 of B54: the row's first request 38 ms before the launch's end, the copy in front 0.5 ms after it).
    package func present(orderingIn: Bool = true) {
        guard let window else {
            return
        }
        attentionTracker = WindowAttentionTracker(window: window) { [weak self] state in
            self?.publisher.windowChanged(state)
        }
        if input == nil {
            let publisher = publisher
            input = InputActivityMonitor { [weak self] event in
                publisher.recordInput()
                self?.personActed(event)
            }
        }
        input?.start()
        parts.screen.place(window)
        orderInWaitsForLaunchEnd = !orderingIn
        switch parts.presentation {
        case .onScreen:
            if orderingIn {
                window.makeKeyAndOrderFront(nil)
            }
        case .offscreen:
            window.layoutIfNeeded()
        }
        split.splitView.layoutSubtreeIfNeeded()
        split.splitView.setPosition(MainSplitViewController.listWidth(forWindowWidth: window.frame.width), ofDividerAt: 0)
    }

    /// Orders in the window `present(orderingIn: false)` left out, once AppKit has finished launching the app; nothing
    /// when it was ordered in already.
    package func orderInAtLaunchEnd() {
        guard orderInWaitsForLaunchEnd, let window else {
            return
        }
        orderInWaitsForLaunchEnd = false
        if case .onScreen = parts.presentation {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// The parts every account session of this window uses.
    package func services(drafts store: any DraftStoring, selection: SelectionStore, freshness: FreshnessBoard) -> SessionServices {
        let drafts = draftKeeper ?? DraftKeeper(store: store)
        draftKeeper = drafts
        return SessionServices(
            scheduler: scheduler, timeline: timeline, pane: pane, focus: focus, poster: parts.poster, screenReader: parts.screenReader, clock: parts.clock,
            locale: parts.locale, freshness: freshness, warm: WarmTimelines(), drafts: drafts, selection: selection, recording: parts.recording,
            downloadLimit: downloadLimit, presentation: parts.presentation, visited: { [weak self] entry, leaving in self?.visit(entry, leaving: leaving) },
            readingPlaces: { [weak self] in self?.readingPlaces() ?? LeftPlaces(main: nil) },
            scopes: scopes, shownSession: { [weak self] in self?.session }, conversations: parts.conversations, echoClock: parts.echoClock,
            typing: typingAnnouncer, attention: parts.attention, activityLinesOffered: parts.conversationActivityOffered,
            storedRowCap: parts.storedRowCap,
            activityOccurrences: { [weak self] composer, mode in self?.activityOccurrences(from: composer, in: mode) ?? [] },
            sidebarDisclosure: { [preferences = parts.preferences] in preferences.sidebarDisclosure(for: $0) },
            rejoinHeldRoom: { [weak self] room, session in self?.joinPreviewed(room, via: [], guests: false, in: session) },
            withdrawRoomRequest: { [weak self] room, session in self?.cancelRequest(room, in: session) },
            followDecline: { [weak self] room, session, announce in
                let navigation = self?.navigationTicket ?? 0
                return { [weak self, weak session] in
                    if let self, let session {
                        self.completeDeparture(from: room, in: session, navigation: navigation, toast: announce ? .invitationDeclined : nil)
                    }
                }
            },
            previewSuccessor: { [weak self] room, via, session in self?.presentRoomPreview(.room(room), via: via, in: session) },
            heldRoomListAction: { [weak self] action, room, session in
                guard let self else { return }
                let name = self.knownName(of: room, in: session) ?? L10n.roomTitleUnnamed()
                switch action {
                case .forget: self.confirmForget(room, named: name, in: session)
                case .removeFromList: self.confirmRemoveFromList(room, named: name, in: session)
                }
            })
    }

    /// Shows `session`'s account: its room list in the sidebar with the scope, view and filters it had, and the
    /// conversation it showed last (unless `restoring` is false, for a navigation that shows another one at once): at
    /// launch `initialRoom`, the conversation last open on this Mac; with none, no conversation until the person chooses
    /// one, never one picked for them, which would mark it read and could send a receipt (the lead's decision of
    /// 2026-11-23). Its history entry is already current, so returning to an account adds no entry (3.19); a search
    /// result the account showed beside its results is not restored, as it was never a visit.
    ///
    /// A session whose account left (its UI scope is dead, `AccountUIScope.isLive`) is refused: nothing of it is drawn
    /// (its room list, rail, search or health), the window stays as it is, and false is returned; a session handed back
    /// after a wait its account left during cannot reach the window.
    ///
    /// While first run is pending, the matching sign-in container still covers the readying account.
    @discardableResult
    package func show(
        session: AccountSession, restoring: Bool = true, initialRoom: RoomId? = nil, keepingSignIn inline: SignInContainer? = nil
    ) -> Bool {
        guard session.ui.isLive else {
            statistics.departedSessionsRefused += 1
            Log.ui.notice("a session whose account left was not shown")
            return false
        }
        leaveShownAccount(for: session)
        accountShown(session.surface.key)
        self.session = session
        departedShownAccount = nil
        dismissStorePage()
        // A window showing an account no longer waits for a store: the opening line went with the account shown.
        storeBusyAccount = nil
        storeRetry?.cancel()
        storeRetry = nil
        let keepsSetupVisible = signInPage != nil && (signInPage === inline || firstRun?.account == session.surface.key)
        if !keepsSetupVisible {
            dismissSignInPage()
            if case .hidden = toolbar.state {
                toolbar.apply(.shown)
            }
        }
        followCallCapability(of: session)
        session.list.heldStrip.onOpen = { [weak self, weak session] index in
            guard let self, let session, self.session === session, session.heldConversations.indices.contains(index) else {
                return
            }
            self.openHeldConversation(session.heldConversations[index], in: session)
        }
        session.list.heldStrip.onCreateNow = { [weak session] index in
            guard let session, session.heldConversations.indices.contains(index) else {
                return
            }
            let held = session.heldConversations[index]
            let actions = session.actions
            session.ui.spawn { _ in await actions.answerHeldAct(held.intent, .tryAgain) }
        }
        session.list.heldStrip.onDelete = { [weak session] index in
            guard let session, session.heldConversations.indices.contains(index) else {
                return
            }
            let held = session.heldConversations[index]
            let actions = session.actions
            session.ui.spawn { _ in await actions.answerHeldAct(held.intent, .drop) }
        }
        session.showUnreads = { [weak self] in
            self?.openAllUnreads()
        }
        session.replyDraftsChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else { return }
            searchField.driver.refreshDrafts()
            pane.composerSurface.draftCounts = session.draftCounts
            threadCard.composerSurface.draftCounts = session.draftCounts
            timeline.draftDestinations = Set(session.draftCounts.keys)
            for case let threads? in [threadsTab, threadsPage?.threads] {
                threads.replySurface.draftCounts = session.draftCounts
                threads.showReplyDrafts(session.replyDrafts)
            }
        }
        session.replyDraftsChanged()
        session.personNavigated = { [weak self] room in
            if let room, let draft = self?.newMessage, draft.expected == room, draft.list.selectionCovered {
                self?.closeNewMessage(restoring: false)
            }
            guard let self else { return }
            unchosenRoom = nil
            // A page covers Home's conversation. Keep the page in place
            // until the DMs list arrives. The covered room isn't a visit.
            if room == nil, self.session?.listView.tab == .directMessages, roomBrowser?.page.isDestination == true {
                _ = startNavigation(keepingRoomBrowser: true)
                focus.focus(.roomList)
                return
            }
            _ = startNavigation()
            // Picking the conversation underneath a page reveals the mounted timeline
            // without a new show(). It is still a visit and the editor is usable again.
            if let session = self.session, let shown = session.shownRoom, history.current?.page != nil,
                room == shown || room == nil {
                visit(HistoryEntry(account: session.surface.key, room: shown))
                if !(window?.firstResponder is NSView) { focus.roomOpened(shown, keepingListFocus: room == nil) }
                refreshNavigation()
            }
        }
        session.shownMediaElsewhere = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return []
            }
            return self.mediaEventsShown()
        }
        session.mediaDeleted = { [weak self, weak session] events in
            guard let self, let session, self.session === session else {
                return
            }
            self.removeDeletedMedia(events)
        }
        session.shownChanged = { [weak self, weak session] in
            guard let self, let session, self.session === session else {
                return
            }
            self.followShownConversation()
        }
        session.composing.isPreview = { [weak self, weak session] _ in
            guard let self, let session, self.session === session else {
                return false
            }
            return self.publisher.showsSearchPreview || self.roomBrowser != nil
        }
        session.calls.changed = { [weak self] in
            self?.refreshShell()
        }
        session.calls.surfacesChanged = { [weak self] in
            self?.refreshCallSurfaces()
        }
        mediaInterest.use(session.mediaInterest)
        inlineImages.use(session.inlineImages)
        linkPreviewSource.use(session.linkPreviews, for: session.surface.key)
        peoplePhotos.use(session.avatars)
        followRecentEmoji(of: session)
        session.sidebar.surfaceChanged = { [weak self] in self?.windowHealth.refreshSidebarPalette() }
        session.list.resumeDraft = { [weak self, weak session] room in
            guard let self, let session, self.session === session else { return }
            resumeSidebarDraft(in: room, session: session)
        }
        sidebar.show(session.sidebar)
        railPeek.close()
        session.list.spaceMenu = { [weak self] space in
            self?.spaceMenu(of: space)
        }
        session.list.accountMenu = { [weak self] in
            self?.accountMenu()
        }
        session.list.rowMenu = { [weak self] row in
            self?.sidebarMenu(for: row)
        }
        session.list.rowSwipes = { [weak self] row in
            self?.sidebarSwipes(for: row) ?? []
        }
        session.list.rowsMayMove = { [weak self] in
            self?.sidebarRowsMayMove() ?? false
        }
        session.list.onDrop = { [weak self] drop in
            self?.performDrop(drop)
        }
        session.list.links = Self.sidebarLinks
        session.list.revealMessages = { [weak self, weak session] room in
            guard let self, let session, self.session === session, session.shownRoom == room,
                offersConversationTabs, header.selectedTab != .messages else { return false }
            _ = startNavigation()
            chooseTab(.messages)
            pane.focusChosenTab()
            return true
        }
        session.list.openLink = { [weak self] link in
            self?.openSidebarLink(link)
        }
        showRail(of: session)
        configureSearch(for: session)
        clearInspector()
        if let window {
            focus.register(session.list.table, as: .roomList, in: window)
        }
        windowHealth.show(session)
        settings?.showAccounts()
        if restoring, let initialRoom {
            unchosenRoom = initialRoom
            session.show(initialRoom, anchor: session.openingAnchor(for: initialRoom), thread: .main)
            // The transcript can open before Home has its rows. Reveal the
            // existing selection when those rows arrive without visiting it again.
            if !session.list.displayed.contains(where: { $0.id == initialRoom }) {
                session.listModel.revealRoom(initialRoom)
            }
            session.list.revealJoinedRoom(initialRoom)
        } else if restoring, let room = session.shownRoom {
            // A search result shown beside the results is no visit (3.6.5): the account comes back to its history's
            // conversation, not to the old search's preview.
            if let committed = history.current?.room, committed != room {
                session.show(committed, anchor: .liveEnd, thread: .main)
            } else {
                session.show(room, anchor: .liveEnd, thread: session.shownThread ?? .main)
            }
        } else {
            session.showNoRoom()
        }
        presentVerifications(of: session)
        followUndecryptableRemedies(of: session)
        followShownConversation()
        prepareActivityFeed(for: session)
        return true
    }

    /// The window is about to show `next` (another account, or none) in place of the account it shows: the composers of
    /// the account it leaves go away, so a typing notification they announced is stopped at once (A94), not at the
    /// ledger's idle stop.
    private func leaveShownAccount(for next: AccountSession?) {
        (window as? ShellWindow)?.returningComposer = nil
        guard let leaving = session, leaving !== next else {
            return
        }
        dismissMessagePickers()
        // Capture the selection and viewport while the editor is still attached.
        if case .room(let room, _, let composer) = leaving.shown {
            composer.keepDraftNow()
            focus.unregister(.mainComposer(room))
            focus.unregister(.timeline(room))
        }
        if next != nil, leaving.ui.isLive, lockedSlots.state == .active,
           let files = filesTab?.model, files.account == leaving.surface.key,
           files.room == leaving.shownRoom, files.holdForReopening() {
            leaving.heldFiles = files
        }
        preparedTabs = nil
        previousTabs = nil
        discardPreparedThreads()
        if case .addAccount? = form?.kind {
            closeForm(presentingHeld: false)
        }
        closeRoomBrowser()
        leaveActivityInbox()
        pane.keepTabAttached(nil)
        leaving.activityPage?.pause()
        if firstRun?.account == leaving.surface.key {
            firstRun?.finished()
        }
        leaving.composing.releaseAll()
        shownFacts = nil
        headerImages.clear()
        stopRecentEmoji()
        closeViewer()
    }

    /// The launch's first frame is drawn (the composition says so once, as it starts the sessions' watching): the shown
    /// account's recent emoji and its unreadable rows' remedies are read and followed from now on, and every account
    /// shown later at once.
    package func launchFrameDrawn() {
        launchFrameShown = true
        if let session {
            session.prepareRailList(.directMessages)
            keepPreparedActivityPageAttached()
            followRecentEmoji(of: session)
            followUndecryptableRemedies(of: session)
        }
    }

    /// Follows the recent emoji of `session`'s account into `recentReactions`, unless the window already follows that
    /// account's or has not drawn the launch's first frame yet: the hover bars and the picker offer the account's own
    /// reactions first, never another account's.
    private func followRecentEmoji(of session: AccountSession) {
        guard launchFrameShown, recentEmoji?.account != session.surface.key else {
            return
        }
        stopRecentEmoji()
        let reactions = recentReactions
        let follower = AccountRecentEmoji(account: session.surface.key, readers: session.surface.readers, feed: session.surface.feed) { recent in
            reactions.recent = recent
        }
        recentEmoji = follower
        follower.start()
    }

    /// Stops following the shown account's recent emoji; until another account's are read the bars and the picker offer
    /// Slack's defaults alone.
    private func stopRecentEmoji() {
        recentEmoji?.stop()
        recentEmoji = nil
        recentReactions.recent = []
    }

    /// The window closed: every composer of every open account went away, so each account's announced typing is stopped,
    /// not only the shown account's.
    func releaseTyping() {
        var accounts = openedSessions()
        if let session, !accounts.contains(where: { $0 === session }) {
            accounts.append(session)
        }
        accounts.forEach { $0.composing.releaseAll() }
    }

    /// Shows the existing loading copy below the same compact placeholders that the account sidebar uses.
    private func showLoadingSidebar() {
        let loading = SidebarLoadingRows(listSize: .medium, label: AppCopy.loadingRooms, title: L10n.railHome(), earlyStatus: AppCopy.loadingRooms)
        let controller = NSViewController()
        controller.view = loading
        sidebar.show(controller)
        let clock = parts.clock
        let deadline = clock.now().advanced(by: MotionToken.loadingDelay.duration)
        tasks.spawn { [weak self, weak controller, weak loading] in
            guard (try? await clock.sleep(until: deadline)) != nil, let controller, self?.sidebar.shown === controller else { return }
            loading?.showsRows = true
        }
    }

    /// Shows `text` in place of an account (no account signed in, an unreadable store, a failed start, an unreadable list
    /// of accounts); a store page that was up goes, and so does the search of the account shown before (`dropSearch()`).
    /// The rail names no account: the account tile's letter, tooltip and VoiceOver label, the own avatar's name and its
    /// presence go with the account shown before, so an account that left is never named there.
    package func showStatus(_ text: String) {
        showWindowStatus(text)
    }

    /// Clears the prior account and shows the optional status line in the two empty panes.
    private func showWindowStatus(_ text: String?) {
        storeRetry?.cancel()
        storeRetry = nil
        storeBusyAccount = nil
        leaveShownAccount(for: nil)
        dismissStorePage()
        session = nil
        dropSearch()
        dismissSignInPage()
        shell.rail.showSpaces(nil)
        shell.rail.mentionsTile?.tabCount = 0
        shell.rail.showNoAccount()
        settings?.showAccounts()
        clearInspector()
        sidebar.showStatus(text)
        pane.showStatus(text)
        windowHealth.show(nil)
        followShownConversation()
    }

    /// Shows the full-window state of a store that cannot open ([S31], DESIGN.md 3.3.5): one card from the rail to the
    /// trailing gutter holding the store page (its symbol, headline, `text` and Open Storage Settings…), the list pane
    /// collapsed and the right card closed, the toolbar hidden, and only the account tile on the rail, so another account
    /// can be chosen; with `account`, the tile shows that account (its server's letter, its user ID as tooltip and
    /// VoiceOver label) and the account menu checks it. Showing an account takes it all down.
    package func showStoreUnavailable(_ text: String, of account: RegisteredAccount? = nil) {
        showStorePage(text, of: account, actions: .primary(StateAction(title: AppCopy.openStorageSettings) { [weak self] in self?.openSettings(.storage) }))
        if let account {
            awaitStore(of: account.key, now: false)
        }
    }

    /// Says in place of `account` that Fabric is opening it while another process holds its store past the readers'
    /// busy wait (N28L-26: a lock of 12 s at launch made the whole window "Fabric Can't Read This Account", which stayed
    /// up once the store was free): the panes say "Fabric is opening this account. It continues by itself.", the rail's
    /// account tile names the account, and the window tries the store again (`awaitStore(of:now:)`) and shows the account
    /// once it opens, with no click. The store page is only for a store that cannot be read.
    package func showStoreBusy(of account: AccountKey) {
        guard let row = signedInAccounts.first(where: { $0.key == account }) else {
            return
        }
        showWindowStatus(BannerCopy.text(of: .openingAccount))
        shell.rail.show(account: RailAccount(user: row.userId.rawValue, server: row.userId.server.rawValue, displayName: nil, locale: parts.locale))
        storeBusyAccount = account
        awaitStore(of: account, now: false)
    }

    /// The waits before the window tries again the store of an account it waits for (the store page's, or one another
    /// process holds): 2, 4, 8 and 16 s, then every `storeRetrySpacing`.
    package static let storeRetryWaits: [Duration] = [.seconds(2), .seconds(4), .seconds(8), .seconds(16)]
    /// The wait between those tries once `storeRetryWaits` are spent.
    package static let storeRetrySpacing = Duration.seconds(30)

    /// The account whose store the window waits for: the store page's, or the one Fabric is opening.
    package var storeWaitAccount: AccountKey? {
        storePageAccount ?? storeBusyAccount
    }

    /// The app became active: a window waiting for an account's store tries it at once, then after `storeRetryWaits`.
    package func storeWaitActivated() {
        guard session == nil, let account = storeWaitAccount else {
            return
        }
        awaitStore(of: account, now: true)
    }

    /// While the window waits for `account`'s store, tries it through the account menu's opener (`openAccount`), first at
    /// once when `now`, then after each of `storeRetryWaits` and every `storeRetrySpacing`. A store that opens shows the
    /// account, as a choice of it in the account menu does; one still held keeps the opening line, one that cannot be
    /// read shows (or keeps) the store page, and nothing is redrawn while the answer stays the same. An account no longer
    /// signed in, the registry unreadable, or the window showing anything else ends the tries.
    private func awaitStore(of account: AccountKey, now: Bool) {
        storeRetry?.cancel()
        let clock = OpenedClock.continuous(of: parts.time)
        let opener = openAccount
        storeRetry = tasks.spawnCancellable { [weak self] in
            var waited = 0
            var atOnce = now
            while true {
                if atOnce {
                    atOnce = false
                } else {
                    let wait = waited < Self.storeRetryWaits.count ? Self.storeRetryWaits[waited] : Self.storeRetrySpacing
                    waited += 1
                    do {
                        try await clock.sleep(for: wait)
                    } catch {
                        return
                    }
                }
                guard self?.storeWaitAccount == account, self?.session == nil else {
                    return
                }
                let opening = await opener(account)
                guard let self, storeWaitAccount == account, session == nil else {
                    return
                }
                switch opening {
                case .opened(let opened):
                    guard opened.ui.isLive else {
                        return
                    }
                    Log.ui.notice("the store the window waited for opened; the window shows its account")
                    split.showRightCard(false)
                    show(session: opened)
                    return
                case .busy:
                    if storePageAccount == account {
                        Log.ui.notice("the store page's account is busy now; the window says it is opening")
                        showStoreBusy(of: account)
                        return
                    }
                case .unreadable:
                    if storeBusyAccount == account, let row = signedInAccounts.first(where: { $0.key == account }) {
                        Log.ui.notice("the store the window waited for cannot be read")
                        showStoreUnavailable(AppCopy.storeUnavailable, of: row)
                        return
                    }
                case .notSignedIn, .accountsUnreadable:
                    return
                }
            }
        }
    }

    /// Shows the store page for a copy of Fabric older than the Mac's data (`NewerStoreCheck`): no account, the
    /// older-version sentence and Quit as its one button, which asks AppKit to quit (`quit`). Nothing else of the window
    /// works: no process was opened behind it.
    package func showNewerVersionPage(quit: @escaping () -> Void) {
        showStorePage(AppCopy.olderVersion, of: nil, actions: .primary(StateAction(title: AppCopy.quit, perform: quit)))
    }

    /// The store page ([S31], 3.3.5) with `text` and `actions`, for `account` when one is named.
    private func showStorePage(_ text: String, of account: RegisteredAccount?, actions: FullPageActions) {
        showWindowStatus(nil)
        departedShownAccount = nil
        storePageAccount = account?.key
        if let account {
            shell.rail.show(
                account: RailAccount(user: account.userId.rawValue, server: account.userId.server.rawValue, displayName: nil, locale: parts.locale))
        }
        toolbar.apply(.hidden)
        shell.rail.showsOnlyTheAccount = true
        split.showRightCard(false)
        if !split.listItem.isCollapsed {
            split.listItem.isCollapsed = true
            storePageCollapsedTheList = true
        }
        storePage?.removeFromSuperview()
        // The four appearances, so Increase Contrast (the system's high-contrast appearance, or the display options)
        // gives the page its high-contrast colours.
        let appearance = DesignAppearance(window?.effectiveAppearance ?? NSAppearance.currentDrawing(), contrast: shell.options.options.contrast)
        let page = FullPageStateView.storeCannotOpen(sentence: text, actions: actions, appearance: appearance)
        storePageSlot.show(page)
        storePage = page
        storePageOptions?.cancel()
        storePageOptions = shell.options.observe { [weak page] options in
            page?.contrast = options.contrast
        }
    }

    /// Takes down the store page, if it is up.
    private func dismissStorePage() {
        guard let page = storePage else {
            return
        }
        storePageSlot.dismiss(page)
        storePage = nil
        storePageOptions?.cancel()
        storePageOptions = nil
        storePageAccount = nil
        shell.rail.showsOnlyTheAccount = false
        if storePageCollapsedTheList {
            split.listItem.isCollapsed = false
            storePageCollapsedTheList = false
        }
    }

    /// Shows `controller` (the sign-in) in place of an account, as Slack shows its sign-in page: over the window's whole
    /// content, under the transparent title bar, with the toolbar hidden, so nothing of an account's window shows
    /// around it; nothing of the account shown before stays in the inspector. The shell's views under the page, and any
    /// added to the shell while it is up, wait hidden under it (`FieldCover`), so they leave the accessibility tree and the
    /// key-view loop with it and never draw over it. Showing an account takes it down.
    package func showForm(_ controller: NSViewController) {
        // Last-account sign-out returns to this page. Preferences must release the new page's input and accessibility.
        dismissPreferences()
        leaveShownAccount(for: nil)
        session = nil
        dropSearch()
        departedShownAccount = nil
        settings?.showAccounts()
        clearInspector()
        sidebar.showStatus("")
        pane.showStatus("")
        dismissSignInPage()
        toolbar.apply(.hidden)
        let page = controller.view
        page.frame = shell.view.bounds
        page.autoresizingMask = [.width, .height]
        signInCover.cover(with: page)
        shell.addChild(controller)
        shell.view.addSubview(page)
        signInPage = controller
        followShownConversation()
    }

    /// Reveals the mounted account in the same window when its inline first run finishes.
    func finishFirstRun(in container: SignInContainer) {
        guard signInPage === container else {
            return
        }
        dismissSignInPage()
        if let session, session.ui.isLive {
            toolbar.apply(.shown)
            // The account was mounted under the sign-in page, whose cover kept the card's status from showing; with no
            // conversation chosen, the card says so again now, with the first-conversation actions of an empty account
            // or the waiting unreads (C-11, A61: the card stayed blank after the first run).
            if session.shownRoom == nil {
                session.showNoRoom()
            }
            followShownConversation()
        }
    }

    /// Takes the sign-in page down, if it is up; the shell's views it covered are back, each as its owner left it.
    private func dismissSignInPage() {
        guard let page = signInPage else {
            return
        }
        page.view.removeFromSuperview()
        page.removeFromParent()
        signInPage = nil
        signInCover.uncover()
    }

    /// Whether the window shows its launch content (`FirstFrameGate`).
    package var firstFrameReadiness: FirstFrameReadiness {
        session?.firstFrameReadiness ?? .shown(rooms: 0)
    }

    /// Presents the Export Logs sheet (Help › Export Logs…, Report a Problem, Settings › Advanced) on the main window,
    /// which is brought forward first, placed on the display the run asks for (`bringForward()`). Both Help items stay
    /// enabled after Close Window, and a sheet begun on a window that is not on screen runs as a window of its own,
    /// which AppKit shows on the main display: on the window brought forward, it shows where the window shows.
    package func presentExportLogs(purpose: LogExportPurpose = .export) {
        guard exportSheet == nil else {
            return
        }
        let model = LogExportModel(exporter: parts.exporter, time: parts.time, poster: parts.poster, screenReader: parts.screenReader)
        // A saved report stays in its sheet with what to do next, Email Report… and Show in Finder (C-137); it used to
        // close into a Finder selection with no word on sending it.
        let links = parts.links
        let report = purpose == .report ? LogReportActions(email: { links.composeEmail(attaching: $0) }, reveal: { links.selectInFinder($0) }) : nil
        let sheet = ExportLogsSheet(model: model, chooser: parts.chooser, purpose: purpose, report: report) { [weak self] sheet in
            self?.dismissExportLogs(sheet)
        }
        exportSheet = sheet
        statistics.exportSheetsPresented += 1
        guard case .onScreen = parts.presentation, let window else {
            _ = sheet.view
            return
        }
        bringForward()
        SheetWindow(fitting: sheet).begin(on: window)
    }

    /// Ends the Export Logs sheet.
    private func dismissExportLogs(_ sheet: ExportLogsSheet) {
        exportSheet = nil
        guard let window, let attached = window.attachedSheet else {
            return
        }
        window.endSheet(attached)
    }

    /// Opens a web link pressed in a message. A link whose text shows another address than the one it goes to
    /// (`LinkDisclosure.destinationDiffers`), or whose address itself misleads (`misleadingAddress`: a name before an
    /// `@`, a look-alike host), first asks, naming the real host, with Cancel the default; only Open Link opens it
    /// (ES 1.7.4).
    func openMessageLink(_ link: LinkTarget) {
        // Only web and mail links leave Fabric on a press; an ftp or magnet link would start another app at once.
        switch link.url.destination {
        case .web(.http, _), .web(.https, _), .mailto:
            break
        case .web(.ftp, _), .magnet:
            Log.ui.info("a message link of a kind Fabric does not open was pressed")
            sayRefused(.kindNotOpened, on: window)
            return
        }
        let question: Confirmation
        switch link.disclosure {
        case .consistent:
            open(.external(link.url))
            return
        case .destinationDiffers(let shown, let real):
            question = AppCopy.mismatchedLink(shown: shown, real: real)
        case .misleadingAddress(let real, let reads):
            question = AppCopy.misleadingLink(real: real, reads: reads)
        }
        let answer: @MainActor (PromptAnswer) -> Void = { [weak self] answer in
            guard case .confirmed = answer else {
                return
            }
            self?.open(.external(link.url))
        }
        guard let ui = session?.ui else {
            Log.ui.notice("a message link was pressed with no account shown")
            return
        }
        ui.confirm(question, on: window, answer: answer)
    }

    /// Opens what a clicked link leads to: a destination of the window, or a web link through `openExternal(_:)` (the
    /// default browser, a test copy's recorder, an in-process window's presentation recorder). A link Fabric cannot open
    /// says so on `sheetWindow`, the window it was pressed in (the details sheet's, else this window), never ending
    /// without a word.
    func open(_ resolution: LinkResolution, on sheetWindow: NSWindow? = nil) {
        switch resolution {
        case .destination(let destination):
            navigate(to: destination)
        case .external(let url):
            guard let target = URL(string: url.rawValue) else {
                Log.ui.info("a web link the system cannot read was activated")
                sayRefused(.unreadable, on: sheetWindow ?? window)
                return
            }
            openExternal(target)
        case .unsupported:
            Log.ui.info("a link to something Fabric cannot open was activated")
            sayRefused(.unreadable, on: sheetWindow ?? window)
        }
    }

    /// Says on `window` why a link opened nothing; a newer refusal takes the older one's notice down.
    private func sayRefused(_ refusal: LinkRefusal, on window: NSWindow?) {
        statistics.refusedLinks += 1
        refusalNotice?.dismiss()
        refusalNotice = parts.prompts.inform(AppCopy.linkRefused(refusal), on: window)
    }

    /// Whether navigation `ticket` is still the latest, without a word in the log.
    func isCurrentNavigation(_ ticket: Int) -> Bool {
        ticket == navigationTicket
    }

    /// Before the first rows, the list can hold focus through its transition cover.
    var keyboardList: OpeningSelection? {
        guard let shell = window as? ShellWindow else { return nil }
        if let list = shell.openingList { return list }
        if let table = shell.firstResponder as? MentionsTable { return table.openingSelection }
        return (shell.firstResponder as? ThreadsTabTable)?.openingSelection
    }

    /// A destination the person chose in another account (a person's profile) supersedes every navigation still
    /// pending, without the search and thread changes a
    /// navigation to a conversation makes (`startNavigation()`).
    func supersedePendingNavigation() {
        session?.cancelOpening()
        dismissMessagePickers()
        (window as? ShellWindow)?.returningComposer = nil
        navigationTicket += 1
    }

    /// Takes down the question and the notice an older link left, before a newer one is read.
    func dropLinkSheets() {
        linkQuestion?.dismiss()
        linkQuestion = nil
        refusalNotice?.dismiss()
        refusalNotice = nil
    }
}

/// The activation queue's navigator.
extension MainWindowController: DestinationNavigating {
    /// The account a `matrix:` URL opened from outside Fabric is for: the one the window shows.
    package var shownAccount: AccountKey? {
        session?.surface.key
    }

    /// Shows `destination`: a room or event of the shown account at once from the store, another account's after its
    /// session is opened; a room or event a link named through the membership-aware path (an alias after the server
    /// resolved it, a room the account is not in after the user agreed to join it); a user's profile in the inspector,
    /// or the direct chat a `matrix:` URI asked for; Settings panes in the Settings window.
    package func navigate(to destination: Destination) {
        statistics.navigations += 1
        switch destination {
        case .room(let account, .room(let room), _):
            showNotifiedConversation(room, of: account, target: .liveEnd)
        case .invitation(let account, let room):
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room)) { session in
                session.revealInvitation(room, fromNotification: true)
            }
        case .event(let account, let room, let event, let thread):
            showNotifiedConversation(room, of: account, target: .message(event, thread))
        case .unavailableNotifiedMessage(let account, let room):
            showNotifiedConversation(room, of: account, target: .unavailableMessage)
        case .call(let account, let room, let call, let action):
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room)) { [weak self] session in
                self?.handleCall(action, call: call, in: room, of: session)
            }
        case .callBack(let account, let room):
            show(room, of: account, anchor: .liveEnd, thread: .main, record: .room(account, room)) { [weak self] session in
                self?.callBack(in: session)
            }
        case .settings(let pane, let account):
            openSettings(pane, account: account)
            parts.recording.record(.navigated(.settings(SettingsCopy.title(pane))))
        case .room(let account, .alias(let alias), let via):
            openLink(RoomLink(room: .alias(alias), event: nil, via: via, intent: .open), of: account)
        case .link(let account, let link):
            openLink(link, of: account)
        case .user(let account, let user):
            showProfile(user, of: account)
        case .chat(let account, let user):
            openChat(with: user, of: account)
        }
    }

    /// Brings the window forward and says on it why a link opened from outside Fabric opened nothing; an older link's
    /// question goes, and its reading lands nowhere (one link at a time).
    package func refuse(_ refusal: LinkRefusal) {
        _ = startNavigation()
        dropLinkSheets()
        bringForward()
        sayRefused(refusal, on: window)
    }

    /// Shows what a link opened from another app names, as `navigate(to:)` does, except that the link's question says it
    /// came from outside Fabric and a chat it asks for is a question first: nothing another party can see happens before
    /// the person agreed in the window.
    package func navigateFromOutside(to destination: Destination) {
        switch destination {
        case .link(let account, let link):
            statistics.navigations += 1
            openLink(link, of: account, origin: .outside)
        case .room(let account, let room, let via):
            statistics.navigations += 1
            openLink(RoomLink(room: room, event: nil, via: via, intent: .open), of: account, origin: .outside)
        case .chat(let account, let user):
            statistics.navigations += 1
            openChat(with: user, of: account, origin: .outside)
        case .user(let account, let user):
            statistics.navigations += 1
            openProfileFromOutside(user, of: account)
        case .event, .call, .settings, .invitation, .unavailableNotifiedMessage:
            navigate(to: destination)
        case .callBack:
            refuse(.unreadable)
        }
    }

    /// Whether a question or notice of a link shows on the window: a newer link replaces it there, and the app is not
    /// brought forward again for it.
    package var showsLinkSheet: Bool {
        linkQuestion?.isShown == true || refusalNotice?.isShown == true
    }

    /// Brings the main window forward for `destination` (`bringForward()`, placed first on the display the run asks
    /// for), unless it is a Settings pane, which `navigate(to:)` shows in the Settings window, itself placed first.
    package func bringForward(toShow destination: Destination) {
        if case .settings = destination {
            return
        }
        bringForward()
    }

    /// Whether `account` is among the accounts signed in on this Mac as the window last heard them.
    func isSignedIn(_ account: AccountKey) -> Bool {
        signedInAccounts.contains { $0.key == account }
    }

    /// Refuses a destination of `account`, which is not signed in on this Mac (signed out or removed, 3.19): nothing of
    /// it opens, the window stays as it was, and the window says why, as its other refusals do.
    func refuseSignedOut(_ account: AccountKey) {
        statistics.signedOutRefusals += 1
        Log.ui.notice("a destination named an account that is not signed in on this Mac")
        parts.prompts.inform(AppCopy.accountNotSignedIn, on: window)
    }

    /// Refuses a destination whose account the registry could not be read for: nothing opens, the window stays as it was
    /// and keeps every account it shows, and it says that the accounts cannot be read now, not that one was signed out.
    func refuseUnreadableAccounts() {
        statistics.unreadableAccountRefusals += 1
        Log.ui.notice("a destination's account could not be checked: the registry cannot be read")
        parts.prompts.inform(AppCopy.accountsUnreadable, on: window)
    }

    /// `session`'s account is no longer signed in (signed out or removed, 3.19): its scope is torn down
    /// (`AccountUIScope.tearDown()`), so everything the window showed for it goes at once, its View Source windows, its
    /// form (New Room, Join Room, Invite People, Report, Explore Space, an authentication stage, re-authentication), its
    /// verification window, its details sheet or profile panel, its media viewers and call surfaces, the right
    /// card's content of it, and every question and message on a window it asked; its work in flight is cancelled and
    /// anything it would still show is refused, and the session's own followers stop (`AccountSession.stopFollowing()`). Its Back and Forward history goes, so no Go › Back reaches its
    /// conversations. When the window shows it, its search goes with it (`dropSearch()`, as `showStatus(_:)` drops it):
    /// the results card closes and the toolbar's field forgets its query, recents and photos. Its edits in place kept
    /// while their room or thread was not shown go too, with their session's sender, so none comes back if the account
    /// signs in again. Another account's windows, sheets, prompts and kept edits stay.
    package func forget(_ session: AccountSession) {
        let account = session.surface.key
        session.stopFollowing()
        session.ui.tearDown()
        activityWindows.removeValue(forKey: account)?.close()
        scopes.depart(account)
        settings?.departing.remove(account)
        sources.removeAll { $0.account == account }
        histories[account] = nil
        // The new suggestions panel's recent searches are the person's: they go with the account at once, so none stays in
        // the window's memory or comes back if the account signs in again.
        panelRecentSearches.removeValue(forKey: account)?.forgetAllNow()
        // The first run and the window's media requests of a departed account hold its session or its media repository,
        // and with them the surface's readers and media cache, whose files the logout wipe deletes.
        if firstRun?.account == account {
            firstRun = nil
        }
        if shownPins?.account == account {
            shownPins = nil
            header.pinCount = nil
        }
        mediaInterest.leave(session.mediaInterest)
        inlineImages.leave(session.inlineImages)
        peoplePhotos.leave(session.avatars)
        linkPreviewSource.leave(account)
        if self.session === session {
            showStatus(AppCopy.loadingRooms)
            departedShownAccount = account
        }
        // After the status took the room and the thread away, which keeps an edit with typed changes.
        timeline.forgetEdits(of: account)
        threadCard.timeline.forgetEdits(of: account)
    }

    /// The window's parts that still hold something of a session other than the shown one (tests and diagnostics): each
    /// shared source of the window's timelines points at the shown session's own source or at nothing, and the first run
    /// belongs to the shown account. A part named here keeps a departed account's media repository, and with it its
    /// cache, its index and its store's readers, alive; a failing check names it.
    package var partsHoldingAnotherSession: [String] {
        var held: [String] = []
        if let current = mediaInterest.current, current as AnyObject !== session?.mediaInterest {
            held.append("mediaInterest")
        }
        if let current = inlineImages.current, current as AnyObject !== session?.inlineImages {
            held.append("inlineImages")
        }
        if let current = peoplePhotos.current, current as AnyObject !== session?.avatars {
            held.append("peoplePhotos")
        }
        if let current = linkPreviewSource.current, current.source as AnyObject !== session?.linkPreviews {
            held.append("linkPreviews")
        }
        if let firstRun, firstRun.account != session?.surface.key {
            held.append("firstRun")
        }
        if let shownPins, shownPins.account != session?.surface.key {
            held.append("shownPins")
        }
        return held
    }

    /// The live UI scope of `account`: its session's when one is open, else the one the window keeps for it until it
    /// leaves (Settings' Sign Out… of an account whose session is not open asks through it); a dead one, which shows
    /// nothing, for an account the window does not list as signed in (`AccountScopes.scope(of:)`).
    package func accountScope(of account: AccountKey) -> AccountUIScope {
        scopes.scope(of: account)
    }

    /// The registry lists `remaining` as the signed-in accounts: the UI scope of every other account tears down, its
    /// session open or not, so nothing it asked or showed outside a session (a departure question in Settings) stays,
    /// and the Dock's menu and badge drop it, whatever the Dock's own read of the registry kept.
    package func accountsLeft(keeping remaining: Set<AccountKey>) {
        scopes.keep(only: remaining)
        settings?.departing.formIntersection(remaining)
        dock?.accountsLeft(keeping: remaining)
    }

    /// Shows the store page of `account`, a signed-in account whose store cannot be opened (3.19, [S31]).
    func showStorePage(of account: AccountKey) {
        guard let row = signedInAccounts.first(where: { $0.key == account }) else {
            return
        }
        showStoreUnavailable(AppCopy.storeUnavailable, of: row)
    }

    /// Brings the window forward as it was, placed first on the display the run asks for (`bringForward()`).
    package func showLastState() {
        parts.recording.record(.navigated(.lastState))
        bringForward()
    }

    /// Starts a navigation the person asked for and returns its number: every navigation started before it that has not
    /// landed yet lands nowhere (`isLatestNavigation(_:)`). A conversation chosen in the list and a view or space chosen
    /// in the rail or the View and Go menus start one too (`AccountSession.personNavigated`). Open search results give
    /// way to it first (`searchGivesWay()`): every way of going somewhere leaves them, and Back shows them again.
    package func startNavigation(keepingRoomBrowser: Bool = false) -> Int {
        timeline.cancelMessageLanding()
        threadCard.timeline.cancelMessageLanding()
        activitySourceReading = nil
        activityReplySource = nil
        endAccountSwitchCover()
        if !keepingRoomBrowser { closeRoomBrowser() }
        searchGivesWay()
        // The preview may finish while the next query is being typed.
        // It belongs to search and cannot dismiss the field that opened it.
        if search?.previewing != true { searchField.giveWay() }
        if threadCard.awaitsRoot {
            closeThread()
        }
        supersedePendingNavigation()
        return navigationTicket
    }

    /// Ends the unchosen state of a conversation the app showed by itself when `event`, in this window, is the person
    /// scrolling or clicking in the conversation card, or typing (without Command) while the card has the keyboard.
    package func personActed(_ event: NSEvent) {
        guard unchosenRoom != nil, let window, event.windowNumber == window.windowNumber else {
            return
        }
        let card = conversationCard.view
        switch event.type {
        case .scrollWheel, .leftMouseDown, .rightMouseDown, .otherMouseDown:
            guard card.bounds.contains(card.convert(event.locationInWindow, from: nil)) else {
                return
            }
        case .keyDown:
            guard !event.modifierFlags.contains(.command), let responder = window.firstResponder as? NSView, responder.isDescendant(of: card) else {
                return
            }
        default:
            return
        }
        unchosenRoom = nil
    }

    /// Whether the navigation numbered `ticket` is still the person's latest; one that is not lands nowhere, and says so in
    /// the log.
    func isLatestNavigation(_ ticket: Int) -> Bool {
        guard ticket == navigationTicket else {
            Log.ui.notice("a navigation that landed after a later one was dropped")
            return false
        }
        return true
    }

    /// Opening a room from another account, whether from a notification or the window, has the same recovery UI.
    /// A late result must never replace a newer choice with an error or another conversation.
    func showDestination(_ opening: AccountOpening, of account: AccountKey, navigation ticket: Int) -> AccountSession? {
        let opened: AccountSession
        guard isLatestNavigation(ticket) else {
            return nil
        }
        switch opening {
        case .opened(let session):
            opened = session
        case .notSignedIn:
            refuseSignedOut(account)
            return nil
        case .accountsUnreadable:
            refuseUnreadableAccounts()
            return nil
        case .busy:
            Log.ui.notice("a destination named an account whose store another process holds")
            showStoreBusy(of: account)
            showLastState()
            return nil
        case .unreadable:
            Log.ui.notice("a destination named an account whose store cannot be read")
            showStorePage(of: account)
            showLastState()
            return nil
        }
        guard show(session: opened, restoring: false) else {
            refuseSignedOut(account)
            return nil
        }
        return opened
    }

    /// Shows `room` of `account`, switching the window's account first when needed, then hands the session to `then`. An
    /// account that is not signed in on this Mac is refused and said so (`refuseSignedOut(_:)`). The navigation is
    /// numbered `navigation`, the one a caller started before waiting itself, else a new one; when it has to wait for the
    /// account's session, it lands only while it is still the latest. `.readPosition` names a person going to the room: it
    /// opens at its first unread message or at the live end, using the cold timeline's first read or a recent warm
    /// window (`AccountSession.openingAnchor(for:)`).
    func show(
        _ room: RoomId, of account: AccountKey, anchor: TimelineAnchor, thread: ThreadSelection, record: NavigationRecord,
        navigation: Int? = nil, focusConversation: Bool = true, interactive: Bool = false, prepared: PreparedTimelineOpening? = nil,
        resuming place: ReadingPlace? = nil, revealingIn scope: RoomListFilter? = nil, then: @escaping (AccountSession) -> Void = { _ in }
    ) {
        let ticket = navigation ?? startNavigation()
        closeRoomBrowser()
        if let session, session.surface.key == account {
            guard isSignedIn(account) else {
                refuseSignedOut(account)
                return
            }
            session.show(
                room, anchor: anchor == .readPosition ? session.openingAnchor(for: room) : anchor,
                thread: thread, focusConversation: focusConversation, interactive: interactive, prepared: prepared, resuming: place, revealingIn: scope)
            parts.recording.record(.navigated(record))
            then(session)
            return
        }
        let opener = openAccount
        tasks.spawn { [weak self] in
            let opening = await opener(account)
            guard let self, let opened = self.showDestination(opening, of: account, navigation: ticket) else { return }
            opened.show(
                room, anchor: anchor == .readPosition ? opened.openingAnchor(for: room) : anchor,
                thread: thread, focusConversation: focusConversation, interactive: interactive, resuming: place, revealingIn: scope)
            self.parts.recording.record(.navigated(record))
            then(opened)
        }
    }
}

/// The sidebar: the shown account's room list, a form, or a status line.
package final class SidebarController: NSViewController {
    /// The controller shown, if any.
    package private(set) var shown: NSViewController?
    private let status = CenteredStatusLine(color: SystemColour.secondaryLabel.color)
    /// Holds the shown controller's view and the status line, filling the sidebar; the locked account's state hides it
    /// whole (`LockedAccountSlots`), and the sidebar never hides it itself.
    package let body = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))

    /// Builds the container, its body and the status line.
    package override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 600))
        body.autoresizingMask = [.width, .height]
        container.addSubview(body)
        body.addSubview(status)
        view = container
    }

    /// Frames the body, the shown controller and the status line.
    package override func viewDidLayout() {
        super.viewDidLayout()
        body.frame = view.bounds
        shown?.view.frame = body.bounds
        status.center(in: body.bounds, region: .sidebar)
    }

    package func show(_ controller: NSViewController) {
        remove()
        addChild(controller)
        body.addSubview(controller.view)
        shown = controller
        status.show(nil)
        view.needsLayout = true
    }

    /// Clears the controller and displays the optional fallback.
    package func showStatus(_ text: String?) {
        remove()
        status.show(text)
        view.needsLayout = true
    }

    private func remove() {
        shown?.view.removeFromSuperview()
        shown?.removeFromParent()
        shown = nil
    }
}

/// The attention publisher's sink before and after the runtime exists: facts go to the targets set at composition
/// (the runtime's attention source and the receipt gate's driver); the latest facts published before then are handed
/// to them when they are set, so no change is lost to the order of composition.
package final class AttentionForwarder: AttentionSink {
    /// The targets, once set.
    private var targets: [any AttentionSink] = []
    /// The latest facts published while no target was set.
    private var pending: AttentionFacts?
    /// The window's own consumers also see each frame, even before the runtime connects.
    var onPublication: (AttentionFacts) -> Void = { _ in }

    /// A forwarder with no target yet.
    package init() {}

    /// Hands every later publication to `targets`, starting with the latest one already published.
    package func connect(_ targets: [any AttentionSink]) {
        self.targets = targets
        if let pending {
            targets.forEach { $0.publish(pending) }
            self.pending = nil
        }
    }

    /// Forwards `facts`, or keeps them for the targets.
    package func publish(_ facts: AttentionFacts) {
        onPublication(facts)
        guard !targets.isEmpty else {
            pending = facts
            return
        }
        targets.forEach { $0.publish(facts) }
    }
}

/// Counts of the main window, so tests check its behaviour with numbers.
nonisolated package struct MainWindowStatistics: Sendable, Equatable {
    /// Navigations handled.
    package var navigations = 0
    /// Own photos decoded and drawn on the rail (each arrival of one, tests read it).
    package var ownPhotosShown = 0
    /// Export Logs sheets presented.
    package var exportSheetsPresented = 0
    /// Sign Out… or Remove Guest Account… confirmed in Settings.
    package var departuresConfirmed = 0
    /// Sign Out… or Remove Guest Account… of an account the window did not list as signed in, which read the registry
    /// before asking or saying why not.
    package var departureListingReads = 0
    /// Times Help was opened.
    package var helpOpened = 0
    /// Form sheets presented (New Room, Join Room).
    package var formsPresented = 0
    /// Password sheets that waited for a form holding what the person typed to close (S-B1).
    package var stagesHeldForForms = 0
    package var verificationSheets = 0
    /// Account-management links opened.
    package var externalLinksOpened = 0
    /// Questions an `action=join` link asked over its preview (DESIGN 3.15.5).
    package var joinLinkSheets = 0
    /// Pressed links that opened nothing and said why.
    package var refusedLinks = 0
    package var authenticationSheets = 0
    /// Re-authentication sheets shown.
    package var reauthenticationSheets = 0
    package var quitSheets = 0
    /// Media rows asked to open.
    package var mediaOpens = 0
    /// Media originals saved where the user chose (Save to File…).
    package var mediaSaved = 0
    /// Media originals written for a sharing service that asked for them (Share).
    package var mediaShared = 0
    /// Media originals written where a drop of the Files tab's file promise asked.
    package var mediaDraggedOut = 0
    /// Originals fetched into a local file for a viewer.
    package var mediaFilesOpened = 0
    /// Media that did not open, with the reason told.
    package var mediaOpenFailures = 0
    /// Try Again pressed on a failure to open, copy or save a file.
    package var mediaRetries = 0
    /// Files whose media message was recorded.
    package var filesSent = 0
    /// Locations whose message was recorded.
    package var locationsSent = 0
    /// Stickers whose message was recorded.
    package var stickersSent = 0
    /// Send as File asked again for a message whose Send as File runs or whose file was recorded: no second file.
    package var repeatedSendsAsFile = 0
    /// Send as File asked for a message of an account the window does not show, and refused with a notice.
    package var sendsAsFileWithoutAccount = 0
    /// View Source windows opened.
    package var sourcesShown = 0
    /// Room links whose alias the server did not resolve.
    package var unresolvedLinks = 0
    /// Links whose conversation no account on this Mac is in, asked about before anything was looked up.
    package var linkLookUpQuestions = 0
    /// Of those, the ones the person cancelled: no server was asked.
    package var linkLookUpsCancelled = 0
    /// Links opened in another signed-in account than the one shown, the only one in the conversation.
    package var linksOpenedInAnotherAccount = 0
    /// Chat links from outside Fabric asked about before New Message opened.
    package var chatQuestions = 0
    /// Person links from outside Fabric to someone no account had met, asked about before their profile was looked up.
    package var personQuestions = 0
    /// Composer room commands handed to the window (`/invite`, `/topic`, `/leave` and the others of ES 1.8.6 rule 10).
    package var slashCommands = 0
    /// Explanations that an action needs a full account (ES 1.4.7).
    package var fullAccountExplanations = 0
    /// Conversation links Copy Link to Conversation put on the pasteboard.
    package var conversationLinksCopied = 0
    /// Readings of the shown conversation's menu facts that changed what the menu shows.
    package var conversationReads = 0
    /// Favourite changes recorded from the window (the header's star, Conversation › Add to Favourites).
    package var pinsRecorded = 0
    /// Account switches the account tile's menu made (3.19).
    package var accountSwitches = 0
    /// Destinations refused because their account is not signed in on this Mac (3.19).
    package var signedOutRefusals = 0
    /// Sessions `show(session:)` refused because their account had left (their UI scope is dead).
    package var departedSessionsRefused = 0
    /// Destinations refused because the registry could not be read to check their account.
    package var unreadableAccountRefusals = 0
    /// Review Devices… that showed a person holding a message back (DESIGN 3.12.2).
    package var heldDeviceReviews = 0
    /// Send Anyway recorded for a message the trust policy held back (DESIGN 3.12.2).
    package var heldSendsReleased = 0
    /// Send Anyway that the user cancelled at the warning for a verified person's changed identity (DESIGN 3.12.2).
    package var heldSendsKept = 0
}

/// What opening another account's session for the window found (3.19).
@MainActor
package enum AccountOpening {
    case opened(AccountSession)
    /// The account is not signed in on this Mac (signed out, removed, or still being signed out): nothing of it may be
    /// shown, whatever named it.
    case notSignedIn
    /// The account is signed in, but its store cannot be read now (its store page shows why).
    case unreadable
    /// The account is signed in and another process holds its store (N28L-26): the window says Fabric is opening it and
    /// opens it once the store is free (`MainWindowController.showStoreBusy(of:)`).
    case busy
    /// The registry cannot be read now, so whether the account is signed in is not known: nothing is dropped or shown.
    case accountsUnreadable
}

/// The window offers its account's recent reactions to its composers' emoji pickers.
extension MainWindowController: RecentReactionsOwner {}
