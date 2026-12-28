package import AppKit
package import FabricCore
package import FabricPlatform
internal import FabricPresentation
package import FabricVoIP

/// What the coordinator builds its surfaces from.
package struct CallSurfaceDependencies {
    /// What a press asks for.
    package let actions: any CallActions
    /// The engine's pictures.
    package let surfaces: any CallVideoSurfaces
    package let deviceMenu: CallDeviceMenu
    /// Reads local capture availability without opening the camera.
    package let cameraUnavailable: () -> Bool
    /// Where menus open.
    package let menus: any MenuPresenting
    /// The names of the other side.
    package let labels: any CallLabels
    /// Whether the app is frontmost.
    package let activity: any AppActivitySource
    /// Whether the surfaces are shown on screen.
    package let display: SurfaceDisplay
    /// Where the ring mirror sits until the app hands the coordinator its own (`ringAnchor`): over the main window's list
    /// pane, or the screen's corner.
    package let ringAnchor: () -> RingMirrorAnchor
    /// What the name capsule's press asks for until the app hands the coordinator its own (`showConversation`).
    package let showConversation: (RoomId) -> Void
    /// The time a call's duration is read on and ticks on each second, when the surfaces show one.
    package let time: TimeSource?
    /// Where the call windows' frames are kept.
    package let windowFrames: any CallWindowFrames
    /// Whether a surface waits for its room's facts (`CallSurfaceCoordinator.update(_:for:)`) before it shows, so its
    /// name, Accept and Call Back never change under the user's pointer as the store is read: the app's coordinator
    /// does; one over facts alone draws at once.
    package let waitsForRoomFacts: Bool
    /// Where the call window's alert shows: a sheet on screen, recorded while the display is held.
    package let alerts: any CallAlertPresenting
    /// Where the call window's failure texts are announced.
    package let poster: any AccessibilityPosting
    /// The display the run asks windows to open on (`WindowScreenPlacement`): where a call window opens and the ring
    /// mirror sits at `.screen` while no main window gives its screen.
    package let runScreen: WindowScreenPlacement

    /// Dependencies from their parts.
    package init(
        actions: any CallActions, surfaces: any CallVideoSurfaces, deviceMenu: CallDeviceMenu, menus: any MenuPresenting,
        labels: any CallLabels, activity: any AppActivitySource, display: SurfaceDisplay, ringAnchor: @escaping () -> RingMirrorAnchor = { .screen },
        showConversation: @escaping (RoomId) -> Void = { _ in }, time: TimeSource? = nil, windowFrames: any CallWindowFrames = MemoryCallWindowFrames(),
        waitsForRoomFacts: Bool = false, alerts: (any CallAlertPresenting)? = nil, poster: any AccessibilityPosting = SystemAccessibilityPoster(),
        runScreen: WindowScreenPlacement = .process, cameraUnavailable: @escaping () -> Bool = { false }
    ) {
        self.poster = poster
        self.runScreen = runScreen
        self.actions = actions
        self.surfaces = surfaces
        self.deviceMenu = deviceMenu
        self.cameraUnavailable = cameraUnavailable
        self.menus = menus
        self.labels = labels
        self.activity = activity
        self.display = display
        self.ringAnchor = ringAnchor
        self.showConversation = showConversation
        self.time = time
        self.windowFrames = windowFrames
        self.waitsForRoomFacts = waitsForRoomFacts
        self.alerts =
            alerts
            ?? {
                switch display {
                case .onScreen, .amongOwnWindows: SheetCallAlerts()
                case .held, .rehearsed: RecordedCallAlerts()
                }
            }()
    }
}

/// Whether and how the call surfaces are put on screen: in front of every application in the shipping app, among the
/// app's own windows in a bundle assembled for a test suite, never in the tests that build them to read their controls.
nonisolated package enum SurfaceDisplay: Sendable, Equatable {
    /// Windows and panels are ordered to the front of every application's windows (`orderFrontRegardless`), without
    /// taking the keyboard: the shipping app, where a call that starts or rings comes to the front of whatever is open.
    case onScreen
    /// Windows and panels go on screen among the app's own windows (`orderFront`) at the normal window level, never above
    /// another application's, as a test copy's main window does: a bundle assembled for a test suite
    /// (`AppDevices.silent`), which runs while a person works at the Mac, so nothing it shows lands over their work. The
    /// call window and the ring mirror are floating panels in the shipping app; a floating level would lift them over
    /// every application's normal windows whatever the ordering, so here they take the normal level.
    case amongOwnWindows
    /// Windows and panels are built and kept off screen.
    case held
    /// Windows and panels make their entrance as on screen (the ring card's start, fade and travel) but are never ordered
    /// on screen: the tests that read an entrance.
    case rehearsed

    /// Whether windows and panels go on screen.
    package var isOnScreen: Bool {
        switch self {
        case .onScreen, .amongOwnWindows: true
        case .held, .rehearsed: false
        }
    }

    /// Orders `window` on screen as this display does; a held display leaves it off screen.
    @MainActor
    package func order(_ window: NSWindow?) {
        switch self {
        case .onScreen: window?.orderFrontRegardless()
        case .amongOwnWindows:
            (window as? NSPanel)?.isFloatingPanel = false
            window?.level = .normal
            window?.orderFront(nil)
        case .held, .rehearsed: break
        }
    }
}

/// Shows and updates the call window and the ring mirror from the registry's session snapshots (ES 1.6.7).
///
/// The coordinator keeps the latest `CallFacts` of every room, asks `CallSurfacePlan` which surfaces belong on
/// screen, and applies that plan: it creates a call window for a call that holds the device's attention, updates
/// open windows in place, mirrors a ring in the ring mirror, and takes surfaces away when the
/// plan no longer has them. Windows and panels never own a session; the coordinator's own tasks end with it, and
/// nothing it holds can keep a call alive (V4).
///
/// What the surfaces draw from the room's state (the peer's name, Accept, Call Back, the account's name on the mirror)
/// comes from `CallRoomFacts` the app reads at every commit and hands to `update(_:for:)`; a change redraws the open
/// window and mirror in place. A ring's kind follows the invite: a call placed by sharing rings as "Screen Sharing".
/// Facts are kept only for the rooms whose calls the coordinator follows, so a reading that returns after its call was
/// forgotten is dropped; a call the coordinator starts following asks for its room's facts (`needsRoomFacts`).
///
/// It also works out what the main window draws for the calls (3.25.2): the call the account follows and its status
/// (`inCallItem`) and, while the call window is minimised or closed, the docked call bar (`capsule`). While a call is
/// connected the duration ticks each second on the dependencies' time, redrawing the window's status line and the bar's
/// label; `changed` tells the main window after every change.
///
/// ```swift
/// let coordinator = CallSurfaceCoordinator(dependencies)
/// coordinator.follow(registry)
/// ```
package final class CallSurfaceCoordinator {
    /// What the surfaces are built from.
    private let dependencies: CallSurfaceDependencies

    /// Where the call windows' alert shows.
    package var alerts: any CallAlertPresenting {
        dependencies.alerts
    }
    /// The latest facts of each room's session.
    private var facts: [RoomId: CallFacts] = [:]
    /// The rooms of ended calls whose window the user has not closed.
    private var retained: Set<RoomId> = []
    /// The rooms whose call window the user closed while the call goes on.
    private var closed: Set<RoomId> = []
    /// Whether the app is frontmost.
    private var app: AppActivity
    /// The open call windows.
    private var windows: [RoomId: CallWindowController] = [:]
    /// The rooms whose window the coordinator is closing itself.
    private var closing: Set<RoomId> = []
    /// The open ring panels.
    private var rings: [RoomId: RingMirrorPanel] = [:]
    /// The calls whose ring VoiceOver was told of, by room: each ring is announced once, not again when its mirror
    /// returns after Fabric was in the background or when its content changes.
    private var announced: [RoomId: CallID] = [:]
    /// When each room's call connected, on the dependencies' clock, moved later by every time it spent reconnecting, so
    /// its duration counts connected time only.
    private var connectedAt: [RoomId: ClockReading] = [:]
    /// When each reconnecting call lost its connection: its duration is held there until it connects again, and then
    /// goes on from where it stopped (3.25.4).
    private var reconnectingSince: [RoomId: ClockReading] = [:]
    /// The clock of the dependencies' time.
    private let clock: OpenedClock?
    /// Whether the duration's ticker runs.
    private var ticking = false
    /// The rooms whose call window the user minimised.
    private var minimised: Set<RoomId> = []
    /// The subscription to activity changes.
    private var observation: ActivityObservation?
    /// The registry follower and the other tasks of the coordinator.
    private let tasks = ModelTasks()
    /// What each room's state says, as the app last read it.
    private var roomFacts: [RoomId: CallRoomFacts] = [:]
    /// The photos requested by this account's active call surfaces.
    private var people: TimelinePeoplePhotos?
    /// How the account stands towards its rings: whether it can send and is online, as the app last handed it over.
    package private(set) var standing = RingStanding.ready
    /// What the name capsule's press asks for: the call's conversation in the main window, switching its account first.
    package var showConversation: (RoomId) -> Void
    /// App-owned recovery routes originating in the call window.
    package var openCameraPrivacy: (() -> Void)?
    package var verifyPeer: ((UserId, String, RoomId) -> Void)?
    /// The visible frame of the main window's screen, where call windows first open; `nil` without a main window.
    package var screen: () -> CGRect? = { nil }
    /// Where the ring mirror sits now: the foot of the main window's list pane, or the screen's corner (3.25.3).
    package var ringAnchor: () -> RingMirrorAnchor
    /// The app's common ring stack when the coordinator is attached to its main window.
    package var placeRingsInScene: () -> Bool = { false }
    /// Asks the app for the facts of a room whose call the coordinator starts following.
    package var needsRoomFacts: (RoomId) -> Void = { _ in }
    /// Told after every change of what the surfaces show, each second of a connected call's duration included.
    package var changed: () -> Void = {}
    /// Whether the account whose calls the coordinator shows left (`shutDown()`): no surface opens again.
    package private(set) var isShutDown = false

    /// The names and photos of a call's participants.
    private func labels(in room: RoomId) -> any CallLabels {
        RoomFactsLabels(
            names: { [weak self] room in self?.roomFacts[room]?.peerName },
            pictures: { [weak self] counterpart, room in
                guard let self, case .user(let user) = counterpart, let facts = self.roomFacts[room], facts.peer == user else {
                    return nil
                }
                return self.picture(of: facts.peerPhoto)
            },
            ownPicture: { [weak self] in self?.picture(of: self?.roomFacts[room]?.ownPhoto) },
            fallback: dependencies.labels)
    }

    /// The decoded picture of one call participant.
    private func picture(of uri: MxcUri?) -> AvatarContent? {
        uri.flatMap { people?.images[PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.introPixels)] }.map(AvatarContent.photo)
    }

    /// Uses the account's avatar source and redraws the call surfaces when a photo arrives.
    package func useAvatars(_ source: any RoomAvatarImages) {
        people?.releaseAll()
        let people = TimelinePeoplePhotos(source: source)
        people.onPhoto = { [weak self] _ in self?.reconcile() }
        self.people = people
        reconcile()
    }

    /// A coordinator that reads the app's activity from `dependencies`.
    package init(_ dependencies: CallSurfaceDependencies) {
        self.dependencies = dependencies
        showConversation = dependencies.showConversation
        ringAnchor = dependencies.ringAnchor
        clock = dependencies.time.map { OpenedClock.continuous(of: $0) }
        app = dependencies.activity.current
        observation = dependencies.activity.observe { [weak self] activity in
            self?.activityChanged(activity)
        }
    }

    /// The rooms that have a call window now, in room order.
    package var windowRooms: [RoomId] {
        windows.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// The rooms whose ring is mirrored in a panel now, in room order.
    package var ringRooms: [RoomId] {
        rings.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// The rooms whose call rings for the user now, in room order: a presented invite not yet answered or declined.
    /// Window › Answer Call and Decline Call act on the first the window prefers, as `response(for:)` offers.
    package var ringingRooms: [RoomId] {
        facts.values.filter(\.isRinging).map(\.room).sorted { $0.rawValue < $1.rawValue }
    }

    /// What a call ringing for the user in `room` offers (`RingResponse`): the room's answering fact as last read, and the
    /// account's standing. The mirror's Join and Not Now, the header's Join pill and Window › Answer Call and Decline Call
    /// all read this, so none offers what another refuses.
    package func response(for room: RoomId) -> RingResponse {
        let video = facts[room].map(RingKind.init) == .video
        return RingResponse(answering: roomFacts[room]?.answering, standing: standing, video: video)
    }

    /// Takes how the account stands now and redraws the rings when it changed: a lock, a suspension, a sign-in that ended
    /// or a lost network path takes Join and Not Now away or disables Join at once, with no new ring.
    package func update(_ next: RingStanding) {
        guard next != standing else {
            return
        }
        standing = next
        reconcile()
    }

    package func window(for room: RoomId) -> CallWindowController? {
        windows[room]
    }

    package func ringPanel(for room: RoomId) -> RingMirrorPanel? {
        rings[room]
    }

    /// The rooms whose calls the coordinator follows (ringing, under way, or ended in a window still open), in room
    /// order: the rooms whose facts the app reads.
    package var callRooms: [RoomId] {
        facts.keys.sorted { $0.rawValue < $1.rawValue }
    }

    /// What `room`'s state says, as the app last handed it over.
    package func roomFacts(of room: RoomId) -> CallRoomFacts? {
        roomFacts[room]
    }

    /// Takes what `room`'s state says now and redraws its surfaces when it changed. Facts of a room whose call the
    /// coordinator no longer follows are dropped: a reading that returns after a ring ended without a window would
    /// otherwise make the next call there draw this one's name, Accept and Call Back before its own reading.
    package func update(_ next: CallRoomFacts, for room: RoomId) {
        guard facts[room] != nil, roomFacts[room] != next else {
            return
        }
        roomFacts[room] = next
        reconcile()
    }

    /// Follows `registry` for the coordinator's lifetime: the sessions that exist now, then every change.
    package func follow(_ registry: CallSessionRegistry) {
        tasks.spawn { [weak self] in
            let updates = await registry.updates()
            for snapshot in await registry.sessions() {
                self?.apply(snapshot)
            }
            for await snapshot in updates {
                self?.apply(snapshot)
            }
        }
    }

    /// Takes one session change.
    package func apply(_ snapshot: CallSessionSnapshot) {
        let unavailable = dependencies.cameraUnavailable()
        apply(CallFacts(snapshot, after: facts[snapshot.call.room], cameraUnavailable: unavailable))
    }

    /// Takes the facts of a session change: remembers them and applies the surfaces the plan wants. After `shutDown()`
    /// nothing is taken.
    package func apply(_ next: CallFacts) {
        guard !isShutDown else {
            return
        }
        let room = next.room
        let followed = facts[room] != nil
        switch next.stage {
        case .ended:
            if windows[room] != nil {
                retained.insert(room)
                facts[room] = next
            } else {
                forget(room)
            }
        case .preparing, .calling, .incoming, .answering, .connecting, .connected, .reconnecting:
            retained.remove(room)
            facts[room] = next
        }
        switch next.stage {
        case .connected:
            if connectedAt[room] == nil {
                connectedAt[room] = clock?.now
            }
            if let lost = reconnectingSince.removeValue(forKey: room), let since = connectedAt[room], let now = clock?.now {
                connectedAt[room] = since.advanced(by: lost.duration(to: now))
            }
        case .reconnecting:
            if connectedAt[room] == nil {
                connectedAt[room] = clock?.now
            }
            if reconnectingSince[room] == nil {
                reconnectingSince[room] = clock?.now
            }
        case .preparing, .calling, .incoming, .answering, .connecting, .ended:
            connectedAt[room] = nil
            reconnectingSince[room] = nil
        }
        if !followed, facts[room] != nil {
            needsRoomFacts(room)
        }
        reconcile()
        tickWhileConnected()
    }

    /// The account whose calls the coordinator shows left (signed out or removed, 3.19): every call window and ring
    /// panel closes now, what the coordinator knew of each call is forgotten, and no surface opens again, whatever the
    /// registry reports later (the account's calls end through `AccountCalls`, not here).
    package func shutDown() {
        isShutDown = true
        for room in windowRooms {
            closeWindow(of: room)
        }
        for panel in rings.values {
            panel.dismiss()
        }
        rings = [:]
        facts = [:]
        roomFacts = [:]
        people?.releaseAll()
        people = nil
        retained = []
        closed = []
        minimised = []
        connectedAt = [:]
        reconnectingSince = [:]
        changed()
    }

    /// How long the call of `room` has been connected, on the dependencies' clock: held while it reconnects.
    package func connectedFor(in room: RoomId) -> Duration? {
        guard let since = connectedAt[room], let now = clock?.now else {
            return nil
        }
        return since.duration(to: reconnectingSince[room] ?? now)
    }

    /// Opens the call window of `room` again after the user closed it, or brings it back from the Dock (the "Call
    /// Window" menu item, the in-call item, the call capsule's avatar, a notification's open action).
    package func reopen(_ room: RoomId) {
        closed.remove(room)
        if minimised.contains(room), let window = windows[room] {
            window.bringBack(dependencies.display)
        }
        reconcile()
    }

    /// Whether the call in `room` has negotiated video in either direction (the large window's call), so the header's
    /// in-call button draws `video.fill` (3.25.1); nil without a call there.
    package func hasVideo(in room: RoomId) -> Bool? {
        facts[room].map { CallWindowContent.layout(of: $0) == .video }
    }

    /// What the in-call item reads now (3.25.2): the account's call that rings for the peer, connects, is live or held,
    /// else one that rings for the user where the room lets the user answer; `nil` with neither.
    package var inCallItem: InCallItemContent? {
        let sorted = facts.values.sorted { $0.room.rawValue < $1.room.rawValue }
        if let call = sorted.first(where: \.isInCall) {
            // A hold or resume the other side has not answered reads as the duration, never "On Hold" (3.25.8).
            let held: Bool =
                switch CallWindowContent.held(of: call.streams) {
                case .local, .remote: true
                case .holding, .resuming, nil: false
                }
            let label: InCallLabel =
                switch call.stage {
                case .preparing, .calling: .calling
                case .answering, .connecting, .incoming: .connecting
                case .connected, .reconnecting: held ? .onHold : .duration(connectedFor(in: call.room) ?? .zero)
                case .ended: .connecting
                }
            return InCallItemContent(room: call.room, label: label, peer: labels(in: call.room).name(of: call.counterpart, in: call.room))
        }
        let ringing = sorted.first { $0.isRinging && roomFacts[$0.room]?.answering == true }
        return ringing.map { call in
            InCallItemContent(room: call.room, label: .join, peer: labels(in: call.room).name(of: call.counterpart, in: call.room))
        }
    }

    /// What the call capsule shows now (3.25.2): the call the in-call item follows with any label but Join, while its
    /// window is minimised or closed; `nil` otherwise.
    package var capsule: CallCapsuleContent? {
        dockedCall(showPeer: true)
    }

    /// Another account can still end the call or stop sharing, without naming the peer in that workspace.
    package func dockedCall(showPeer: Bool) -> CallCapsuleContent? {
        guard let item = inCallItem, item.label != .join, let call = facts[item.room], closed.contains(item.room) || minimised.contains(item.room)
        else {
            return nil
        }
        let status: String
        let held = CallWindowContent.held(of: call.streams)
        if case .connected = call.stage, held == nil {
            let mic = call.microphone == .muted ? CallStrings.micMuted : CallStrings.micLive
            status = CallWindowContent.tiles(of: call).contains(.selfCamera) ? mic + " · " + CallStrings.cameraLive : mic
        } else {
            let line = CallWindowContent.statusLine(of: call.stage, held: held, connectedFor: nil)
            status = !showPeer && line == .peerHeld ? CallStrings.onHold : line.text(name: item.peer)
        }
        return CallCapsuleContent(room: item.room, name: showPeer ? item.peer : nil, duration: item.title, status: status, sharing: call.streams.sharing)
    }

    /// The dock only stops an active share. No repeated or late press can start capture.
    package func capsulePressed(_ control: CallControl) {
        guard let content = capsule else {
            return
        }
        let room = content.room
        let actions = dependencies.actions
        switch control {
        case .more:
            reopen(room)
        case .hangUp:
            tasks.spawn { await actions.hangUp(in: room) }
        case .screenShare:
            guard content.sharing, let call = facts[room]?.call else { return }
            tasks.spawn { [weak self] in
                guard let current = self?.facts[room], current.call == call, current.streams.sharing else { return }
                _ = await actions.setSharing(false, in: room)
            }
        case .microphone, .camera, .answer, .decline, .close, .callBack:
            return
        }
    }

    /// Runs the duration's ticker while a call is connected: at each whole second since a call connected, the window's
    /// status line, the in-call item and the capsule are redrawn. It ends once no call is connected, and on a manual
    /// clock it is a tracked task, so a test reads the redraw right after moving the clock.
    private func tickWhileConnected() {
        guard !ticking, let clock, let activity = dependencies.time?.activity, !connectedAt.isEmpty else {
            return
        }
        ticking = true
        tasks.spawn(tracked: activity, "calls.duration") { [weak self] in
            while let next = self?.nextTick() {
                do {
                    try await clock.sleep(until: next)
                } catch {
                    break
                }
                self?.reconcile()
            }
            self?.ticking = false
        }
    }

    /// The next whole second since a connected call connected, the earliest over the calls; `nil` with none connected.
    private func nextTick() -> ClockReading? {
        guard let now = clock?.now else {
            return nil
        }
        return connectedAt.filter { reconnectingSince[$0.key] == nil }.values.map { since in
            since.advanced(by: .seconds(since.duration(to: now).components.seconds + 1))
        }.min { $0 < $1 }
    }

    /// The app became active or inactive: a ring is mirrored only while it is active.
    private func activityChanged(_ activity: AppActivity) {
        app = activity
        reconcile()
    }

    /// Makes the surfaces on screen match the plan.
    private func reconcile() {
        let plan = CallSurfacePlan(sessions: Array(facts.values), retained: retained, hidden: closed, app: app)
        let wanted = plan.windows
        let addresses = roomFacts.values.flatMap { facts in [facts.peerPhoto, facts.ownPhoto].compactMap(\.self) }
        people?.want(Set(addresses.map { PersonPhoto(uri: $0, pixels: TimelinePeoplePhotos.introPixels) }))
        for room in windows.keys where !wanted.contains(room) {
            closeWindow(of: room)
        }
        for room in wanted {
            guard let current = facts[room], isReady(room) else {
                continue
            }
            let anotherCall = facts.values.contains { $0.room != room && ($0.isRinging || $0.isInCall) }
            show(CallWindowContent(current, connectedFor: connectedFor(in: room), callBack: roomFacts[room]?.placing ?? false, anotherCall: anotherCall))
        }
        // A ring that offers neither button (an account that cannot send) draws no mirror: it would be a card with
        // nothing the server could honour.
        let shownRings = plan.rings.filter { !response(for: $0).offersNothing }
        for room in rings.keys where !shownRings.contains(room) {
            rings[room]?.dismiss()
            rings[room] = nil
        }
        var arrived: [(RingMirrorContent, UserText, RingMirrorPanel)] = []
        for room in shownRings {
            guard let ringing = facts[room], isReady(room) else { continue }
            let content = RingMirrorContent(ringing, account: roomFacts[room]?.account, response: response(for: room))
            if let (panel, name) = ring(content) {
                arrived.append((content, name, panel))
            }
        }
        if !placeRingsInScene() { placeRings() }
        for (content, name, panel) in arrived {
            announce(content, name: name, from: panel)
        }
        changed()
    }

    /// Whether the surfaces of `room` can show: its facts are read, or the coordinator does not wait for them.
    private func isReady(_ room: RoomId) -> Bool {
        !dependencies.waitsForRoomFacts || roomFacts[room] != nil
    }

    /// Forgets everything about the call of `room`.
    private func forget(_ room: RoomId) {
        facts[room] = nil
        announced[room] = nil
        roomFacts[room] = nil
        retained.remove(room)
        closed.remove(room)
        minimised.remove(room)
    }

    /// Opens the window of a call or updates it in place.
    private func show(_ content: CallWindowContent) {
        let room = content.facts.room
        if let open = windows[room] {
            open.apply(content)
            return
        }
        let controller = CallViewController(
            content: content, actions: dependencies.actions, surfaces: dependencies.surfaces, deviceMenu: dependencies.deviceMenu,
            menus: dependencies.menus, labels: labels(in: room), alerts: dependencies.alerts, poster: dependencies.poster, time: dependencies.time,
            showConversation: { [weak self] room in self?.showConversation(room) })
        controller.openCameraPrivacy = openCameraPrivacy
        controller.verifyPeer = verifyPeer
        let placement = CallWindowPlacement(frames: dependencies.windowFrames, screen: { [weak self] in self?.screen() }, runScreen: dependencies.runScreen)
        let window = CallWindowController(room: room, callViewController: controller, placement: placement) { [weak self] closedRoom in
            self?.windowClosed(closedRoom)
        }
        window.minimisedChanged = { [weak self] room, minimised in
            self?.minimisedChanged(room, minimised)
        }
        windows[room] = window
        window.present(dependencies.display)
    }

    /// Opens the ring panel of a call, or shows its new content in the panel already open.
    private func ring(_ content: RingMirrorContent) -> (RingMirrorPanel, UserText)? {
        let room = content.facts.room
        let labels = labels(in: room)
        let name = labels.name(of: content.facts.counterpart, in: room)
        let face = labels.avatar(of: content.facts.counterpart, in: room)
        if let open = rings[room], open.row.content.facts.call == content.facts.call {
            open.apply(content, name: name, face: face)
            return nil
        }
        rings.removeValue(forKey: room)?.dismiss()
        let actions = dependencies.actions
        let tasks = tasks
        let call = CallKey(room: room, call: content.facts.call)
        let panel = RingMirrorPanel(content: content, name: name, face: face, runScreen: dependencies.runScreen) { control in
            switch control {
            case .answer, .camera: tasks.spawn { await actions.answer(call, withCamera: control == .camera) }
            case .decline: tasks.spawn { await actions.decline(in: room) }
            case .microphone, .screenShare, .more, .hangUp, .close, .callBack: return
            }
        }
        rings[room] = panel
        return (panel, name)
    }

    /// Tells VoiceOver once that a call rings, who calls and how ("Voice call from Ava Chen", 3.25.3), at high priority
    /// so a person typing elsewhere hears it at once: the mirror is a panel VoiceOver does not move to by itself.
    private func announce(_ content: RingMirrorContent, name: UserText, from panel: RingMirrorPanel) {
        let room = content.facts.room
        let call = content.facts.call
        guard announced[room] != call, let element = panel.panel.contentView else {
            return
        }
        announced[room] = call
        dependencies.poster.announce(content.kind.announcement(name), priority: .high, from: element)
    }

    /// Places this account's cards in room order, with the preferred room first, and returns the next unoccupied slot.
    @discardableResult
    package func placeRings(at anchor: RingMirrorAnchor? = nil, startingAt slot: Int = 0, preferredRoom: RoomId? = nil) -> Int {
        guard !rings.isEmpty else { return slot }
        let anchor = anchor ?? ringAnchor()
        let ordered = ringRooms
        let preferred = preferredRoom.flatMap { rings[$0] == nil ? nil : $0 }
        let rooms = preferred.map { room in [room] + ordered.filter { $0 != room } } ?? ordered
        for (index, room) in rooms.enumerated() {
            guard let panel = rings[room] else { continue }
            panel.place(anchor, slot: slot + index, display: dependencies.display)
            panel.present(dependencies.display)
        }
        return slot + rooms.count
    }

    /// Takes a window away when the plan no longer has it; its close is not the user's.
    private func closeWindow(of room: RoomId) {
        guard let window = windows.removeValue(forKey: room) else {
            return
        }
        closing.insert(room)
        window.close()
        closing.remove(room)
        minimised.remove(room)
    }

    /// The user minimised the window of `room`, or brought it back: the capsule follows.
    private func minimisedChanged(_ room: RoomId, _ isMinimised: Bool) {
        guard windows[room] != nil else {
            return
        }
        if isMinimised {
            minimised.insert(room)
        } else {
            minimised.remove(room)
        }
        reconcile()
    }

    /// The user closed a call window: an ended call is forgotten, a call in progress keeps going without a
    /// window until `reopen`.
    private func windowClosed(_ room: RoomId) {
        guard !closing.contains(room) else {
            return
        }
        windows[room] = nil
        minimised.remove(room)
        if retained.contains(room) {
            forget(room)
        } else {
            closed.insert(room)
        }
        reconcile()
    }
}
