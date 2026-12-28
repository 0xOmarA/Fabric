package import FabricCore
internal import FabricProtocol

/// The call sessions of one account on this device (ES 1.6.4; UI role only).
///
/// The registry holds at most one session per room and at most one active session (calling, answering or in a
/// call), so at most one session is ever connecting, connected or renegotiating; an incoming invite in another
/// room during a call is presented beside it as call waiting and never dropped (V6). Answering a waiting call
/// hangs up the active one first. Views observe sessions through `updates()` and never own them: closing
/// windows or switching rooms cannot create, mute or end a session (V4).
///
/// Each session is a `CallSession` machine; the registry feeds it inputs and carries out its effects in order,
/// one session's effects at a time, so engine operations of one media session never overlap. Engine results,
/// media events, signalling progress and deadlines come back as inputs. A session that reaches `ended` leaves
/// its room at once and is retired once its last effect (the release of its media session) has run, which is
/// what `randomCallEventSequencesAlwaysEndWithEverythingReleased` checks.
///
/// The runtime feeds it the room's call events (`receive(_:in:age:sinceReceipt:joinRule:)`, after decryption), departures
/// (`memberLeft(_:in:)`) and network epochs (`networkChanged()`); signalling leaves through `CallSignalSender`
/// on each call's own lane, and media is the `CallMediaEngine`'s. The UI role's composition root runs `run()` as
/// a child task for the registry's lifetime (backbone 6.4): it owns the subscriptions to the engine's event
/// streams and the deadline wake-ups, so the registry starts no unowned task.
///
/// ```swift
/// let registry = CallSessionRegistry(ownUser: me, engine: engine, sender: sends, iceServers: turn, time: .system)
/// let call = try await registry.startCall(in: room, target: .user(peer), media: .voice, capture: plan)
/// await registry.hangUp(in: room)
/// ```
///
/// The runtime also runs `await registry.run()` in its task tree.
package actor CallSessionRegistry {
    /// How many finished calls are remembered, so a re-delivered invite of a declined call does not ring again.
    static let finishedMemory = 64

    let ownUser: UserId
    let engine: any CallMediaEngine
    /// The signalling path.
    let sender: any CallSignalSender
    let iceServers: any IceServerSource
    let clock: OpenedClock
    /// When the relay credentials held now are due again, while a call holds a media session.
    var serversDue: ClockReading?
    /// How long to wait before looking again when a fetch of new credentials was started and has not landed (or failed):
    /// 30 s, doubling to 10 minutes while they stay due, back to 30 s once fresh ones are held.
    var serversRetry = CallSessionRegistry.serversFirstRetry
    /// The first wait before looking at the credentials again.
    static let serversFirstRetry = Duration.seconds(30)
    /// The longest wait before looking at the credentials again.
    static let serversLongestRetry = Duration.seconds(600)
    /// The clock of awake time: what the call clock moved beyond it is time the Mac slept.
    let awake: OpenedClock
    /// How far the call clock had moved beyond the awake clock when each session last looked, by serial.
    var sleepMarks: [SessionSerial: Duration] = [:]
    /// The tracked tasks `run()`'s children belong to (backbone 3.7).
    let tasks: Activity
    /// Every session not yet retired, by serial.
    var slots: [SessionSerial: SessionSlot] = [:]
    /// The live session of each room.
    var rooms: [RoomId: SessionSerial] = [:]
    /// The session owning each prepared media session.
    var mediaOwners: [MediaSessionID: SessionSerial] = [:]
    /// Whether an engine prepare is in flight. A replaced call may still hold the device until prepare and end finish.
    var preparingMedia = false
    /// Recently finished calls with how they ended, oldest first.
    var finished: [FinishedCall] = []
    /// Calls an event ended before their invite could be read (an answer from another of this person's devices, a
    /// hang-up, a rejection, the caller's choice of an answer), each with the instant its memory ends: an encrypted invite
    /// whose room key arrives late meets it and never rings for a call that is over (audit once-and-order-2, G4-1).
    var endedBeforeInvite: [CallKey: ClockReading] = [:]
    var nextSerial = SessionSerial(1)
    /// The deadline of the wake-up last requested from `run()`, while any session has one.
    var timer: ClockReading?
    /// Work for `run()`: event subscriptions and wake-ups, consumed by its one task group.
    let jobs: TrackedStream<RegistryJob>
    /// The producing side of `jobs`.
    let jobSink: TrackedStream<RegistryJob>.Continuation
    /// Observers of session changes.
    var observers: [Int: TrackedStream<CallSessionSnapshot>.Continuation] = [:]
    /// The next observer key.
    var nextObserver = 0
    /// Screen shares the engine has not answered yet or whose caller has not collected the answer, by ticket.
    var shares: [ShareTicket: ShareProgress] = [:]
    var nextShare = ShareTicket(value: 1)
    /// Renegotiating changes whose outcome has not reached their caller, by ticket.
    var changes: [ChangeTicket: ChangeProgress] = [:]
    var nextChange = ChangeTicket(value: 1)

    /// A registry for `ownUser`'s account.
    package init(
        ownUser: UserId, engine: any CallMediaEngine, sender: any CallSignalSender, iceServers: any IceServerSource,
        time: TimeSource
    ) {
        self.ownUser = ownUser
        self.engine = engine
        self.sender = sender
        self.iceServers = iceServers
        clock = OpenedClock.continuous(of: time)
        awake = OpenedClock.suspending(of: time)
        tasks = time.activity
        /// The job queue `run()` reads and its feeding side.
        let jobPair = TrackedStream<RegistryJob>.makeStream()
        jobs = jobPair.stream
        jobSink = jobPair.continuation
    }

    /// Runs the registry's background work until cancelled: follows each prepared media session's event stream
    /// (until the engine finishes it at `end`) and wakes up at the earliest deadline. Run once, by the owner of
    /// the registry's task tree. Every child is a tracked task of the time source's activity, so a manual clock sees the
    /// registry settle (backbone 3.7).
    package func run() async {
        let clock = clock
        let engine = engine
        await withTrackedDiscardingTaskGroup(in: tasks) { group in
            for await job in jobs {
                switch job {
                case .follow(let session):
                    group.addTask("voip.follow") {
                        for await event in engine.events(session) {
                            await self.deliver(event, from: session)
                        }
                    }
                case .wake(let deadline):
                    group.addTask("voip.wake") {
                        do {
                            try await clock.sleep(until: deadline)
                        } catch {
                            return
                        }
                        await self.woke(at: deadline)
                    }
                }
            }
            group.cancelAll()
        }
    }

    /// Places a call in `room` (offered by the UI only in rooms with exactly two joined members, ES 1.6.1).
    package func startCall(in room: RoomId, target: InviteTarget, media: CallMedia, capture: CapturePlan)
        async throws(CallStartRefusal) -> CallKey
    {
        guard rooms[room] == nil else {
            throw .sessionInRoom
        }
        guard !slots.values.contains(where: { $0.session.phase.activity == .active }) else {
            throw .anotherCallActive
        }
        var generator = SystemRandomNumberGenerator()
        let call: CallKey
        do {
            call = CallKey(room: room, call: try CallIdentifiers.randomCallID(using: &generator))
        } catch {
            throw .identifierUnavailable
        }
        let session = CallSession.outgoing(
            call: call, ownUser: ownUser, party: .random(using: &generator),
            setup: CallSetup(target: target, media: media, stream: capture.stream, step: .preparingMedia))
        let serial = install(session, effects: [.prepare(capture)])
        await drain(serial)
        return call
    }

    /// Bind a surface's answer to the exact invite it displayed. Only a video
    /// offer from a camera can use the camera the person explicitly chose.
    package func answer(_ call: CallKey, camera: CameraChoice?) async {
        guard let serial = rooms[call.room], let session = slots[serial]?.session, session.call == call,
              case .incoming(let invite) = session.phase else { return }
        let capture: CapturePlan
        if let camera, case .video = invite.media, case .userMedia = invite.streams.placement {
            capture = CapturePlan(audio: .microphone, video: .camera(camera))
        } else {
            capture = CapturePlan(audio: .microphone, video: .none)
        }
        await answer(in: call.room, capture: capture)
    }

    /// Answers the room's presented invite, hanging up the active call first.
    package func answer(in room: RoomId, capture: CapturePlan) async {
        guard let serial = rooms[room], case .waiting = slots[serial]?.session.phase.activity else {
            return
        }
        let active = slots.filter { $0.key != serial && $0.value.session.phase.activity == .active }.keys.sorted()
        for other in active {
            apply(.user(.hangUp), to: other)
        }
        apply(.user(.answer(capture)), to: serial)
        for other in active {
            await drain(other)
        }
        await drain(serial)
        reschedule()
    }

    /// Declines the room's presented invite.
    package func decline(in room: RoomId) async {
        await act(.decline, in: room)
    }

    /// Hangs up the room's call (declines it while presented).
    package func hangUp(in room: RoomId) async {
        await act(.hangUp, in: room)
    }

    /// Mutes or unmutes a local track of the room's call.
    package func setMute(_ track: LocalTrackKind, _ state: MuteState, in room: RoomId) async {
        await act(.setMute(track, state), in: room)
    }

    /// A docked call has no window tracking pending presses. Toggle from the
    /// session's current state so two presses can precede the next UI update.
    package func toggleMicrophone(in call: CallKey) async {
        guard let serial = rooms[call.room], let session = slots[serial]?.session, session.call == call else { return }
        let current: MuteState
        switch session.phase {
        case .preparingInvite(let setup): current = setup.mute.microphone
        case .inviting(let invite): current = invite.mute.microphone
        case .answering(_, _, let answer): current = answer.mute.microphone
        case .connecting(let party, _), .connected(let party, _), .renegotiating(let party, _):
            guard party.hold == .none else { return }
            current = party.mute.microphone
        case .incoming, .ended: return
        }
        await process(serial, .user(.setMute(.microphone, current == .muted ? .unmuted : .muted)))
    }

    /// Sends one keypad tone as DTMF in the room's connected call (spec "DTMF"), after the tones pressed before it; a
    /// tone goes to the call only while its phase takes tones (`CallSessionPhase.toneSession`: the engine reported
    /// that the audio carries them), and the answer says whether it went, so the window can say it did not.
    @discardableResult
    package func sendTone(_ tone: DialTone, in room: RoomId) async -> ToneOutcome {
        guard let serial = rooms[room], slots[serial]?.session.phase.toneSession != nil else {
            return .notSent
        }
        await act(.sendTone(tone), in: room)
        return .taken
    }

    /// The system's ring of `call` ended without an answer (the notification ledger ended it at its deadline): its invite,
    /// while still presented here, stops being presented and ends as expired, and nothing is sent. A session of another
    /// call in the room, or one past ringing, is left alone.
    package func stopRinging(_ call: CallKey) async {
        guard let serial = rooms[call.room], slots[serial]?.session.call == call else {
            return
        }
        await process(serial, .user(.stopRinging))
    }

    /// Shares `selection` again in the room's call placed by sharing: the restart from the picker after Stop Sharing,
    /// or another screen or window picked while sharing (CR-W14-17 (1)). The engine switches the capture to it and
    /// the track the call already sends carries it, so nothing is renegotiated; once the capture runs, the session
    /// sends `video_muted` false in `m.call.sdp_stream_metadata_changed` (while the invite rings, after the answer is
    /// selected).
    ///
    /// The engine is asked through the session's effects, in order with its other operations, and the outcome comes
    /// back under a ticket even when another caller is carrying out the session's effects: a refusal leaves the
    /// screen muted, sends nothing, and is returned for the window to answer (the System Settings alert for
    /// `permissionDenied(.screen)`).
    package func shareScreen(_ selection: ScreenShareSelection, in room: RoomId) async -> ScreenShareOutcome {
        guard let serial = rooms[room], slots[serial]?.session.phase.screenStream != nil else {
            return .noScreenStream
        }
        let ticket = nextShare
        nextShare = ticket.next
        shares[ticket] = .running
        await process(serial, .shareScreen(selection, ticket))
        return await outcome(of: ticket)
    }

    /// Hold, resume, Turn On Camera, or start or stop sharing in the room's connected call, renegotiating it through
    /// `m.call.negotiate` (CR-W14-17 (1) to (3), decision 4); returns once the peer answered, the negotiation failed or
    /// the call ended.
    ///
    /// Only what `CallSessionPhase.controls` enables is started; anything else is `unavailable` and sends nothing, so a
    /// version 0 peer is never sent a negotiation. The change takes effect when it is asked for (a hold sends nothing
    /// from that moment) and is undone when the negotiation fails, whose lifetime is the 90 s the offer declares.
    package func change(_ change: CallMediaChange, in room: RoomId) async -> MediaChangeOutcome {
        await requestChange(change, in: room).outcome()
    }

    /// Starts `change` as `change(_:in:)` does and returns once the session took it, with the request whose `outcome()`
    /// waits for the peer; a window that does not wait for the answer collects the outcome later. The outcome is kept
    /// until it is collected, so a request must be collected once.
    package func requestChange(_ change: CallMediaChange, in room: RoomId) async -> ChangeRequest {
        guard let serial = rooms[room] else {
            return ChangeRequest(registry: self, waiting: .settled(.unavailable))
        }
        let ticket = nextChange
        nextChange = ticket.next
        changes[ticket] = .running
        await process(serial, .change(change, ticket))
        return ChangeRequest(registry: self, waiting: .ticket(ticket))
    }

    /// Applies one call event of `room`, decoded after decryption: `age` is its age as the server reported it at
    /// receipt and `sinceReceipt` the time since then (the wait for its key), which shorten an invite's ring and expire
    /// a negotiation; `joinRule` is the room's, read with the event, since an invite in a public room is not presented.
    /// A new invite from the caller of the invite still presented in the room replaces it: the earlier one ends as
    /// expired with nothing sent.
    package func receive(
        _ signal: CallSignal, in room: RoomId, age: Knowledge<EventAge>, sinceReceipt: Duration, joinRule: InviteJoinRule
    ) async {
        guard case .invite(let invite) = signal.kind else {
            if endsTheCall(signal) {
                rememberEndedBeforeInvite(CallKey(room: room, call: signal.call))
            }
            if let serial = rooms[room] {
                await process(serial, .remote(signal, SignalArrival(age: age, sinceReceipt: sinceReceipt)))
            }
            return
        }
        guard let received = presentable(signal, invite, in: room, age: age, sinceReceipt: sinceReceipt, joinRule: joinRule)
        else {
            return
        }
        if let serial = rooms[room], let presented = slots[serial]?.session, case .incoming(let ringing) = presented.phase,
            presented.call.call != received.call, ringing.caller.user == received.caller.user
        {
            // The same person calls again while their earlier invite still rings here: that call was abandoned (its
            // hangup lost when their app quit or crashed), so it stops ringing, sending nothing, and the new one rings
            // in its place, the one Answer and Decline then act on.
            await process(serial, .user(.stopRinging))
        }
        if let serial = rooms[room] {
            await process(serial, .invite(received))
        } else {
            var generator = SystemRandomNumberGenerator()
            let session = CallSession.incoming(received, room: room, ownUser: ownUser, party: .random(using: &generator))
            let serial = install(session, effects: [])
            await drain(serial)
        }
    }

    /// Tells the session of `room`, when there is one, whether the room's power levels let this user send
    /// `m.call.negotiate` now; the account's calls read it with the room's other call facts, at each change.
    package func negotiationPower(_ power: NegotiationPower, in room: RoomId) async {
        guard let serial = rooms[room] else {
            return
        }
        await process(serial, .negotiationPower(power))
    }

    /// The power to send `m.call.negotiate` the session of `room` last heard of; nil without a session.
    package func negotiationPower(in room: RoomId) -> NegotiationPower? {
        rooms[room].flatMap { slots[$0]?.session.negotiationPower }
    }

    /// Applies a departure (leave or ban) of `user` from `room`.
    package func memberLeft(_ user: UserId, in room: RoomId) async {
        guard let serial = rooms[room] else {
            return
        }
        await process(serial, .memberLeft(user))
    }

    /// Applies a network epoch change (a wake, a network back, another interface): a connected call restarts ICE, and so
    /// does a restart that the change finds applied but not connected (`CallSession+User.networkChanged`).
    package func networkChanged() async {
        await measureSleep()
        for serial in rooms.values.sorted() {
            await process(serial, .networkChanged)
        }
    }

    /// Tells every live session how long the Mac slept since it last looked, before anything else at a wake (the network
    /// change, a deadline the sleep passed), so a call that slept through its other side's patience ends as having slept.
    func measureSleep() async {
        let mark = sleepMark
        for serial in rooms.values.sorted() {
            let previous = sleepMarks[serial] ?? mark
            sleepMarks[serial] = mark
            if mark > previous {
                await process(serial, .slept(mark - previous))
            }
        }
    }

    /// How far the call clock has moved beyond the awake clock: the time the Mac slept since the registry began.
    var sleepMark: Duration {
        clock.now.sinceOrigin - awake.now.sinceOrigin
    }

    /// Applies every deadline that has passed; the registry's own wake-up calls it, and tests call it after
    /// moving their clock.
    package func fireDueTimers() async {
        await measureSleep()
        let now = clock.now
        if let due = serversDue, due <= now {
            serversDue = nil
            if let remaining = await iceServers.untilRefresh(), remaining <= .zero {
                await iceServers.prefetch()
            }
            await noteServersDue()
        }
        let due = slots.filter { slot in slot.value.session.deadline.map { $0 <= now } ?? false }.keys.sorted()
        for serial in due {
            await process(serial, .timersDue)
        }
        reschedule()
    }

    /// Applies an engine event of a media session; the registry's subscription to `CallMediaEngine.events`
    /// calls it for every event.
    package func deliver(_ event: CallMediaEvent, from session: MediaSessionID) async {
        guard let serial = mediaOwners[session] else {
            return
        }
        await process(serial, .media(session, event))
    }

    /// Whether the room's call can send keypad tones now, asked of the media again (`CallMediaEngine.keypad(of:)`) and
    /// applied to the session as the media's own report would be, so a tone pressed next is sent; nil without a live
    /// call holding media in the room, or where the engine cannot tell (the last report then stands).
    package func recheckKeypad(in room: RoomId) async -> KeypadAvailability? {
        guard let serial = rooms[room], let media = slots[serial]?.session.phase.mediaSession else {
            return nil
        }
        guard let keypad = await engine.keypad(of: media) else {
            return nil
        }
        await deliver(.keypad(keypad), from: media)
        return keypad
    }

    /// The live sessions, by room.
    package func sessions() -> [CallSessionSnapshot] {
        rooms.values.compactMap { slots[$0]?.session.snapshot }.sorted { $0.call < $1.call }
    }

    /// How `call` ended on this device, while it is among the recently finished calls.
    package func outcome(of call: CallKey) -> CallEndReason? {
        finished.last { $0.call == call }?.reason
    }

    /// What the registry still holds: live and retiring sessions, attached media sessions, screen shares and changes
    /// whose outcome has not reached their caller, and the wake-up.
    package func activity() -> RegistryActivity {
        RegistryActivity(
            liveSessions: rooms.count, retiringSessions: slots.count - rooms.count, attachedMedia: mediaOwners.count,
            pendingShares: shares.count, pendingChanges: changes.count, wake: timer == nil ? .idle : .scheduled)
    }

    /// Every session change from now on, ending with each session's `ended` snapshot; an observer whose stream
    /// was dropped is forgotten at the next change.
    package func updates() -> TrackedStream<CallSessionSnapshot> {
        let updates = TrackedStream<CallSessionSnapshot>.makeStream()
        let key = nextObserver
        nextObserver += 1
        observers[key] = updates.continuation
        return updates.stream
    }

    /// Applies a user action to the room's session.
    private func act(_ action: CallUserAction, in room: RoomId) async {
        guard let serial = rooms[room] else {
            return
        }
        await process(serial, .user(action))
    }

    /// The invite as sessions take it, or `nil` when it is not for this device: sent by the own user (direction
    /// outgoing, ES 1.6.3), for another user, a call that already finished here, a call an event ended before its
    /// invite arrived, in a room whose join rule is public, or with less ring time left than
    /// `InviteLiveness.minimumRemaining` under the rule the system ring follows (PN 1.9), whose remaining time also sets
    /// when the presented invite expires. A call-waiting invite during a call follows the same rules.
    private func presentable(
        _ signal: CallSignal, _ invite: InviteSignal, in room: RoomId, age: Knowledge<EventAge>, sinceReceipt: Duration,
        joinRule: InviteJoinRule
    ) -> ReceivedInvite? {
        let forUs: Bool =
            switch invite.target {
            case .anyMember: true
            case .user(let user): user == ownUser
            }
        let remaining = InviteLiveness.remaining(lifetime: invite.lifetime, age: age, sinceReceipt: sinceReceipt)
        guard forUs, signal.sender.user != ownUser, joinRule == .notPublic,
            !finished.contains(where: { $0.call == CallKey(room: room, call: signal.call) }),
            !endedBefore(CallKey(room: room, call: signal.call)),
            remaining >= InviteLiveness.minimumRemaining
        else {
            return nil
        }
        return ReceivedInvite(
            call: signal.call, caller: signal.sender, invite: invite, level: signal.level,
            expires: clock.now.advanced(by: remaining))
    }

}

/// The memory of calls an event ended before their invite could be read.
extension CallSessionRegistry {
    /// Whether `signal` means the call is over for this device, whatever its invite says: this person answered or
    /// rejected it on another device, the caller hung up, or the caller chose an answer (none came from here, since
    /// this device has no session for the call).
    func endsTheCall(_ signal: CallSignal) -> Bool {
        switch signal.kind {
        case .answer, .reject: signal.sender.user == ownUser
        case .hangup, .selectAnswer: true
        case .invite, .candidates, .negotiate, .streamMetadataChanged: false
        }
    }

    /// Remembers that `call` ended before its invite, for the longest an invite can ring (`InviteLiveness.ringCap`),
    /// forgetting what has expired.
    func rememberEndedBeforeInvite(_ call: CallKey) {
        let now = clock.now
        endedBeforeInvite = endedBeforeInvite.filter { $0.value > now }
        endedBeforeInvite[call] = now.advanced(by: InviteLiveness.ringCap)
    }

    /// Whether an event ended `call` before its invite, within the memory's life.
    func endedBefore(_ call: CallKey) -> Bool {
        endedBeforeInvite[call].map { $0 > clock.now } ?? false
    }
}

/// A call that ended on this device.
struct FinishedCall: Sendable, Equatable {
    let call: CallKey
    /// How it ended.
    let reason: CallEndReason
}

/// How far one `shareScreen(_:in:)` call is.
enum ShareProgress {
    /// The engine has not answered and nobody waits yet.
    case running
    /// The caller waits for the engine's answer, a tracked wait (backbone 3.7).
    case awaited(TrackedResumer<ScreenShareOutcome, Never>)
    /// The engine answered before the caller started waiting.
    case finished(ScreenShareOutcome)
}

/// One change started through `CallSessionRegistry.requestChange(_:in:)`.
package struct ChangeRequest: Sendable {
    /// The registry holding its outcome.
    let registry: CallSessionRegistry
    /// What the outcome waits on.
    let waiting: ChangeWaiting

    /// The change's outcome, once the peer answered, the negotiation failed or the call ended.
    package func outcome() async -> MediaChangeOutcome {
        switch waiting {
        case .settled(let outcome): outcome
        case .ticket(let ticket): await registry.outcome(of: ticket)
        }
    }

    /// The change's outcome when it is already settled, collecting it, or nothing while the negotiation still runs: a
    /// window that polls on its own redraws instead of waiting.
    package func settledOutcome() async -> MediaChangeOutcome? {
        switch waiting {
        case .settled(let outcome): outcome
        case .ticket(let ticket): await registry.settledOutcome(of: ticket)
        }
    }
}

/// What a change request's outcome waits on.
enum ChangeWaiting: Sendable {
    /// Nothing: it was settled before a ticket was handed out.
    case settled(MediaChangeOutcome)
    /// The session's report under this ticket.
    case ticket(ChangeTicket)
}

/// How far one `change(_:in:)` call is.
enum ChangeProgress {
    /// The session has not reported the outcome and nobody waits yet.
    case running
    /// The caller waits for the outcome, a tracked wait (backbone 3.7).
    case awaited(TrackedResumer<MediaChangeOutcome, Never>)
    /// The outcome arrived before the caller started waiting.
    case finished(MediaChangeOutcome)
}

/// Background work `run()` carries out.
enum RegistryJob: Sendable {
    /// Follow a prepared media session's events.
    case follow(MediaSessionID)
    /// Apply the deadlines due at this instant.
    case wake(ClockReading)
}

/// What a registry holds, for diagnostics and tests.
package struct RegistryActivity: Sendable, Equatable {
    /// Sessions that have not ended.
    package let liveSessions: Int
    /// Ended sessions whose last effects are still running.
    package let retiringSessions: Int
    /// Media sessions the engine prepared and the registry has not released.
    package let attachedMedia: Int
    /// Restarts from the picker (`shareScreen(_:in:)`) whose outcome has not reached their caller; a ticket left here
    /// would be a caller waiting for ever.
    package let pendingShares: Int
    /// Renegotiating changes (`change(_:in:)`) whose outcome has not reached their caller.
    package let pendingChanges: Int
    /// Whether a deadline wake-up is scheduled.
    package let wake: WakeState

    /// Nothing held: no session, no media, no pending share or change, no wake-up.
    package static let quiescent = RegistryActivity(
        liveSessions: 0, retiringSessions: 0, attachedMedia: 0, pendingShares: 0, pendingChanges: 0, wake: .idle)
}

/// Whether the registry's deadline wake-up is scheduled.
package enum WakeState: Sendable, Equatable {
    /// No deadline is pending.
    case idle
    /// A wake-up is scheduled.
    case scheduled
}

/// The registry-wide number of one session, which tags its engine results and signalling progress so a later
/// session of the same room never receives them.
struct SessionSerial: Sendable, Hashable, Comparable {
    /// The number.
    let value: UInt64

    /// A serial.
    init(_ value: UInt64) {
        self.value = value
    }

    /// The next serial, wrapping rather than trapping.
    var next: SessionSerial { SessionSerial(value &+ 1) }

    /// Orders by number.
    static func < (lhs: SessionSerial, rhs: SessionSerial) -> Bool { lhs.value < rhs.value }
}

/// Why a call could not be started.
package enum CallStartRefusal: Error, Sendable, Equatable {
    /// The room already has a session.
    case sessionInRoom
    /// Another call is being placed, answered or held.
    case anotherCallActive
    /// No valid call ID could be generated (a Fabric bug).
    case identifierUnavailable
}
