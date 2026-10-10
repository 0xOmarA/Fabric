package import AppKit
package import FabricCore
package import FabricPresentation
package import FabricRuntime
internal import FabricStore
internal import FabricSync
internal import FabricAccount
internal import FabricE2EE
package import FabricUI
internal import os

/// The shown account of the main window (ES 1.8.2 to 1.8.7): its room list, the room shown in the timeline with its
/// composer, the migration banner, and the selection kept in `ui.sqlite`.
///
/// Every model reads the account's UI reader pool and change feed (`AccountSurface`), which outlive handovers, so the
/// window drawn at launch from the last owner's store keeps updating when this process or the agent owns. A room
/// opened by a pointer click moves focus to its composer; one opened from the keyboard keeps focus in the list
/// (ES 1.8.7). A navigation (a notification click, a link) shows its room at the asked anchor, selects the row without
/// opening it a second time, and reports the event once the timeline shows it (`LaunchMilestone.eventShown`).
///
/// ```swift
/// let session = AccountSession(surface: surface, services: services, window: windowParts)
/// session.show(room, anchor: .around(event), thread: .main)
/// ```
package final class AccountSession {
    /// The account's surface.
    package let surface: AccountSurface
    /// The window's shared parts.
    private let services: SessionServices
    /// The room list.
    package let list: RoomListViewController
    /// The room list's model.
    package let listModel: RoomListModel
    /// The room list's avatar images, from the account's media repository.
    package let avatars: RepositoryRoomAvatars
    /// The spaces rail beside the list.
    package let rail: SpacesRailViewController
    /// The rail and the list, as the window's sidebar shows them.
    package let sidebar: SessionSidebarController
    /// The Room menu's commands on the account.
    package let actions: RoomActions
    /// The account's calls.
    package let calls: AccountCalls
    /// The account's verification flows and their sheets.
    package let verifications: AccountVerifications
    /// The account's Settings panes.
    package let settings: AccountSettings
    /// The account's health banner.
    package let health: AccountHealthBanner
    /// The timeline's image interest in the account's media repository.
    package let mediaInterest: RepositoryMediaInterest
    /// Sends the composer's files.
    package let mediaSends: MediaSends
    /// Fetches the originals the viewers show.
    package let mediaOpener: MediaOpener
    /// Opens media in Quick Look or a player window.
    package let viewing: MediaViewing
    /// Where the shown composer's typing notifications go (the composer holds it weakly).
    package let composing: ComposingCommands
    /// The gallery windows open, by room.
    package var galleries: [RoomId: GalleryWindowController] = [:]
    /// Who a call in the shown room would go to, once read.
    package private(set) var callPeer = ShownCallPeer.unknown
    /// The migration progress of the account.
    private var migration: MigrationProgressModel?
    /// The banner of a running migration.
    package let migrationBanner = MigrationBannerView()
    /// The room shown.
    package private(set) var shown = ShownRoom.none
    /// Watches the timeline for an event a navigation asked for.
    private var eventWatch: EventShownWatch?
    /// Draft restores and selection writes.
    private let tasks = ModelTasks()
    /// Whether `startWatching()` ran.
    private var watching = false

    /// The session of `surface` in the window whose shared parts are `services`, with the account's `calls`, its Settings
    /// and health banner over the process's `context`.
    package init(surface: AccountSurface, services: SessionServices, calls: AccountCalls, context: SessionContext) {
        self.surface = surface
        self.services = services
        self.calls = calls
        listModel = RoomListModel(
            account: surface.key, reader: surface.readers, feed: surface.feed, scheduler: services.scheduler, freshness: services.freshness,
            locale: services.locale)
        var opener: (RoomId, OpenOrigin) -> Void = { _, _ in }
        avatars = RepositoryRoomAvatars(repository: surface.media.repository)
        list = RoomListViewController(
            environment: RoomListEnvironment(
                scheduler: services.scheduler, clock: services.clock, poster: services.poster, locale: services.locale, density: .comfortable,
                avatars: avatars, open: { room, origin in opener(room, origin) }))
        let filtered = listModel
        rail = SpacesRailViewController(
            scheduler: services.scheduler, reader: surface.readers, feed: surface.feed, locale: services.locale,
            choose: { filter in filtered.setFilter(filter) })
        sidebar = SessionSidebarController(rail: rail, list: list)
        actions = RoomActions(user: surface.account.userId, readers: surface.readers, commands: surface.commands, sends: surface.sends)
        mediaInterest = RepositoryMediaInterest(
            repository: surface.media.repository, scale: services.pane.hostWindow?.backingScaleFactor ?? 2, limit: services.downloadLimit)
        mediaSends = MediaSends(media: surface.media, sends: surface.sends)
        mediaOpener = MediaOpener(files: surface.media.repository)
        viewing = MediaViewing(opener: mediaOpener)
        composing = ComposingCommands(commands: surface.commands)
        verifications = AccountVerifications(
            device: OwnDevice(user: surface.account.userId, device: surface.account.deviceId, account: surface.key), readers: surface.readers,
            feed: surface.feed, commands: surface.commands)
        let flows = verifications
        let settings = AccountSettings(surface: surface, context: context.settings) { target in await flows.request(target) }
        self.settings = settings
        health = AccountHealthBanner(account: surface.key, inputs: context.health, security: { settings.security }, actions: context.bannerActions)
        opener = { [weak self] room, origin in
            self?.open(room, origin: origin)
        }
        list.show(listModel)
        migration = MigrationProgressModel(readers: surface.readers, feed: surface.feed) { [weak self] progress in
            self?.migrationChanged(progress)
        }
    }

    /// Starts what the session watches beyond the window's launch content (its verification flows), once the first
    /// frame is drawn: nothing of it may delay the launch (ES 1.9).
    package func startWatching() {
        guard !watching else {
            return
        }
        watching = true
        verifications.start()
        health.start()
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
            case .loaded(let loaded) where loaded.output.items.isEmpty: rooms = 0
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
        rail.table.selectRowIndexes(IndexSet(integer: index + 1), byExtendingSelection: false)
        listModel.setFilter(.space(rail.displayed[index].id))
        return true
    }

    /// The banner above the timeline: the health banner while one is selected (it names something wrong), else the
    /// running migration's progress, else none (ES 1.8.11: one banner at a time).
    package var banner: NSView? {
        if let view = health.view {
            return view
        }
        guard let migration, case .running = migration.progress else {
            return nil
        }
        return migrationBanner
    }

    /// The room list chose `room`: it opens at its live end, unless it is already shown.
    package func open(_ room: RoomId, origin: OpenOrigin) {
        if case .room(let current, _, _) = shown, current == room {
            return
        }
        show(room, anchor: .liveEnd, thread: .main)
        services.focus.roomOpened(room, by: origin == .pointer ? .pointerInList : .keyboardInList)
        services.recording.record(.navigated(.room(surface.key, room)))
    }

    /// Shows `room` at `anchor` in the timeline with its composer, selects its row and keeps it as the selection.
    package func show(_ room: RoomId, anchor: TimelineAnchor, thread: ThreadSelection) {
        let model = TimelineModel(context: services.context(for: surface), room: room, thread: thread, anchor: anchor)
        let composer = ComposerController(
            configuration: ComposerConfiguration(
                model: ComposerModel(room: room, sender: surface.sends), draftKey: DraftKey(account: surface.key, room: room, thread: thread),
                drafts: services.drafts, suggestions: SlashCommandSuggestions()))
        composer.signalSink = composing
        if case .room(let previous, _, _) = shown {
            services.focus.unregister(.mainComposer(previous))
            services.focus.unregister(.timeline(previous))
        }
        shown = .room(room, model, composer)
        services.timeline.show(model, history: surface.pagination)
        services.pane.showRoom(composer: composer)
        if let window = services.pane.hostWindow {
            services.focus.register(composer.textView, as: .mainComposer(room), in: window)
            services.focus.register(services.timeline.table, as: .timeline(room), in: window)
        }
        selectRow(of: room)
        watchForEvent(of: anchor, in: room)
        services.visited(HistoryEntry(account: surface.key, room: room))
        readCallPeer(of: room)
        let selection = services.selection
        let account = surface.key
        tasks.spawn {
            await composer.restoreDraft()
            do {
                try await selection.select(room, of: account)
            } catch {
                Log.ui.error("the selection could not be kept: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Reads who a call in `room` would go to, for the Room menu's call commands, while the room is shown.
    private func readCallPeer(of room: RoomId) {
        callPeer = .unknown
        let calls = calls
        tasks.spawn { [weak self] in
            let peer = await calls.peer(in: room)
            guard let self, self.shownRoom == room else {
                return
            }
            self.callPeer = .known(room, peer)
        }
    }

    /// Shows the status line instead of a room.
    package func showNoRoom() {
        shown = .none
        callPeer = .unknown
        services.pane.showStatus(AppCopy.noRoomSelected)
    }

    /// Selects `room`'s row when the list shows it; the selection change finds the room already shown.
    private func selectRow(of room: RoomId) {
        guard let index = list.displayed.firstIndex(where: { $0.id == room }), list.table.selectedRow != index else {
            return
        }
        list.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
    }

    /// Reports the event of an `around` anchor once the timeline shows its row.
    private func watchForEvent(of anchor: TimelineAnchor, in room: RoomId) {
        guard case .around(let event) = anchor else {
            eventWatch = nil
            return
        }
        let watch = EventShownWatch(scheduler: services.scheduler, timeline: services.timeline, room: room, event: event) { [weak self] in
            self?.services.recording.record(.eventShown(room: room, event: event))
            self?.eventWatch = nil
        }
        eventWatch = watch
        watch.arm()
    }

    /// Puts the migration banner up or down.
    private func migrationChanged(_ progress: MigrationProgress) {
        migrationBanner.show(progress)
        services.pane.showBanner(banner)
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

    /// A context of its values.
    package init(settings: SettingsContext, health: HealthInputs, bannerActions: any BannerActions) {
        self.settings = settings
        self.health = health
        self.bannerActions = bannerActions
    }
}

/// Who a call in the shown room would go to.
package enum ShownCallPeer: Equatable {
    /// Not read yet, or no room is shown.
    case unknown
    /// Read for this room.
    case known(RoomId, CallPeer)
}

/// The room a session shows.
package enum ShownRoom {
    /// None.
    case none
    /// This room, its timeline model and its composer.
    case room(RoomId, TimelineModel, ComposerController)
}

/// The main window's parts every session uses.
package struct SessionServices {
    /// The window's frame scheduler.
    package let scheduler: any FrameScheduling
    /// The window's timeline controller.
    package let timeline: TimelineViewController
    /// The window's content pane.
    package let pane: RoomPaneController
    /// The window's focus owners.
    package let focus: FocusCoordinator
    /// Accessibility notifications.
    package let poster: any AccessibilityPosting
    /// The continuous clock of pointer holds.
    package let clock: any InstantClock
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
    /// Hears every room the window shows, for Go › Back and Forward.
    package let visited: (HistoryEntry) -> Void
    /// The window's automatic download limit, which the account's image rows fetch under.
    package let downloadLimit: AutomaticDownloadLimit

    /// Parts from their values.
    package init(
        scheduler: any FrameScheduling, timeline: TimelineViewController, pane: RoomPaneController, focus: FocusCoordinator,
        poster: any AccessibilityPosting, clock: any InstantClock, locale: Locale, freshness: FreshnessBoard, warm: WarmTimelines,
        drafts: any DraftStoring, selection: SelectionStore, recording: any LaunchRecording, downloadLimit: AutomaticDownloadLimit,
        visited: @escaping (HistoryEntry) -> Void
    ) {
        self.scheduler = scheduler
        self.timeline = timeline
        self.pane = pane
        self.focus = focus
        self.poster = poster
        self.clock = clock
        self.locale = locale
        self.freshness = freshness
        self.warm = warm
        self.drafts = drafts
        self.selection = selection
        self.recording = recording
        self.downloadLimit = downloadLimit
        self.visited = visited
    }

    /// The timeline context of `surface`'s account.
    func context(for surface: AccountSurface) -> TimelineContext {
        TimelineContext(
            account: surface.key, ownUser: surface.account.userId, reader: surface.readers, feed: surface.feed, scheduler: scheduler,
            pagination: surface.pagination, events: surface.events, echoes: surface.echoes, freshness: freshness, warm: warm,
            formatter: TimeFormatter(calendar: .autoupdatingCurrent, locale: locale))
    }
}

/// Reports once that the timeline shows an event's row (PN-S40: the clicked event is rendered from the store).
///
/// It checks the table at frames while the timeline is still loading and stops when the row is shown or the
/// timeline shows rows without it, so it never keeps the display link running.
package final class EventShownWatch: FrameClient {
    /// Where frames come from.
    private let scheduler: any FrameScheduling
    /// The window's timeline.
    private let timeline: TimelineViewController
    /// The room.
    private let room: RoomId
    /// The event.
    private let event: EventId
    /// Called once when the row is shown.
    private let shown: () -> Void

    /// A watch for `event` of `room` in `timeline`.
    package init(scheduler: any FrameScheduling, timeline: TimelineViewController, room: RoomId, event: EventId, shown: @escaping () -> Void) {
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

    /// One frame: reports the row, waits for the window, or stops.
    package func frame(_ tick: FrameTick) {
        guard let model = timeline.model, model.room == room else {
            return
        }
        if timeline.displayed.contains(where: { $0.id == .item(.event(event)) }) {
            shown()
            return
        }
        switch model.content {
        case .loading:
            scheduler.requestFrame(for: self)
        case .loaded, .failedKeeping, .failed:
            if timeline.displayed.isEmpty || timeline.displayed.count != model.rows.count {
                scheduler.requestFrame(for: self)
            } else {
                Log.ui.notice("a navigation's event is not among the rows the store holds around it")
            }
        }
    }
}
