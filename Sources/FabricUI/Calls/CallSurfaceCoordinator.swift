package import FabricCore
package import AppKit
internal import FabricPresentation
package import FabricVoIP

/// What the coordinator builds its surfaces from.
package struct CallSurfaceDependencies {
    /// What a press asks for.
    package let actions: any CallActions
    /// The engine's pictures.
    package let surfaces: any CallVideoSurfaces
    /// The device menu.
    package let deviceMenu: CallDeviceMenu
    /// Where menus open.
    package let menus: any MenuPresenting
    /// The names of the other side.
    package let labels: any CallLabels
    /// Whether the app is frontmost.
    package let activity: any AppActivitySource
    /// Whether the surfaces are shown on screen.
    package let display: SurfaceDisplay
    /// Where the ring mirror sits now: over the main window's list pane, or the screen's corner.
    package let ringAnchor: () -> RingMirrorAnchor
    /// What the name capsule's press asks for until the app hands the coordinator its own (`showConversation`).
    package let showConversation: (RoomId) -> Void
    /// The clock the duration of a call is read on, when the surfaces show one.
    package let clock: OpenedClock?
    /// Where the call windows' frames are kept.
    package let windowFrames: any CallWindowFrames
    /// Whether a surface waits for its room's facts (`CallSurfaceCoordinator.update(_:for:)`) before it shows, so its
    /// name, Accept and Call Back never change under the user's pointer as the store is read: the app's coordinator
    /// does; one over facts alone draws at once.
    package let waitsForRoomFacts: Bool

    /// Dependencies from their parts.
    package init(
        actions: any CallActions, surfaces: any CallVideoSurfaces, deviceMenu: CallDeviceMenu, menus: any MenuPresenting,
        labels: any CallLabels, activity: any AppActivitySource, display: SurfaceDisplay, ringAnchor: @escaping () -> RingMirrorAnchor = { .screen },
        showConversation: @escaping (RoomId) -> Void = { _ in }, clock: OpenedClock? = nil, windowFrames: any CallWindowFrames = MemoryCallWindowFrames(),
        waitsForRoomFacts: Bool = false
    ) {
        self.actions = actions
        self.surfaces = surfaces
        self.deviceMenu = deviceMenu
        self.menus = menus
        self.labels = labels
        self.activity = activity
        self.display = display
        self.ringAnchor = ringAnchor
        self.showConversation = showConversation
        self.clock = clock
        self.windowFrames = windowFrames
        self.waitsForRoomFacts = waitsForRoomFacts
    }
}

/// Whether the call surfaces are put on screen: always in the app, never in the tests that build them to read
/// their controls.
nonisolated package enum SurfaceDisplay: Sendable, Equatable {
    /// Windows and panels are ordered to the front.
    case onScreen
    /// Windows and panels are built and kept off screen.
    case held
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
///
/// ```swift
/// let coordinator = CallSurfaceCoordinator(dependencies)
/// coordinator.follow(registry)
/// ```
package final class CallSurfaceCoordinator {
    /// What the surfaces are built from.
    private let dependencies: CallSurfaceDependencies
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
    /// When each room's call connected, on the dependencies' clock.
    private var connectedAt: [RoomId: ClockReading] = [:]
    /// The subscription to activity changes.
    private var observation: ActivityObservation?
    /// The registry follower and the other tasks of the coordinator.
    private let tasks = ModelTasks()
    /// What each room's state says, as the app last read it.
    private var roomFacts: [RoomId: CallRoomFacts] = [:]
    /// What the name capsule's press asks for: the call's conversation in the main window, switching its account first.
    package var showConversation: (RoomId) -> Void
    /// The visible frame of the main window's screen, where call windows first open; `nil` without a main window.
    package var screen: () -> CGRect? = { nil }

    /// The names of the call surfaces: the peer's name from the room's facts, then the dependencies' labels.
    private var labels: any CallLabels {
        RoomFactsLabels(names: { [weak self] room in self?.roomFacts[room]?.peerName }, fallback: dependencies.labels)
    }

    /// A coordinator that reads the app's activity from `dependencies`.
    package init(_ dependencies: CallSurfaceDependencies) {
        self.dependencies = dependencies
        showConversation = dependencies.showConversation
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

    /// The call window of `room`.
    package func window(for room: RoomId) -> CallWindowController? {
        windows[room]
    }

    /// The ring panel of `room`.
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

    /// Takes what `room`'s state says now and redraws its surfaces when it changed.
    package func update(_ next: CallRoomFacts, for room: RoomId) {
        guard roomFacts[room] != next else {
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
        apply(CallFacts(snapshot, after: facts[snapshot.call.room]))
    }

    /// Takes the facts of a session change: remembers them and applies the surfaces the plan wants.
    package func apply(_ next: CallFacts) {
        let room = next.room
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
        case .connected, .reconnecting:
            if connectedAt[room] == nil {
                connectedAt[room] = dependencies.clock?.now
            }
        case .preparing, .calling, .incoming, .answering, .connecting, .ended:
            connectedAt[room] = nil
        }
        reconcile()
    }

    /// The time since the call of `room` connected, on the dependencies' clock.
    package func connectedFor(in room: RoomId) -> Duration? {
        guard let since = connectedAt[room], let now = dependencies.clock?.now else {
            return nil
        }
        return since.duration(to: now)
    }

    /// Opens the call window of `room` again after the user closed it (the "Call Window" menu item, a
    /// notification's open action).
    package func reopen(_ room: RoomId) {
        closed.remove(room)
        reconcile()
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
        for room in windows.keys where !wanted.contains(room) {
            closeWindow(of: room)
        }
        for room in wanted {
            guard let current = facts[room], isReady(room) else {
                continue
            }
            show(CallWindowContent(current, connectedFor: connectedFor(in: room), callBack: roomFacts[room]?.placing ?? false))
        }
        for room in rings.keys where !plan.rings.contains(room) {
            rings[room]?.dismiss()
            rings[room] = nil
        }
        for room in plan.rings {
            guard let ringing = facts[room], isReady(room) else {
                continue
            }
            let read = roomFacts[room]
            ring(RingMirrorContent(ringing, account: read?.account, answerable: read?.answering ?? true))
        }
    }

    /// Whether the surfaces of `room` can show: its facts are read, or the coordinator does not wait for them.
    private func isReady(_ room: RoomId) -> Bool {
        !dependencies.waitsForRoomFacts || roomFacts[room] != nil
    }

    /// Forgets everything about the call of `room`.
    private func forget(_ room: RoomId) {
        facts[room] = nil
        roomFacts[room] = nil
        retained.remove(room)
        closed.remove(room)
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
            menus: dependencies.menus, labels: labels, showConversation: { [weak self] room in self?.showConversation(room) })
        let placement = CallWindowPlacement(frames: dependencies.windowFrames, screen: { [weak self] in self?.screen() })
        let window = CallWindowController(room: room, callViewController: controller, placement: placement) { [weak self] closedRoom in
            self?.windowClosed(closedRoom)
        }
        windows[room] = window
        window.present(dependencies.display)
    }

    /// Opens the ring panel of a call, or shows its new content in the panel already open.
    private func ring(_ content: RingMirrorContent) {
        let room = content.facts.room
        let name = labels.name(of: content.facts.counterpart, in: room)
        let face = labels.avatar(of: content.facts.counterpart, in: room)
        if let open = rings[room] {
            open.apply(content, name: name, face: face)
            return
        }
        let actions = dependencies.actions
        let tasks = tasks
        let panel = RingMirrorPanel(content: content, name: name, face: face) { control in
            switch control {
            case .answer: tasks.spawn { await actions.answer(in: room) }
            case .decline: tasks.spawn { await actions.decline(in: room) }
            case .microphone, .camera, .screenShare, .more, .hangUp, .close, .callBack: return
            }
        }
        rings[room] = panel
        switch dependencies.display {
        case .onScreen: panel.place(dependencies.ringAnchor())
        case .held: break
        }
        panel.present(dependencies.display)
    }

    /// Takes a window away when the plan no longer has it; its close is not the user's.
    private func closeWindow(of room: RoomId) {
        guard let window = windows.removeValue(forKey: room) else {
            return
        }
        closing.insert(room)
        window.close()
        closing.remove(room)
    }

    /// The user closed a call window: an ended call is forgotten, a call in progress keeps going without a
    /// window until `reopen`.
    private func windowClosed(_ room: RoomId) {
        guard !closing.contains(room) else {
            return
        }
        windows[room] = nil
        if retained.contains(room) {
            forget(room)
        } else {
            closed.insert(room)
        }
        reconcile()
    }
}
