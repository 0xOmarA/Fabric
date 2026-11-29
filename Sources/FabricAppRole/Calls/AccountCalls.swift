internal import FabricAccount
package import FabricAPI
package import FabricCallMedia
package import FabricCore
internal import FabricNet
internal import FabricNotify
package import FabricPresentation
package import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricVoIP
internal import os

/// The calls of one account in the app role (ES 1.6.1, 1.6.4, 1.6.7; UI role only): its `CallSessionRegistry` over the
/// process's media engine, the signalling sends on each call's lane (`RoomCallSignals`), the intake of the call events
/// the store receives (`CallIntake`), the TURN cache, and the call window and ring mirror (`CallSurfaceCoordinator`)
/// over the registry's snapshots.
///
/// What the surfaces draw from a call's room (DESIGN.md 3.25.3 to 3.25.5) is read from the room's state when a call
/// changes phase and again at every commit of the account's feed (`CallRoomFacts`): the peer's disambiguated name, the
/// placing fact that draws the ended window's Call Back, the answering fact that draws the ring mirror's Accept, and the
/// called account's name while two or more accounts are signed in. The surfaces wait for the first reading, so none of
/// them changes under the user's pointer as the store is read.
///
/// Building the parts creates no WebRTC factory (the engine creates it when a call is first prepared), so they can
/// exist before the first frame; `runner` is what runs after it, in the composition's task tree. Calls are offered in
/// rooms with exactly two joined members, the account's user and one other (ES 1.6.1), and placed to that user, only
/// while the account's capabilities offer `placeCall`: the `m.call.*` events are not `m.room.message`, which a guest
/// may send only from v1.2 (ES 1.4.7, `guest_access.md`), so a guest on an older server, or one whose server's
/// versions are not known, places none and sends nothing. For the same reason it is not presented incoming calls:
/// the intake hands the registry no invite while `placeCall` is not offered, so no ring mirror, call window, Answer
/// or Decline appears, and a notification's call action does nothing. A call
/// can also be placed by sharing a screen the user picked in `SCContentSharingPicker` (`startScreenShare(_:in:)`,
/// CR-W14-17 (1), CR-W14-24): its one stream is labelled `m.screenshare` in the invite's `sdp_stream_metadata` and holds
/// the microphone's audio and the screen's video.
///
/// ```swift
/// let calls = AccountCalls(surface: surface, media: parts.calls.media(), display: .onScreen, activity: parts.appActivity, time: environment.time,
///                          sender: sender, networkChanges: environment.network.changes, recording: recording,
///                          start: await CallIntake.start(of: surface.readers),
///                          started: environment.machine.stamp(environment.time.continuousNow), capabilities: capabilities)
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
    /// The rings still open at launch (`LaunchRings`).
    private let launchRings: LaunchRings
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
    /// Called after every change of what the call surfaces show (a room's facts read, a window minimised or closed, each
    /// second of a connected call), so the in-call item, the header's call button and the call capsule follow them
    /// (3.25.1, 3.25.2).
    package var surfacesChanged: () -> Void = {}
    /// How many accounts are signed in, which the composition keeps: with two or more the ring mirror names the called
    /// account (3.25.3).
    package var signedInAccounts = 1 {
        didSet {
            if signedInAccounts != oldValue {
                readRoomFacts(of: coordinator.callRooms)
            }
        }
    }
    /// What the account may do (ES 1.4.7), shared with the account's session, which keeps it on the registry row and
    /// the stored server facts: a call is placed only while it offers `placeCall`.
    private let capabilities: LiveCapabilities
    /// The account's user.
    private let user: UserId
    /// The screens and windows the user picked, which a screen-share plan names.
    private let screens: any ScreenContentChoices
    /// The system's screen picker, which the call window's Share My Screen opens.
    private let picker: any ScreenSharePicking
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's lease, whose history sync waits out an active call.
    private let owner: OwnerAccess
    /// The process's continuous clock, on which a quit or a sign-out waits for its hang-ups.
    package let clock: OpenedClock
    /// Where call phase changes are reported.
    private let recording: any LaunchRecording
    /// The process's network epochs, which the runner hands to the registry.
    private let networkChanges: any NetworkChangeSource
    /// Follows the registry.
    private let tasks: ModelTasks
    /// The other side of each call seen, by room, kept past the call's end for its ended window.
    private var peers: [RoomId: UserId] = [:]
    /// The number of the latest reading of each room's facts, so an older reading that returns late is dropped.
    private var readings: [RoomId: Int] = [:]
    /// Whether the account left (`closeSurfaces()`): from then on no call is placed, so nothing is captured or sent with
    /// no call window to show or end it.
    package private(set) var isClosed = false
    /// Runs once a call's reads of its room ended (the members and power levels a placed call reads, the invite a
    /// notification's action reads) and before the call is placed, received or answered; nothing in the app. Tests
    /// remove the account here.
    package var roomRead: @MainActor (RoomId) async -> Void = { _ in }
    /// Runs once the shown room's call peer was read and before the answer lands (`AccountSession.callPeer`); nothing in
    /// the app. Tests hold the read here, as a busy Mac or a slow store would, and let a later read land first.
    package var callPeerRead: @MainActor (RoomId) async -> Void = { _ in }
    /// Runs before a room's members are read for a call (`peer(in:)`); nothing in the app. Tests fail the read here, as a
    /// store that cannot be read would.
    package var membersRead: @MainActor (RoomId) throws(StoreFailure) -> Void = { _ in }
    /// Runs before a notification's call reads its stored invite (`handle`); nothing in the app. Tests fail the read
    /// here, as a store that cannot be read would.
    package var inviteRead: @MainActor (CallKey) throws(StoreFailure) -> Void = { _ in }

    /// The calls of `surface`'s account over `media`, showing their surfaces as `display` says (the ring mirror while
    /// `activity` says Fabric is active), reporting phases to
    /// `recording`, taking call events from `start` on (`CallIntake.start(of:)`), ringing in the app the calls that ring
    /// at launch once a sync response received after `started` (the machine's stamp of the app's start) is applied
    /// (`LaunchRings`), placing calls only while
    /// `capabilities` offer them; TURN credentials come through `sender`, and every network epoch of `networkChanges` (the
    /// process's request coordinator: a wake, a network back, another interface) reaches the registry as a network change. The call window's device menu lists `cameras`
    /// (`InterfaceParts.capture`), never the Mac's by default.
    package init(
        surface: AccountSurface, media: CallMediaParts, cameras: any CameraListing, display: SurfaceDisplay, activity: any AppActivitySource,
        time: TimeSource,
        sender: any RequestSender, networkChanges: any NetworkChangeSource,
        recording: any LaunchRecording, start: CallIntakeStart, started: ReceiptStamp, capabilities: LiveCapabilities,
        poster: any AccessibilityPosting = SystemAccessibilityPoster(), captureAccess: (any CaptureAccessProvider)? = nil,
        chooseCamera: ((CameraChoice) -> Void)? = nil
    ) {
        tasks = ModelTasks(census: surface.feed.census)
        user = surface.account.userId
        self.capabilities = capabilities
        screens = media.screens
        picker = media.picker
        readers = surface.readers
        owner = surface.owner
        clock = OpenedClock.continuous(of: time)
        self.recording = recording
        self.networkChanges = networkChanges
        turnRequests =
            switch surface.account.access {
            case .member: .asked
            case .guest, .unknown: .never
            }
        let turn = TurnCredentialCache(sender: sender, account: surface.key, time: time, requests: turnRequests)
        signals = RoomCallSignals(commands: surface.commands, readers: surface.readers, feed: surface.feed, time: time)
        registry = CallSessionRegistry(ownUser: surface.account.userId, engine: media.engine, sender: signals, iceServers: turn, time: time)
        intake = CallIntake(
            readers: surface.readers, feed: surface.feed, registry: registry, turn: turn, time: time, start: start,
            admission: Self.inviteAdmission(capabilities: capabilities, recording: recording))
        launchRings = LaunchRings(
            readers: surface.readers, feed: surface.feed, registry: registry, intake: intake, start: start, started: started)
        let placer = CallBackPlacer()
        actions = RegistryCallActions(
            registry: registry, devices: devices, startSharing: { room in await placer.shareFromPicker(in: room) },
            placeCall: { room in await placer.place(room) })
        let frames: any CallWindowFrames =
            switch display {
            case .onScreen, .amongOwnWindows: DefaultsCallWindowFrames()
            case .held, .rehearsed: MemoryCallWindowFrames()
            }
        coordinator = CallSurfaceCoordinator(
            CallSurfaceDependencies(
                actions: actions, surfaces: media.surfaces, deviceMenu: CallDeviceMenu(listing: cameras, choice: devices, choose: chooseCamera),
                menus: PopUpMenuPresenter(), labels: UserIdLabels(own: surface.account.userId), activity: activity, display: display,
                time: time, windowFrames: frames, waitsForRoomFacts: true, poster: poster,
                cameraUnavailable: {
                    guard let captureAccess else { return cameras.cameras().isEmpty }
                    return captureAccess.presence(of: .camera) == .absent || captureAccess.authorization(for: .camera) == .denied
                }))
        coordinator.follow(registry)
        follow()
        followRoomFacts(feed: surface.feed)
        placer.calls = self
        coordinator.needsRoomFacts = { [weak self] room in
            self?.readRoomFacts(of: [room])
        }
        coordinator.changed = { [weak self] in
            self?.surfacesChanged()
        }
    }

    /// What runs after the first frame: the registry's own work, the intake, the launch rings, the signalling follower and
    /// the network changes.
    package var runner: AccountCallRunner {
        AccountCallRunner(registry: registry, intake: intake, launchRings: launchRings, signals: signals, networkChanges: networkChanges)
    }

    /// Whether a call is placed, answered or held anywhere on the account (only one can be, ES 1.6.4).
    package var hasActiveCall: Bool {
        live.values.contains { $0.phase.activity == .active }
    }

    /// The other user of `room` when exactly two members are joined and one of them is the account's user; `unreadable`
    /// when the members could not be read, which is not a room that is not one to one.
    package func peer(in room: RoomId) async -> CallPeer {
        let user = user
        do {
            try membersRead(room)
            return try await readers.read { snapshot throws(StoreFailure) -> CallPeer in
                let joined = try RoomFacts(account: user).members(of: room, in: snapshot).members.filter { $0.membership == .join }.map(\.user)
                guard joined.count == 2, joined.contains(user), let other = joined.first(where: { $0 != user }) else {
                    return .notOneToOne
                }
                return .user(other)
            }.value
        } catch {
            Log.voip.error("a room's members could not be read for a call: \(cases: error)")
            return .unreadable
        }
    }

    /// The other user of `room` once it is one to one (`peer(in:)`), its members read now and again after each commit of
    /// `feed` while it is not one to one yet or they could not be read: a failed read is waited on, as a room that is
    /// not one to one yet is, since the next commit reads them again. Nil once `feed` stops waking it (the task's end).
    package func peerOnceOneToOne(in room: RoomId, feed: ChangeFeed) async -> UserId? {
        let commits = feed.subscribeToEveryCommit()
        var wakeups = commits.wakeups.makeAsyncIterator()
        while true {
            if case .user(let other) = await peer(in: room) {
                return other
            }
            guard await wakeups.next() != nil else {
                return nil
            }
            _ = commits.drain()
        }
    }

    /// Whether the account may place calls now (ES 1.4.7's `placeCall`).
    package var offersCalls: Bool {
        capabilities.offers(.placeCall)
    }

    /// Whether the room's power levels let the user send a call invite now, read for the type on the wire as 3.25.5's
    /// placing fact reads it (`ConversationMenuReads.callPlacing`): false only when they refuse it; state not read yet
    /// leaves the decision to the server.
    package func mayInvite(in room: RoomId) async -> Bool {
        let user = user
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> Bool in
                try ConversationMenuReads.callPlacing(by: user, in: room, in: snapshot) != .refused(.belowSendLevel)
            }.value
        } catch {
            Log.voip.error("a room's power levels could not be read for a call: \(cases: error)")
            return true
        }
    }

    /// Room › Start Voice Call and Start Video Call, and an ended window's Call Back: places a call to the room's other
    /// user under the placing fact (3.25.5's first row); nothing is sent while the account is not offered calls, the
    /// room is not one to one, or its power levels refuse the user the invite, and nothing once the account left
    /// (`accountLeft`, also when it left while the room was read).
    package func start(_ media: FabricVoIP.CallMedia, in room: RoomId) async -> CallStartOutcome {
        guard !isClosed else {
            return .accountLeft
        }
        guard offersCalls else {
            return .needsFullAccount
        }
        let other: UserId
        switch await peer(in: room) {
        case .user(let user): other = user
        case .notOneToOne: return .notOneToOne
        case .unreadable: return .peerUnreadable
        }
        guard await mayInvite(in: room) else {
            return .belowInviteLevel
        }
        let plan: CapturePlan =
            switch media {
            case .voice: CapturePlan(audio: .microphone, video: .none)
            case .video: CapturePlan(audio: .microphone, video: .camera(devices.camera))
            }
        await roomRead(room)
        guard !isClosed else {
            return .accountLeft
        }
        do {
            let call = try await registry.startCall(in: room, target: .user(other), media: media, capture: plan)
            coordinator.reopen(room)
            return .placed(call)
        } catch {
            Log.voip.notice("a call was not started: \(cases: error)")
            return .refused(error)
        }
    }

    /// Share My Screen…: places a video call to the room's other user whose one stream is the screen or window
    /// `selection` names (`registerScreenContent(_:)`), with the microphone's audio and no camera (CR-W14-17 (1)).
    ///
    /// It needs the same one-to-one room and the same `placeCall` capability as `start(_:in:)`. A selection that names no registered content is refused
    /// as `captureFailed(.noDevice(.screen))` and sends nothing, so a cancelled or stale picker result never places a
    /// call without video. Screen-recording access is neither preflighted nor requested: when ScreenCaptureKit
    /// refuses the capture, nothing of the call has been sent and the outcome is `captureFailed`, with
    /// `permissionDenied(.screen)` only for its user-declined error (the System Settings alert) and
    /// `deviceUnavailable(.screen)` for every other failure ("Couldn't share your screen").
    ///
    /// The call window opens as the coordinator takes the new session's snapshot (`CallSurfacePlan`), so nothing here
    /// reopens it: `reopen` only undoes the user's closing of a call's window, and a room the registry let a new call
    /// start in has no call whose window could be closed. Once the account left nothing is placed or captured
    /// (`accountLeft`), whenever the picker that chose `selection` closed.
    package func startScreenShare(_ selection: ScreenShareSelection, in room: RoomId) async -> CallStartOutcome {
        guard !isClosed else {
            return .accountLeft
        }
        guard offersCalls else {
            return .needsFullAccount
        }
        guard await mayInvite(in: room) else {
            return .belowInviteLevel
        }
        let peer = await peer(in: room)
        await roomRead(room)
        guard !isClosed else {
            return .accountLeft
        }
        return await ScreenSharePlacement(registry: registry, screens: screens).share(selection, with: peer, in: room)
    }

    /// The call window's Share My Screen (3.25.6): shows the system's picker, then shares what the user chose in the
    /// room's call. A call placed by sharing feeds the chosen content to its muted screen stream (the restart after Stop
    /// Sharing, no renegotiation); any other call adds an `m.screenshare` stream through `m.call.negotiate`. Cancelling
    /// the picker changes nothing; ScreenCaptureKit's user-declined error is `refusedAccess` (the System Settings
    /// alert); a picker that cannot be shown or a share that fails otherwise is `failed` ("Couldn't share your screen")
    /// and leaves the call as it was.
    package func shareFromPicker(in room: RoomId) async -> ShareChange {
        let selection: ScreenShareSelection
        switch await picker.pick() {
        case .picked(let picked): selection = picked
        case .cancelled: return .cancelled
        case .unavailable: return .failed
        }
        switch await shareScreen(selection, in: room) {
        case .sharing:
            return .done
        case .refused(let failure):
            return Self.shareFailure(failure)
        case .noScreenStream:
            switch await change(.startSharing(selection), in: room) {
            case .changed: return .done
            case .failed(.capture(let failure)): return Self.shareFailure(failure)
            case .unavailable, .failed: return .failed
            }
        }
    }

    /// Conversation › Share My Screen… shows the system picker, then places a call for the picked content.
    /// The window uses the typed placement result to describe any refusal in the original conversation.
    package func placeBySharing(in room: RoomId) async -> ScreenSharePlacementResult {
        switch await picker.pick() {
        case .picked(let selection): .placement(await startScreenShare(selection, in: room))
        case .cancelled: .cancelled
        case .unavailable: .pickerUnavailable
        }
    }

    /// What a capture failure means to the user: the System Settings alert for the user-declined error, else "Couldn't
    /// share your screen".
    private static func shareFailure(_ failure: CallMediaFailure) -> ShareChange {
        failure == .permissionDenied(.screen) ? .refusedAccess : .failed
    }

    /// Shares the screen or window `selection` names in the room's call placed by sharing: the restart from the
    /// picker after Stop Sharing, or other content picked while sharing (CR-W14-17 (1)). Only `video_muted` and the
    /// track's source change, never the SDP. A selection that names no registered content is refused as
    /// `noDevice(.screen)` before the engine is asked; ScreenCaptureKit's user-declined error comes back as
    /// `permissionDenied(.screen)` (the System Settings alert) and every other failure as another refusal ("Couldn't
    /// share your screen"); a refusal leaves the screen muted.
    package func shareScreen(_ selection: ScreenShareSelection, in room: RoomId) async -> ScreenShareOutcome {
        await ScreenSharePlacement(registry: registry, screens: screens).shareAgain(selection, in: room)
    }

    /// Hold Call, Resume Call, Turn On Camera, and sharing during the call (CR-W14-17 (1) to (3)): renegotiates the
    /// room's connected call through `m.call.negotiate` and returns once the peer answered, the negotiation failed or
    /// the call ended. The call window draws only the controls `CallSessionPhase.controls` offers; a sharing selection
    /// that names no registered content is refused as a capture failure before the registry is asked.
    package func change(_ change: CallMediaChange, in room: RoomId) async -> MediaChangeOutcome {
        if case .startSharing(let selection) = change, !screens.holds(selection) {
            return .failed(.capture(.noDevice(.screen)))
        }
        let outcome = await registry.change(change, in: room)
        if case .failed(let failure) = outcome {
            Log.voip.notice("a call change was undone: \(cases: failure)")
        }
        return outcome
    }

    /// The camera Turn On Camera adds: the one the Calls pane chose.
    package var cameraSource: CameraSource {
        .camera(devices.camera)
    }

    /// Hands over the content the user picked in `SCContentSharingPicker`, so `startScreenShare(_:in:)` can name it.
    package func registerScreenContent(_ content: PickedScreenContent) -> ScreenShareSelection {
        screens.register(content)
    }

    /// Forgets picked content once no call will name it again.
    package func forgetScreenContent(_ selection: ScreenShareSelection) {
        screens.forget(selection)
    }

    /// The intake's question for each incoming invite (ES 1.4.7): an account not offered calls is not presented the
    /// invite, since its Answer and Decline would send `m.call.*` events the account may not send; the refusal is
    /// reported as `callNotOffered`.
    package static func inviteAdmission(capabilities: LiveCapabilities, recording: any LaunchRecording) -> CallInviteAdmission {
        { room in
            guard capabilities.offers(.placeCall) else {
                recording.record(.callNotOffered(room: room))
                return .notOffered
            }
            return .answerable
        }
    }

    /// A notification's call action (`Destination.call`): opens the call window, answers or declines. An invite this
    /// process has not presented yet (it arrived before the app started) is read from the store first, while its call is
    /// still only invited. While the account is not offered calls (ES 1.4.7) no invite is read and Answer and Decline
    /// send nothing: the room is shown (the window navigated to it), with no call window; Open still brings forward a
    /// window that is already open. Once the account left nothing is received, answered, declined or opened, also when
    /// it left while the invite was read: its calls were hung up as it left, so an invite received after that would ring
    /// on in the departed account's registry with nothing to end it.
    /// Answers whether it acted, or that the call's invite could not be read, which the window says.
    @discardableResult
    package func handle(_ action: CallAction, call: CallID, in room: RoomId) async -> CallActionHandling {
        guard !isClosed else {
            return .handled
        }
        guard offersCalls else {
            switch action {
            case .open: coordinator.reopen(room)
            case .answer, .decline: Log.voip.notice("a notification's call action sent nothing: the account is not offered calls")
            }
            return .handled
        }
        var unreadable = false
        if live[room] == nil {
            switch await storedInvite(of: CallKey(room: room, call: call)) {
            case .signal(let invite, let age, let joinRule):
                await roomRead(room)
                guard !isClosed else {
                    return .handled
                }
                await registry.receive(invite, in: room, age: age, sinceReceipt: .zero, joinRule: joinRule)
            case .none:
                break
            case .unreadable:
                unreadable = true
            }
        }
        guard !isClosed else {
            return .handled
        }
        let key = CallKey(room: room, call: call)
        switch action {
        case .open: coordinator.reopen(room)
        case .answer:
            if await presents(key) {
                await actions.answer(in: room)
            } else if unreadable {
                coordinator.reopen(room)
                return .inviteUnreadable
            }
            coordinator.reopen(room)
        case .decline:
            if await presents(key) {
                await actions.decline(in: room)
            } else if unreadable {
                return .inviteUnreadable
            }
        }
        return .handled
    }

    /// The stored invite of `call`, `unreadable` when the store could not be read.
    private func storedInvite(of call: CallKey) async -> StoredInvite {
        do throws(StoreFailure) {
            try inviteRead(call)
        } catch {
            Log.voip.error("a call's invite could not be read: \(cases: error)")
            return .unreadable
        }
        return await intake.invite(of: call)
    }

    /// Whether the room's session is `call`: a notification's Answer or Decline acts on its own call only, never on
    /// another call of the room (an earlier one of the same caller, or someone else's ringing there), and on none when
    /// its own has ended; the room is shown either way.
    private func presents(_ call: CallKey) async -> Bool {
        guard await registry.sessions().contains(where: { $0.call == call }) else {
            Log.voip.notice("a notification's call action named a call this Mac is not presenting; nothing was answered or declined")
            return false
        }
        return true
    }

    /// The account left (signed out or removed, 3.19): its call window and ring mirror close now and never open again
    /// (`CallSurfaceCoordinator.shutDown()`), and no call is placed from now on (`accountLeft`), so nothing is captured
    /// without a window to show it; `hangUpAll()` then ends its calls.
    package func closeSurfaces() {
        isClosed = true
        coordinator.shutDown()
    }

    /// Ends every call of the account that has not ended, for a quit or a departure: a placed, answered or held call is
    /// hung up (`CallSessionRegistry.hangUp(in:)`), and an invite still ringing here, which nobody here answered, stops
    /// ringing here and sends nothing (`stopRinging`), so it rings on on the person's other devices: leaving this Mac is
    /// not declining the call.
    package func hangUpAll() async {
        await Self.endForLeaving(registry)
    }

    /// `hangUpAll()` over `registry`.
    package static func endForLeaving(_ registry: CallSessionRegistry) async {
        let open = await registry.sessions().filter { $0.phase.activity != .finished }.sorted { $0.call.room.rawValue < $1.call.room.rawValue }
        for session in open {
            if case .incoming = CallPhaseName(session.phase) {
                await registry.stopRinging(session.call)
            } else {
                await registry.hangUp(in: session.call.room)
            }
        }
    }

    /// How long Quit (and a log out, restart or shutdown) waits for the hang-ups it sent: what is not sent by then stays
    /// in the account's outbox, and the next owner, the background part when it runs, sends it once it owns the account
    /// (p95 1 s after the quit, process doc 1.8). Quit never waits longer than this for a call.
    package static let quitHangUpBound: Duration = .seconds(2)
    /// How long Sign Out… and Remove Guest Account… wait for the hang-ups they sent before the account stops: after
    /// that nothing sends for the account again, so an unsent hang-up is lost, and the departure goes on.
    package static let departureHangUpBound: Duration = .seconds(3)

    /// Ends every call of `calls` (`hangUpAll()`), then waits until every call signal they submitted is delivered
    /// or refused, at most `bound` of the clock in all, however many accounts are in a call; how many were still
    /// unsent then.
    package static func hangUp(_ calls: [AccountCalls], waitingAtMost bound: Duration) async -> Int {
        for account in calls {
            await account.hangUpAll()
        }
        guard let clock = calls.first?.clock else {
            return 0
        }
        let deadline = clock.now.advanced(by: bound)
        var unsent = 0
        for account in calls {
            if case .unsent(let count) = await account.signals.allSent(by: deadline, on: clock) {
                unsent += count
            }
        }
        if unsent > 0 {
            Log.voip.notice("call signals were still unsent at the hang-up's bound: \(unsent, privacy: .public)")
        }
        return unsent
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

    /// Takes one session change; a new phase reads the room's facts again, so a new call's surfaces get theirs and an
    /// ended window's Call Back reads the placing fact as the call ends.
    private func apply(_ snapshot: CallSessionSnapshot) {
        let room = snapshot.call.room
        let before = live[room].map { CallPhaseName($0.phase) }
        switch snapshot.phase.activity {
        case .finished: live[room] = nil
        case .active, .waiting: live[room] = snapshot
        }
        if case .user(let peer) = CallFacts(snapshot, after: nil).counterpart {
            peers[room] = peer
        }
        reportCallToHistorySync()
        let name = CallPhaseName(snapshot.phase)
        if before != name {
            recording.record(.callPhase(room: room, phase: name))
            readRoomFacts(of: [room])
        }
        changed()
    }

    /// Tells the account's history sync whether a call is active, so it starts no page during one.
    private func reportCallToHistorySync() {
        let active = live.values.contains { snapshot in
            if case .active = snapshot.phase.activity { true } else { false }
        }
        let owner = owner
        tasks.spawn {
            await owner.runtime()?.historySync.setCallActive(active)
        }
    }

    /// Reads every followed room's facts again at each commit of `feed`: a power change, a member joining or a name
    /// changing reaches the open surfaces after the sync that brings it.
    private func followRoomFacts(feed: ChangeFeed) {
        let commits = feed.subscribeToEveryCommit()
        tasks.spawn { [weak self] in
            var wakeups = commits.wakeups.makeAsyncIterator()
            while await wakeups.next() != nil {
                _ = commits.drain()
                guard let self else {
                    return
                }
                self.readRoomFacts(of: Array(Set(self.coordinator.callRooms).union(self.live.keys)))
            }
        }
    }

    /// Reads the facts of `rooms` and hands each reading to the coordinator, unless a newer reading of its room started
    /// meanwhile.
    private func readRoomFacts(of rooms: [RoomId]) {
        for room in rooms {
            let reading = (readings[room] ?? 0) + 1
            readings[room] = reading
            let source = RoomFactsSource(
                room: room, user: user, peer: peers[room], placeCall: offersCalls, accounts: signedInAccounts, readers: readers)
            let registry = registry
            tasks.spawn { [weak self] in
                let (facts, negotiation) = await source.read()
                guard let self, self.readings[room] == reading else {
                    return
                }
                self.coordinator.update(facts, for: room)
                await registry.negotiationPower(negotiation, in: room)
            }
        }
    }
}

extension AccountCalls {
    /// Whether `room`'s power levels let `user` send `m.call.negotiate`, as the room's capabilities read the event on
    /// the wire: only a refusal refuses, so state not read yet leaves it to the server.
    package nonisolated static func negotiationPower(of user: UserId, in room: RoomId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> NegotiationPower
    {
        guard let negotiate = try? EventType("m.call.negotiate"), case .denied = try RoomFacts(account: user).capabilities(of: room, in: snapshot).send(negotiate)
        else {
            return .allowed
        }
        return .refused
    }
}

/// One reading of a call room's facts (DESIGN.md 3.25.3 to 3.25.5) in one store snapshot.
nonisolated struct RoomFactsSource: Sendable {
    /// The room.
    let room: RoomId
    /// The account's user.
    let user: UserId
    /// The other side of the call, when the call names one.
    let peer: UserId?
    /// Whether the account may place calls (ES 1.4.7's `placeCall`).
    let placeCall: Bool
    /// How many accounts are signed in.
    let accounts: Int
    /// The account's reader pool.
    let readers: ReaderPool

    /// The facts: the peer's name, the placing fact (`ConversationMenuReads.callPlacing`, the header's and the menu's
    /// own reading, so Call Back is shown exactly where they offer a call), the answering fact (the room's capabilities
    /// for `m.call.answer` on the wire; only a refusal hides Accept, state not read yet leaves it to the server) and,
    /// with two or more accounts, the account's name in the room; and, for the registry, whether the room lets the user
    /// send `m.call.negotiate`. A store that cannot be read gives the surfaces no name, no Call Back and Accept, and the
    /// registry no refusal.
    func read() async -> (CallRoomFacts, NegotiationPower) {
        let room = room
        let user = user
        let peer = peer
        let placeCall = placeCall
        let accounts = accounts
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> (CallRoomFacts, NegotiationPower) in
                let placing = try ConversationMenuReads.callPlacing(by: user, in: room, in: snapshot)
                var other = peer
                if other == nil, case .placeable(let only) = placing {
                    other = only
                }
                var refused = false
                if let answer = try? EventType("m.call.answer"), case .denied = try RoomFacts(account: user).capabilities(of: room, in: snapshot).send(answer) {
                    refused = true
                }
                var name: UserText?
                if let other, case .named(let named) = try RoomSummaryRead.memberName(of: other, in: room, snapshot: snapshot) {
                    name = named
                }
                var account: UserText?
                if accounts >= 2 {
                    if case .named(let own) = try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
                        account = own
                    } else {
                        account = UserText(user.rawValue)
                    }
                }
                let placeable: Bool
                if case .placeable = placing { placeable = placeCall } else { placeable = false }
                let peerPhoto: MxcUri?
                if let other {
                    peerPhoto = try RoomSummaryRead.memberAvatar(of: other, in: room, snapshot: snapshot)
                } else {
                    peerPhoto = nil
                }
                let ownPhoto = try RoomSummaryRead.memberAvatar(of: user, in: room, snapshot: snapshot)
                let negotiation = try AccountCalls.negotiationPower(of: user, in: room, in: snapshot)
                let facts = CallRoomFacts(
                    peerName: name, placing: placeable, answering: !refused, account: account, peer: other, peerPhoto: peerPhoto, ownPhoto: ownPhoto)
                return (facts, negotiation)
            }.value
        } catch {
            Log.voip.error("a call room's facts could not be read: \(cases: error)")
            return (CallRoomFacts(peerName: nil, placing: false, answering: true, account: nil), .allowed)
        }
    }
}

/// How a call placed by sharing is placed (CR-W14-17 (1)): the screen `selection` names, with the microphone's audio and
/// no camera, in one `m.screenshare` stream, to the room's one other member.
///
/// A selection the picked content does not hold is refused before anything is prepared or sent. A capture that fails
/// when it starts ends the session before its invite is sent, and is reported as the failure itself, so the window
/// can tell the user-declined error (`permissionDenied(.screen)`) from every other failure.
package struct ScreenSharePlacement {
    /// The account's call sessions.
    let registry: CallSessionRegistry
    /// The picked screens and windows.
    let screens: any ScreenContentChoices

    /// A placement over `registry` naming content of `screens`.
    package init(registry: CallSessionRegistry, screens: any ScreenContentChoices) {
        self.registry = registry
        self.screens = screens
    }

    /// Places the call to `peer` in `room` sharing `selection`.
    package func share(_ selection: ScreenShareSelection, with peer: CallPeer, in room: RoomId) async -> CallStartOutcome {
        let other: UserId
        switch peer {
        case .user(let user): other = user
        case .notOneToOne: return .notOneToOne
        case .unreadable: return .peerUnreadable
        }
        guard screens.holds(selection) else {
            return .captureFailed(.noDevice(.screen))
        }
        let plan = CapturePlan(audio: .microphone, video: .screen(selection))
        let call: CallKey
        do {
            call = try await registry.startCall(in: room, target: .user(other), media: .video, capture: plan)
        } catch {
            Log.voip.notice("a screen-share call was not started: \(cases: error)")
            return .refused(error)
        }
        if case .mediaFailed(let failure) = await registry.outcome(of: call) {
            return .captureFailed(failure)
        }
        return .placed(call)
    }

    /// Shares `selection` again in the room's call placed by sharing; content no longer registered is refused as
    /// `noDevice(.screen)` without asking the engine, so a stale picker result never unmutes a stopped share.
    package func shareAgain(_ selection: ScreenShareSelection, in room: RoomId) async -> ScreenShareOutcome {
        guard screens.holds(selection) else {
            return .refused(.noDevice(.screen))
        }
        let outcome = await registry.shareScreen(selection, in: room)
        if case .refused(let failure) = outcome {
            Log.voip.notice("the screen was not shared again: \(cases: failure)")
        }
        return outcome
    }
}

/// The work of an account's calls that runs in the composition's task tree after the first frame.
nonisolated package struct AccountCallRunner: Sendable {
    /// The registry.
    let registry: CallSessionRegistry
    /// The intake.
    let intake: CallIntake
    /// The rings still open at launch.
    let launchRings: LaunchRings
    /// The signalling follower.
    let signals: RoomCallSignals
    /// The process's network epochs.
    let networkChanges: any NetworkChangeSource

    /// Runs the five until the calling task is cancelled. The network epochs are subscribed to before any of them starts,
    /// so no change between the start and the first wait is lost; each reaches the registry, which restarts ICE of a
    /// connected call (`CallSessionRegistry.networkChanged()`).
    package func run() async {
        let registry = registry
        let intake = intake
        let launchRings = launchRings
        let signals = signals
        let changes = networkChanges.epochAdvances()
        await withTrackedTaskGroup(in: Activity.current, of: Void.self) { group in
            group.addTask("calls.registry") { await registry.run() }
            group.addTask("calls.intake") { await intake.run() }
            group.addTask("calls.launchRings") { await launchRings.run() }
            group.addTask("calls.signals") { await signals.run() }
            group.addTask("calls.network") {
                for await advance in changes {
                    Log.voip.info("network epoch \(advance.epoch, privacy: .public) reaches the calls")
                    await registry.networkChanged()
                }
            }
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
    /// The room's members could not be read (the store failed): nothing is known, and a press reads them again.
    case unreadable
}

/// What a notification's call action did.
nonisolated package enum CallActionHandling: Sendable, Equatable {
    /// It acted as asked, or there was nothing to act on.
    case handled
    /// Answer or Decline found no call presented here and the call's invite could not be read: nothing was answered or
    /// declined, which the window says.
    case inviteUnreadable
}

/// What happened when the user chose to place a screen-sharing call.
nonisolated package enum ScreenSharePlacementResult: Sendable, Equatable {
    /// The user closed the picker.
    case cancelled
    /// The system could not open the picker.
    case pickerUnavailable
    /// The picker returned a choice and the call placement returned a result.
    case placement(CallStartOutcome)
}

/// How starting a call ended.
nonisolated package enum CallStartOutcome: Sendable, Equatable {
    /// The call is being placed.
    case placed(CallKey)
    /// The room is not a one-to-one room.
    case notOneToOne
    /// The room's members could not be read, so nothing was placed; a press reads them again.
    case peerUnreadable
    /// The account is not offered calls (a guest on a server not known to reach v1.2, ES 1.4.7); nothing was sent.
    case needsFullAccount
    /// The room's power levels refuse the user the call invite, read for the type on the wire; nothing was sent.
    case belowInviteLevel
    /// The registry refused it (a session in the room, another call active).
    case refused(CallStartRefusal)
    /// The capture could not start, so nothing was sent: the picked screen is unknown (`noDevice(.screen)`), the user
    /// declined screen capture (`permissionDenied(.screen)`), or capture failed otherwise.
    case captureFailed(CallMediaFailure)
    /// The account left (signed out or removed, its call surfaces closed for good): nothing was captured or sent.
    case accountLeft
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
    /// The screens and windows the user picked, which a screen-share capture plan names.
    package let screens: any ScreenContentChoices
    /// The system's screen picker.
    package let picker: any ScreenSharePicking

    /// Parts from their values.
    package init(engine: any CallMediaEngine, surfaces: any CallVideoSurfaces, screens: any ScreenContentChoices, picker: any ScreenSharePicking) {
        self.engine = engine
        self.surfaces = surfaces
        self.screens = screens
        self.picker = picker
    }
}

/// The screens and windows picked in `SCContentSharingPicker`, by the selection a capture plan names (ES 1.6.6): the
/// engine resolves a plan's `.screen(selection)` against them when it starts the capture.
package protocol ScreenContentChoices: AnyObject {
    /// Registers picked content and returns the selection that names it.
    func register(_ content: PickedScreenContent) -> ScreenShareSelection
    /// Forgets picked content.
    func forget(_ selection: ScreenShareSelection)
    /// Whether `selection` names content registered and not forgotten.
    func holds(_ selection: ScreenShareSelection) -> Bool
}

/// The running engine's picked content.
final class EngineScreenContent: ScreenContentChoices {
    /// The engine that captures it.
    private let engine: WebRTCCallEngine

    /// The content of `engine`.
    init(engine: WebRTCCallEngine) {
        self.engine = engine
    }

    /// Registers with the engine.
    func register(_ content: PickedScreenContent) -> ScreenShareSelection {
        engine.registerScreenContent(content)
    }

    /// Forgets in the engine.
    func forget(_ selection: ScreenShareSelection) {
        engine.forgetScreenContent(selection)
    }

    /// Asks the engine.
    func holds(_ selection: ScreenShareSelection) -> Bool {
        engine.holdsScreenContent(selection)
    }
}

/// Makes the process's one media engine on first use (ES 1.6.2: only the UI role's composition root constructs it).
@MainActor
package protocol CallMediaMaking: AnyObject {
    /// The engine and its pictures, the same for every call of the process.
    func media() -> CallMediaParts
}

/// The running app's engine: WebRTC over `configuration`, the Mac's devices with capture access requested when a call
/// first needs it in the shipping app (`CallMediaConfiguration.app`), silent ones in a suite bundle; its factory is
/// created when the first call is prepared, never at launch (C83).
package final class WebRTCMedia: CallMediaMaking {
    /// The engine, once made.
    private var made: WebRTCCallEngine?
    /// The screen picker over the engine, once made.
    private var picker: (any ScreenSharePicking)?
    /// The clocks the engine's statistics samples and synthetic frames tick on.
    private let time: TimeSource
    /// The devices and capture policy of the engine.
    private let configuration: CallMediaConfiguration

    /// No engine yet; it will run under `configuration` and tick on `time`.
    package init(time: TimeSource, configuration: CallMediaConfiguration) {
        self.time = time
        self.configuration = configuration
    }

    /// The engine and its pictures.
    package func media() -> CallMediaParts {
        let engine = made ?? WebRTCCallEngine(configuration: configuration, time: time)
        made = engine
        let picker = picker ?? Self.picker(over: engine, configuration: configuration)
        self.picker = picker
        return CallMediaParts(engine: engine, surfaces: EngineVideoSurfaces(engine: engine), screens: EngineScreenContent(engine: engine), picker: picker)
    }

    /// The stand-in feed's picker in a copy launched with it, else the system's.
    private static func picker(over engine: WebRTCCallEngine, configuration: CallMediaConfiguration) -> any ScreenSharePicking {
        guard configuration.captureAccess == .standInFeed else {
            return SystemScreenPicker(engine: engine)
        }
        return StandInScreenPicker(engine: engine)
    }
}

/// Places the call of an ended call window's Call Back through the account's calls, whose `start(_:in:)` checks the
/// placing fact (ES 1.6.1, 1.4.7, 3.25.5's first row: one other member, the invite's level on the wire, `placeCall`)
/// before anything is sent.
private final class CallBackPlacer {
    /// The account's calls, once built.
    weak var calls: AccountCalls?

    /// Places a voice call to the other user of `room`, as the header's call segment does (DESIGN.md 3.25.1), and says
    /// how that ended in the ended window's terms; a room whose own call is under way brings that call forward.
    func place(_ room: RoomId) async -> CallBackOutcome {
        guard let calls else {
            return .refused(.notStarted)
        }
        let outcome = await calls.start(.voice, in: room)
        if case .refused(.sessionInRoom) = outcome {
            calls.reopenWindow(preferring: room)
        }
        return AccountCalls.callBackOutcome(of: outcome)
    }

    /// The call window's Share My Screen: the system's picker, then the share (3.25.6).
    func shareFromPicker(in room: RoomId) async -> ShareChange {
        await calls?.shareFromPicker(in: room) ?? .failed
    }
}

extension AccountCalls {
    /// What Call Back in an ended window says of a call start that ended with `outcome`: the main window's words for the
    /// same refusals of its call button (`MainWindowController.callStartEnded`), nothing for a placed call, for the room's
    /// own call brought forward, or for an account that left meanwhile.
    package nonisolated static func callBackOutcome(of outcome: CallStartOutcome) -> CallBackOutcome {
        switch outcome {
        case .placed, .refused(.sessionInRoom), .accountLeft: .placed
        case .notOneToOne: .refused(.notOneToOne)
        case .peerUnreadable: .refused(.peerUnreadable)
        case .needsFullAccount: .refused(.needsFullAccount)
        case .belowInviteLevel: .refused(.belowInviteLevel)
        case .refused(.anotherCallActive): .refused(.anotherCall)
        case .refused(.identifierUnavailable), .captureFailed: .refused(.notStarted)
        }
    }
}

/// The system's screen picker as the account's calls open it (ES 1.6.6): the app's `SystemScreenPicker` over
/// `SCContentSharingPicker`, a scripted one in the tests, which never show the real picker.
@MainActor
package protocol ScreenSharePicking: AnyObject {
    /// Shows the picker and returns once the user chose content (registered, named by the selection) or closed it.
    func pick() async -> ScreenPick
}

/// The app's picker over `SCContentSharingPicker` is the one the account's calls open.
extension SystemScreenPicker: ScreenSharePicking {}

/// The stand-in feed's picker is the one a suite copy with the stand-in feed opens.
extension StandInScreenPicker: ScreenSharePicking {}
