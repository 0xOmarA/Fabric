internal import FabricAccount
package import FabricAPI
internal import FabricCallMedia
package import FabricCore
package import FabricPresentation
internal import FabricRuntime
internal import FabricStore
internal import FabricSync
package import FabricUI
package import FabricVoIP
internal import os

/// The calls of one account in the app role (ES 1.6.1, 1.6.4, 1.6.7; UI role only): its `CallSessionRegistry` over the
/// process's media engine, the signalling sends on each call's lane (`RoomCallSignals`), the intake of the call events
/// the store receives (`CallIntake`), the TURN cache, and the call window and ring mirror (`CallSurfaceCoordinator`)
/// over the registry's snapshots.
///
/// Building the parts creates no WebRTC factory (the engine creates it when a call is first prepared), so they can
/// exist before the first frame; `runner` is what runs after it, in the composition's task tree. Calls are offered in
/// rooms with exactly two joined members, the account's user and one other (ES 1.6.1), and placed to that user.
///
/// ```swift
/// let calls = AccountCalls(surface: surface, media: parts.calls.media(), display: .onScreen, time: environment.time, sender: sender,
///                          recording: recording, start: await CallIntake.start(of: surface.readers))
/// group.addTask { await calls.runner.run() }
/// try await calls.start(.voice, in: room)
/// ```
package final class AccountCalls {
    /// The account's call sessions.
    package let registry: CallSessionRegistry
    /// The signalling sends.
    package let signals: RoomCallSignals
    /// The call event intake.
    package let intake: CallIntake
    /// What the call window's controls ask of the registry.
    package let actions: RegistryCallActions
    /// The call window and ring mirror.
    package let coordinator: CallSurfaceCoordinator
    /// The camera the next call uses.
    package let devices = CallDeviceChoice()
    /// Whether the account's calls ask for TURN credentials: a guest's never do (ES 1.4.7), so its calls use direct paths
    /// only and its token never meets the coordinator's guest refusal for `/voip/turnServer`.
    package let turnRequests: TurnRequests
    /// The live sessions by room, as the registry last reported them.
    package private(set) var live: [RoomId: CallSessionSnapshot] = [:]
    /// Called after every session change, so the window's call items follow the calls (DESIGN.md 3.29).
    package var changed: () -> Void = {}
    /// The account's user.
    private let user: UserId
    /// The account's reader pool.
    private let readers: ReaderPool
    /// Where call phase changes are reported.
    private let recording: any LaunchRecording
    /// Follows the registry.
    private let tasks = ModelTasks()

    /// The calls of `surface`'s account over `media`, showing their surfaces as `display` says, reporting phases to
    /// `recording`, taking call events from `start` on (`CallIntake.start(of:)`); TURN credentials come through `sender`.
    package init(
        surface: AccountSurface, media: CallMediaParts, display: SurfaceDisplay, time: TimeSource, sender: any RequestSender,
        recording: any LaunchRecording, start: CallIntakeStart
    ) {
        user = surface.account.userId
        readers = surface.readers
        self.recording = recording
        turnRequests =
            switch surface.account.access {
            case .member: .asked
            case .guest, .unknown: .never
            }
        let turn = TurnCredentialCache(sender: sender, account: surface.key, time: time, requests: turnRequests)
        signals = RoomCallSignals(commands: surface.commands, readers: surface.readers, feed: surface.feed)
        registry = CallSessionRegistry(ownUser: surface.account.userId, engine: media.engine, sender: signals, iceServers: turn, time: time)
        intake = CallIntake(readers: surface.readers, feed: surface.feed, registry: registry, turn: turn, time: time, start: start)
        actions = RegistryCallActions(registry: registry, devices: devices)
        coordinator = CallSurfaceCoordinator(
            CallSurfaceDependencies(
                actions: actions, surfaces: media.surfaces, deviceMenu: CallDeviceMenu(listing: SystemCameras(), choice: devices),
                menus: PopUpMenuPresenter(), labels: UserIdLabels(), activity: ApplicationActivity(), display: display))
        coordinator.follow(registry)
        follow()
    }

    /// What runs after the first frame: the registry's own work, the intake and the signalling follower.
    package var runner: AccountCallRunner {
        AccountCallRunner(registry: registry, intake: intake, signals: signals)
    }

    /// Whether a call is placed, answered or held anywhere on the account (only one can be, ES 1.6.4).
    package var hasActiveCall: Bool {
        live.values.contains { $0.phase.activity == .active }
    }

    /// The other user of `room` when exactly two members are joined and one of them is the account's user.
    package func peer(in room: RoomId) async -> CallPeer {
        let user = user
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> CallPeer in
                let joined = try RoomFacts(account: user).members(of: room, in: snapshot).members.filter { $0.membership == .join }.map(\.user)
                guard joined.count == 2, joined.contains(user), let other = joined.first(where: { $0 != user }) else {
                    return .notOneToOne
                }
                return .user(other)
            }.value
        } catch {
            Log.voip.error("a room's members could not be read for a call: \(String(describing: error), privacy: .public)")
            return .notOneToOne
        }
    }

    /// Room › Start Voice Call and Start Video Call: places a call to the room's other user.
    package func start(_ media: FabricVoIP.CallMedia, in room: RoomId) async -> CallStartOutcome {
        guard case .user(let other) = await peer(in: room) else {
            return .notOneToOne
        }
        let plan: CapturePlan =
            switch media {
            case .voice: CapturePlan(audio: .microphone, video: .none)
            case .video: CapturePlan(audio: .microphone, video: .camera(devices.camera))
            }
        do {
            let call = try await registry.startCall(in: room, target: .user(other), media: media, capture: plan)
            coordinator.reopen(room)
            return .placed(call)
        } catch {
            Log.voip.notice("a call was not started: \(String(describing: error), privacy: .public)")
            return .refused(error)
        }
    }

    /// A notification's call action (`Destination.call`): opens the call window, answers or declines. An invite this
    /// process has not presented yet (it arrived before the app started) is read from the store first, while its call is
    /// still only invited.
    package func handle(_ action: CallAction, call: CallID, in room: RoomId) async {
        if live[room] == nil, case .signal(let invite, let age) = await intake.invite(of: CallKey(room: room, call: call)) {
            await registry.receive(invite, in: room, age: age)
        }
        switch action {
        case .open: coordinator.reopen(room)
        case .answer:
            await actions.answer(in: room)
            coordinator.reopen(room)
        case .decline: await actions.decline(in: room)
        }
    }

    /// Window › Call Window: the window of the shown room's call, or of the account's active call.
    package func reopenWindow(preferring room: RoomId?) {
        let target = room.flatMap { live[$0] == nil ? nil : $0 } ?? live.keys.min { $0.rawValue < $1.rawValue }
        guard let target else {
            return
        }
        coordinator.reopen(target)
    }

    /// Keeps `live` as the registry reports its sessions and reports each phase change.
    private func follow() {
        let registry = registry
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
    private func apply(_ snapshot: CallSessionSnapshot) {
        let room = snapshot.call.room
        let before = live[room].map { CallPhaseName($0.phase) }
        switch snapshot.phase.activity {
        case .finished: live[room] = nil
        case .active, .waiting: live[room] = snapshot
        }
        let name = CallPhaseName(snapshot.phase)
        if before != name {
            recording.record(.callPhase(room: room, phase: name))
        }
        changed()
    }
}

/// The work of an account's calls that runs in the composition's task tree after the first frame.
nonisolated package struct AccountCallRunner: Sendable {
    /// The registry.
    let registry: CallSessionRegistry
    /// The intake.
    let intake: CallIntake
    /// The signalling follower.
    let signals: RoomCallSignals

    /// Runs the three until the calling task is cancelled.
    package func run() async {
        let registry = registry
        let intake = intake
        let signals = signals
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await registry.run() }
            group.addTask { await intake.run() }
            group.addTask { await signals.run() }
            await group.waitForAll()
        }
    }
}

/// Who a call in a room goes to.
nonisolated package enum CallPeer: Sendable, Equatable {
    /// This user, the room's only other joined member.
    case user(UserId)
    /// The room does not have exactly the account's user and one other joined.
    case notOneToOne
}

/// How starting a call ended.
nonisolated package enum CallStartOutcome: Sendable, Equatable {
    /// The call is being placed.
    case placed(CallKey)
    /// The room is not a one-to-one room.
    case notOneToOne
    /// The registry refused it (a session in the room, another call active).
    case refused(CallStartRefusal)
}

/// The name of a call phase in the suite report.
nonisolated package enum CallPhaseName: String, Sendable, Equatable {
    /// Preparing the invite.
    case preparing
    /// Invite sent.
    case inviting
    /// An invite is presented.
    case incoming
    /// Answering.
    case answering
    /// ICE and DTLS in progress.
    case connecting
    /// Media flowing.
    case connected
    /// Restarting ICE.
    case renegotiating
    /// Ended.
    case ended

    /// The name of `phase`.
    package init(_ phase: CallSessionPhase) {
        switch phase {
        case .preparingInvite: self = .preparing
        case .inviting: self = .inviting
        case .incoming: self = .incoming
        case .answering: self = .answering
        case .connecting: self = .connecting
        case .connected: self = .connected
        case .renegotiating: self = .renegotiating
        case .ended: self = .ended
        }
    }
}

/// The process's media engine and the pictures it renders, shared by every account's calls.
package struct CallMediaParts {
    /// The engine.
    package let engine: any CallMediaEngine
    /// Its pictures for the call window.
    package let surfaces: any CallVideoSurfaces

    /// Parts from their values.
    package init(engine: any CallMediaEngine, surfaces: any CallVideoSurfaces) {
        self.engine = engine
        self.surfaces = surfaces
    }
}

/// Makes the process's one media engine on first use (ES 1.6.2: only the UI role's composition root constructs it).
@MainActor
package protocol CallMediaMaking: AnyObject {
    /// The engine and its pictures, the same for every call of the process.
    func media() -> CallMediaParts
}

/// The running app's engine: WebRTC with capture access requested when a call first needs it; its factory is created
/// when the first call is prepared, never at launch (C83).
package final class WebRTCMedia: CallMediaMaking {
    /// The engine, once made.
    private var made: WebRTCCallEngine?

    /// No engine yet.
    package init() {}

    /// The engine and its pictures.
    package func media() -> CallMediaParts {
        let engine = made ?? WebRTCCallEngine(configuration: .app)
        made = engine
        return CallMediaParts(engine: engine, surfaces: EngineVideoSurfaces(engine: engine))
    }
}
