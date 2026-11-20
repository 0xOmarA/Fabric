@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestHarness
import FabricTestScratch
import FabricTestTime
import FabricVoIP
import Foundation
import Synchronization

/// Fabric's call stack against the aiortc call peer for the renegotiation tests, waiting on events only (docs/TESTING.md
/// section 2; CR-W14-50).
///
/// `CallSessionRegistry` drives a `WebRTCCallEngine` with the automated capture policy; signalling goes through a pipe to
/// `call_peer.py` (`LinePeer`), whose output lines resume whatever waits for them: a command's answer, a `call_state`
/// event, or the pump that hands each `signal` line to the registry. Fabric's state is read from the registry's
/// `updates()`, and its deliveries to the peer from `PeerSignalSender`. Nothing polls and nothing has a deadline: a wait
/// that never ends is a hang the test run's guard reports. The registry's call timers run on a manual clock the test
/// advances (`advance(_:)`), the engine's samplers and synthetic frames on another that never moves, so no frame is
/// generated and no sample taken; ICE and DTLS run on the loopback interface in WebRTC's and aiortc's own threads.
struct NegotiationRig {
    /// Fabric's account.
    static let fabricUser = "@fabric:fabric.test"
    /// The peer's account.
    static let peerUser = "@aiortc:fabric.test"
    /// The room of every call.
    static let roomText = "!negotiate:fabric.test"
    /// Receive-only audio and no video: a voice call that captures nothing.
    static let listenOnly = CapturePlan(audio: .receiveOnly, video: .none)

    /// The clocks of the registry's call timers.
    let time: ManualTimeSource
    /// The engine under test.
    let engine: WebRTCCallEngine
    /// The session registry over it.
    let registry: CallSessionRegistry
    /// Fabric's signalling path to the peer.
    let sender: PeerSignalSender
    /// The aiortc call peer.
    let peer: LinePeer
    /// The room.
    let room: RoomId
    /// The room's session as the registry published it, and the waits for it.
    let sessions: SessionLog

    /// Runs `body` against a fresh peer and stack, with the screen of a share started during the call replaced by
    /// `screen` and the engine's ICE timed as `timing` says; the caller's test needs the `.scratchDirectory` trait.
    /// Whatever call is left is hung up and the peer is stopped, also when the body throws.
    static func run<T: Sendable>(
        screen: ScreenStandIn = .refused, timing: IceTiming = .webRTCDefaults, _ body: @Sendable (NegotiationRig) async throws -> T
    ) async throws -> T {
        let peer = try LinePeer.launch(user: peerUser, folder: try TestScratch.newFolder(named: "negotiation-peer"))
        let rig: NegotiationRig
        do {
            rig = try await make(peer: peer, screen: screen, timing: timing)
        } catch {
            await peer.stop()
            throw error
        }
        let outcome: Result<T, any Error>
        do {
            outcome = .success(
                try await withThrowingTaskGroup(of: Void.self) { group in
                    let updates = await rig.registry.updates()
                    group.addTask {
                        for await snapshot in updates where snapshot.call.room == rig.room {
                            rig.sessions.record(snapshot)
                        }
                    }
                    group.addTask { await rig.registry.run() }
                    group.addTask { try await rig.pump() }
                    let result: Result<T, any Error>
                    do {
                        result = .success(try await body(rig))
                    } catch {
                        result = .failure(error)
                    }
                    await rig.registry.hangUp(in: rig.room)
                    group.cancelAll()
                    return try result.get()
                })
        } catch {
            outcome = .failure(error)
        }
        await peer.stop()
        return try outcome.get()
    }

    /// The stack over `peer`.
    private static func make(peer: LinePeer, screen: ScreenStandIn, timing: IceTiming) async throws -> NegotiationRig {
        guard let fabric = try? UserId(fabricUser), let room = try? RoomId(roomText) else {
            throw NegotiationRigFailure.malformed("rig identifiers")
        }
        let time = ManualTimeSource()
        let configuration = CallMediaConfiguration(captureAccess: .neverRequest, audio: .silent, iceTiming: timing)
        let engine = await WebRTCCallEngine(configuration: configuration, time: ManualTimeSource().timeSource)
        let sender = PeerSignalSender(peer: peer, ownUser: fabricUser)
        let registry = CallSessionRegistry(
            ownUser: fabric, engine: ScreenStandInEngine(base: engine, screen: screen), sender: sender,
            iceServers: NoServers(), time: time.timeSource)
        return NegotiationRig(
            time: time, engine: engine, registry: registry, sender: sender, peer: peer, room: room, sessions: SessionLog())
    }

    /// Hands each of the peer's `signal` lines to the registry, in order, as it arrives.
    private func pump() async throws {
        guard let peerID = try? UserId(Self.peerUser) else {
            throw NegotiationRigFailure.malformed("peer user")
        }
        for await event in peer.signals {
            let type = try event.decode(String.self, at: "type")
            let content = try event.member("content")
            guard case .signal(let signal) = CallSignal.decode(type: type, content: content, sender: peerID) else {
                throw NegotiationRigFailure.malformed("peer signal \(type)")
            }
            await registry.receive(signal, in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
        }
    }

    /// Fabric calls the peer, which answers at once with `describing` its streams or not, and returns once both sides
    /// are connected.
    func connectedCall(capture: CapturePlan = Self.listenOnly, describing: PeerStreams = .undescribed) async throws {
        guard let peerID = try? UserId(Self.peerUser) else {
            throw NegotiationRigFailure.malformed("peer user")
        }
        _ = try await peer.send(
            "configure", ["auto_answer": true, "send_video": false, "describe_streams": .bool(describing == .described)])
        _ = try await registry.startCall(
            in: room, target: .user(peerID), media: capture.video == .none ? .voice : .video, capture: capture)
        _ = try await session { if case .connected = $0 { true } else { false } }
        try await peerConnected()
    }

    /// Returns once the peer's call is connected; a peer call that ends first fails the wait.
    private func peerConnected() async throws {
        let event = try await peer.waitForEvent(named: "call_state") {
            ["connected", "ended"].contains((try? $0.decode(String.self, at: "phase")) ?? "")
        }
        guard try event.decode(String.self, at: "phase") == "connected" else {
            throw NegotiationRigFailure.callEnded("the peer's call ended before it connected")
        }
    }

    /// The peer calls Fabric, without video, and Fabric answers listening only; returns once both sides are connected.
    /// The peer's own renegotiations need a call it placed: aiortc's later offers keep the RTP header extension IDs of
    /// its own first offer, while in a call it answered they reassign the IDs Fabric offered, which WebRTC refuses.
    func answeredCall() async throws {
        _ = try await peer.send(
            "call", ["room": .string(Self.roomText), "video": false, "invitee": .string(Self.fabricUser)])
        _ = try await session { if case .incoming = $0 { true } else { false } }
        await registry.answer(in: room, capture: Self.listenOnly)
        _ = try await session { if case .connected = $0 { true } else { false } }
        try await peerConnected()
    }

    /// The room's session once its phase satisfies `matches`: at once when the latest one does, otherwise at the first
    /// change the registry publishes that does; a call that ends first fails the wait.
    func session(where matches: @escaping @Sendable (CallSessionPhase) -> Bool) async throws -> CallSessionSnapshot {
        try await sessions.first(where: matches)
    }

    /// The connected party of the room's call as it is now: read after a delivery the session made once it applied what
    /// is checked, so a wrong behaviour fails instead of waiting.
    func currentParty() async throws -> ConnectedParty {
        let room = room
        guard case .connected(let party, _) = await registry.sessions().first(where: { $0.call.room == room })?.phase else {
            throw NegotiationRigFailure.malformed("no connected call")
        }
        return party
    }

    /// The peer's current call: its negotiations answered and the directions of the last remote description it applied.
    func peerCall() async throws -> PeerCall {
        let state = try await peer.send("state")
        guard let call = state[JSONKey("call")], !call.isNull else {
            throw NegotiationRigFailure.malformed("the peer has no call")
        }
        return PeerCall(
            phase: try call.decode(String.self, at: "phase"),
            negotiationsAnswered: try call.decode(Int64.self, at: "negotiations_answered"),
            remoteDirections: try call.decode([String].self, at: "remote_directions"))
    }

    /// Moves the registry's clocks by `duration` and applies the call deadlines it passed.
    func advance(_ duration: Duration) async {
        await time.advance(by: duration)
        await registry.fireDueTimers()
    }
}

/// Whether the peer describes its streams in `sdp_stream_metadata`.
enum PeerStreams: Sendable, Equatable {
    /// It sends no metadata: Fabric draws one stream and offers no sharing.
    case undescribed
    /// It names its stream `m.usermedia`.
    case described
}

/// What the peer reports of its call.
struct PeerCall: Sendable, Equatable {
    /// `connecting`, `connected`, `ended`, ...
    let phase: String
    /// How many `m.call.negotiate` offers it answered.
    let negotiationsAnswered: Int64
    /// The last remote description's sections as `kind:direction`.
    let remoteDirections: [String]
}

/// What a share started during the call captures in these tests.
enum ScreenStandIn: Sendable, Equatable {
    /// The engine's own answer: under the automated policy a screen is no video, so the share is refused.
    case refused
    /// The synthetic frame counter, in place of a picked screen: no screen is captured and nothing asks for
    /// screen-recording access, while the track still joins the `m.screenshare` stream the session names.
    case syntheticFrames
}

/// The engine with a screen share's capture replaced as `screen` says; every other operation is the engine's own.
struct ScreenStandInEngine: CallMediaEngine {
    /// The engine under test.
    let base: any CallMediaEngine
    /// What a screen captures.
    let screen: ScreenStandIn

    /// The engine's `prepare`.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        try await base.prepare(request)
    }

    /// The engine's `makeOffer`.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        try await base.makeOffer(session, restart)
    }

    /// The engine's `answer`.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        try await base.answer(session, offer)
    }

    /// The engine's `accept`.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {
        try await base.accept(session, answer)
    }

    /// The engine's `setHold`.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {
        await base.setHold(session, change)
    }

    /// The engine's `setIceServers`.
    func setIceServers(_ session: MediaSessionID, _ servers: [IceServer]) async {
        await base.setIceServers(session, servers)
    }

    /// The engine's `addVideo`, a screen captured as `screen` says.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {
        switch (video.source, screen) {
        case (.screen, .syntheticFrames):
            try await base.addVideo(session, AddedVideo(stream: video.stream, source: .camera(.synthetic(.frameCounter))))
        case (.screen, .refused), (.camera, _):
            try await base.addVideo(session, video)
        }
    }

    /// The engine's `removeVideo`.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {
        await base.removeVideo(session, stream)
    }

    /// The engine's `rollback`.
    func rollback(_ session: MediaSessionID) async {
        await base.rollback(session)
    }

    /// The engine's `addRemote`.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {
        await base.addRemote(session, candidates)
    }

    /// The engine's `setMute`.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {
        await base.setMute(session, track, state)
    }

    /// The engine's `sendTone`.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {
        await base.sendTone(session, tone)
    }

    /// The engine's `shareScreen`.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {
        try await base.shareScreen(session, selection)
    }

    /// The engine's `describeRemoteStreams`.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {
        await base.describeRemoteStreams(session, description)
    }

    /// The engine's `events`.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        base.events(session)
    }

    /// The engine's `end`.
    func end(_ session: MediaSessionID) async {
        await base.end(session)
    }
}

/// Fabric's signalling path in the renegotiation tests: each event the session machine submits is recorded and delivered
/// to the peer's `deliver` command, as a homeserver delivers it to the other member, and its progress reported as the
/// room-send path reports it. A test waits for a delivery with `delivered(_:count:)`, and can have the next delivery of
/// a type arrive aged by the 90 s lifetime Fabric declares (`expireNext(_:)`).
final class PeerSignalSender: CallSignalSender {
    /// The event that ends the call.
    private static let hangup = "m.call.hangup"
    /// The lifetime Fabric's negotiations declare, in milliseconds (`CallSession.inviteLifetime`).
    static let negotiationLifetimeMilliseconds: Int64 = 90_000

    /// The peer the events go to.
    private let peer: LinePeer
    /// The sending user, as the peer sees it.
    private let ownUser: String
    /// What was submitted and delivered, and who waits.
    private let state = Mutex(DeliveryState())

    /// A sender delivering to `peer` as `ownUser`.
    init(peer: LinePeer, ownUser: String) {
        self.peer = peer
        self.ownUser = ownUser
    }

    /// Every event submitted so far, in order.
    var sent: [SubmittedSignal] {
        state.withLock { $0.sent }
    }

    /// Delivers the next event of `type` with an age equal to its lifetime, which its recipient must ignore.
    func expireNext(_ type: String) {
        _ = state.withLock { $0.expiring.insert(type) }
    }

    /// Returns once `count` events of `type` have reached the peer, at once when they already have; Fabric hanging up
    /// first fails the wait.
    func delivered(_ type: String, count: Int) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            let reached = state.withLock { state -> DeliveryCheck in
                if state.delivered[type, default: 0] >= count {
                    return .reached
                }
                if state.delivered[Self.hangup, default: 0] > 0 {
                    return .hungUp
                }
                state.waiters.append(DeliveryWaiter(type: type, count: count, continuation: continuation))
                return .waiting
            }
            switch reached {
            case .reached: continuation.resume()
            case .hungUp: continuation.resume(throwing: NegotiationRigFailure.callEnded("Fabric hung up before \(count) \(type)"))
            case .waiting: return
            }
        }
    }

    /// Records `signal`, delivers it and reports its progress.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        let draft = signal.revealForSending()
        let expired = state.withLock { state -> Bool in
            state.sent.append(SubmittedSignal(type: draft.type, content: draft.content))
            return state.expiring.remove(draft.type) != nil
        }
        await reporter.report(.transmitAttempted)
        var arguments: [JSONObject.Member] = [
            .init(key: "room", value: .string(signal.call.room.rawValue)), .init(key: "sender", value: .string(ownUser)),
            .init(key: "type", value: .string(draft.type)), .init(key: "content", value: draft.content),
        ]
        if expired {
            arguments.append(.init(key: "age_ms", value: .number(JSONNumber(Self.negotiationLifetimeMilliseconds))))
        }
        let number: Int
        do {
            _ = try await peer.send("deliver", .object(JSONObject(members: arguments)))
            number = state.withLock { state in
                state.total += 1
                return state.total
            }
        } catch {
            throw .refused
        }
        guard let event = try? EventId("$fabric\(number):fabric.test") else {
            throw .refused
        }
        await reporter.report(.delivered(event))
        let woken = state.withLock { state -> DeliveryWake in
            state.delivered[draft.type, default: 0] += 1
            let count = state.delivered[draft.type, default: 0]
            let due = state.waiters.filter { $0.type == draft.type && $0.count <= count }
            state.waiters.removeAll { $0.type == draft.type && $0.count <= count }
            guard draft.type == Self.hangup else {
                return DeliveryWake(reached: due.map(\.continuation), failed: [])
            }
            defer { state.waiters = [] }
            return DeliveryWake(reached: due.map(\.continuation), failed: state.waiters.map(\.continuation))
        }
        for continuation in woken.reached {
            continuation.resume()
        }
        for continuation in woken.failed {
            continuation.resume(throwing: NegotiationRigFailure.callEnded("Fabric hung up"))
        }
    }

    /// Nothing is queued, so nothing is cancelled.
    func cancelPending(_ call: CallKey) async {}
}

/// One event Fabric submitted.
struct SubmittedSignal: Sendable {
    /// The event type.
    let type: String
    /// The content.
    let content: JSONValue
}

/// The sender's records.
private struct DeliveryState: Sendable {
    /// Every submission.
    var sent: [SubmittedSignal] = []
    /// Deliveries by event type.
    var delivered: [String: Int] = [:]
    /// Deliveries in all.
    var total = 0
    /// Event types whose next delivery arrives expired.
    var expiring: Set<String> = []
    /// Tests waiting for a number of deliveries.
    var waiters: [DeliveryWaiter] = []
}

/// A test waiting for `count` deliveries of `type`.
private struct DeliveryWaiter: Sendable {
    /// The event type.
    let type: String
    /// The deliveries it waits for.
    let count: Int
    /// Its wake-up.
    let continuation: CheckedContinuation<Void, any Error>
}

/// Whether a wait for deliveries can return.
private enum DeliveryCheck {
    /// The deliveries arrived.
    case reached
    /// Fabric hung up first.
    case hungUp
    /// It waits.
    case waiting
}

/// The waits one delivery ends.
private struct DeliveryWake {
    /// Those whose deliveries arrived.
    let reached: [CheckedContinuation<Void, any Error>]
    /// Those a hangup fails.
    let failed: [CheckedContinuation<Void, any Error>]
}

/// The room's session as the registry published it, fed by one subscription the rig holds from before the first call,
/// so no change is missed; each change wakes the waits it satisfies, and an ended call fails the others.
final class SessionLog: Sendable {
    /// The latest snapshot and the waits.
    private let state = Mutex(SessionLogState())

    /// An empty log.
    init() {}

    /// The first snapshot from now on whose phase satisfies `matches`, the latest one counting.
    func first(where matches: @escaping @Sendable (CallSessionPhase) -> Bool) async throws -> CallSessionSnapshot {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CallSessionSnapshot, any Error>) in
            let found = state.withLock { state -> Result<CallSessionSnapshot, NegotiationRigFailure>? in
                if let latest = state.latest, matches(latest.phase) {
                    return .success(latest)
                }
                if let latest = state.latest, case .ended(let reason) = latest.phase {
                    return .failure(.callEnded("Fabric's call ended: \(reason)"))
                }
                state.waiters.append(SessionWaiter(matches: matches, continuation: continuation))
                return nil
            }
            switch found {
            case .success(let snapshot): continuation.resume(returning: snapshot)
            case .failure(let failure): continuation.resume(throwing: failure)
            case nil: return
            }
        }
    }

    /// Records `snapshot` and wakes the waits it satisfies; an ended call fails the rest.
    func record(_ snapshot: CallSessionSnapshot) {
        let woken = state.withLock { state -> SessionWake in
            state.latest = snapshot
            let due = state.waiters.filter { $0.matches(snapshot.phase) }
            state.waiters.removeAll { $0.matches(snapshot.phase) }
            guard case .ended = snapshot.phase else {
                return SessionWake(reached: due.map(\.continuation), failed: [])
            }
            defer { state.waiters = [] }
            return SessionWake(reached: due.map(\.continuation), failed: state.waiters.map(\.continuation))
        }
        for continuation in woken.reached {
            continuation.resume(returning: snapshot)
        }
        for continuation in woken.failed {
            continuation.resume(throwing: NegotiationRigFailure.callEnded("Fabric's call ended: \(snapshot.phase)"))
        }
    }
}

/// The log's latest snapshot and its waits.
private struct SessionLogState: Sendable {
    /// The latest snapshot of the room's session.
    var latest: CallSessionSnapshot?
    /// Waits for a phase.
    var waiters: [SessionWaiter] = []
}

/// A wait for a phase.
private struct SessionWaiter: Sendable {
    /// What the phase must satisfy.
    let matches: @Sendable (CallSessionPhase) -> Bool
    /// Its wake-up.
    let continuation: CheckedContinuation<CallSessionSnapshot, any Error>
}

/// The waits one snapshot ends.
private struct SessionWake {
    /// Those it satisfies.
    let reached: [CheckedContinuation<CallSessionSnapshot, any Error>]
    /// Those an ended call fails.
    let failed: [CheckedContinuation<CallSessionSnapshot, any Error>]
}

/// The aiortc call peer (`Tests/Peers/calls/call_peer.py`, pipe transport) as a JSON-lines child process whose output
/// lines wake their waiters (ES 1.13.2).
///
/// Each line is parsed as it arrives: an answer resumes the command waiting for its id, an event resumes the waits for
/// its name whose predicate it satisfies, and a `signal` event is also handed to `signals` in order. Events are kept
/// from launch, so an event that came before a test looked counts. When the peer's output ends, every wait fails with
/// its exit status. The peer exits at the end of its standard input, which is also its lifeline.
final class LinePeer: Sendable {
    /// The peer's `signal` events, in order.
    let signals: TrackedStream<JSONView>
    /// The write end of the peer's standard input.
    private let input: FileHandle
    /// Parsed output and waiters.
    private let state: Mutex<LineState>
    /// The feeding side of `signals`.
    private let signalSink: TrackedStream<JSONView>.Continuation

    /// Starts the peer with the pipe transport, signalling as `user`, logging into `folder`.
    static func launch(user: String, folder: URL) throws -> LinePeer {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let python = ProcessInfo.processInfo.environment["FABRIC_PYTHON"].map { URL(filePath: $0) }
            ?? root.appending(path: ".tools/venv/bin/python")
        let process = Process()
        process.executableURL = python
        process.arguments = [root.appending(path: "Tests/Peers/calls/call_peer.py").path(), "--transport", "pipe", "--user", user]
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["PYTHONUNBUFFERED": "1", "PYTHONDONTWRITEBYTECODE": "1", "TMPDIR": folder.path()]) { _, new in new }
        let log = folder.appending(path: "call-peer.log")
        _ = FileManager.default.createFile(atPath: log.path(), contents: nil)
        process.standardError = try FileHandle(forWritingTo: log)
        let inputPipe = Pipe()
        let outputPipe = Pipe()
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        let peer = LinePeer(input: inputPipe.fileHandleForWriting)
        process.terminationHandler = { finished in
            peer.exited(finished.terminationStatus)
        }
        outputPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                peer.outputEnded()
                return
            }
            peer.received(data)
        }
        try process.run()
        try? inputPipe.fileHandleForReading.close()
        try? outputPipe.fileHandleForWriting.close()
        return peer
    }

    /// A peer writing commands to `input`.
    private init(input: FileHandle) {
        self.input = input
        state = Mutex(LineState())
        let pair = TrackedStream<JSONView>.makeStream()
        signals = pair.stream
        signalSink = pair.continuation
    }

    /// Sends `command` and returns its `result` once the peer answers; an `ok: false` answer or the peer's exit throws.
    func send(_ command: String, _ arguments: JSONValue = [:]) async throws -> JSONView {
        let answer = try await PendingWaits.shared.awaiting("aiortc reply to \(command)") {
            try await exchange(command, arguments)
        }
        guard try answer.member("ok").bool() else {
            throw NegotiationRigFailure.peerRefused(command, String(decoding: try answer.member("error").raw.bytes, as: UTF8.self))
        }
        return try answer.member("result")
    }

    /// Writes the command and waits for its reply by line ID.
    private func exchange(_ command: String, _ arguments: JSONValue) async throws -> JSONView {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONView, any Error>) in
            let registered = state.withLock { state -> Result<Int, NegotiationRigFailure> in
                if let status = state.exit {
                    return .failure(.peerExited(status))
                }
                let identifier = state.nextIdentifier
                state.nextIdentifier += 1
                state.answerWaiters[identifier] = continuation
                return .success(identifier)
            }
            switch registered {
            case .failure(let failure):
                continuation.resume(throwing: failure)
            case .success(let identifier):
                let message: JSONValue = ["id": .number(JSONNumber(identifier)), "cmd": .string(command), "args": arguments]
                do {
                    try input.write(contentsOf: Data(message.encoded() + [0x0A]))
                } catch {
                    let waiting = state.withLock { $0.answerWaiters.removeValue(forKey: identifier) }
                    waiting?.resume(throwing: error)
                }
            }
        }
    }

    /// The first event named `name` whose data satisfies `predicate`, received before the call or after it.
    func waitForEvent(named name: String, where predicate: @escaping @Sendable (JSONView) -> Bool) async throws -> JSONView {
        try await PendingWaits.shared.awaiting("aiortc event \(name)") {
            try await event(named: name, where: predicate)
        }
    }

    /// Checks the received events or parks until a matching event arrives.
    private func event(named name: String, where predicate: @escaping @Sendable (JSONView) -> Bool) async throws -> JSONView {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<JSONView, any Error>) in
            let found = state.withLock { state -> Result<JSONView, NegotiationRigFailure>? in
                if let event = state.events.first(where: { $0.name == name && predicate($0.data) }) {
                    return .success(event.data)
                }
                if let status = state.exit {
                    return .failure(.peerExited(status))
                }
                state.eventWaiters.append(EventWaiter(name: name, predicate: predicate, continuation: continuation))
                return nil
            }
            switch found {
            case .success(let event): continuation.resume(returning: event)
            case .failure(let failure): continuation.resume(throwing: failure)
            case nil: return
            }
        }
    }

    /// Closes the peer's standard input and returns once it exited.
    func stop() async {
        try? input.close()
        await PendingWaits.shared.awaiting("aiortc process exit") {
            await waitForExit()
        }
    }

    /// Waits for the process termination handler.
    private func waitForExit() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gone = state.withLock { state -> Bool in
                guard state.exit != nil else {
                    state.exitWaiters.append(continuation)
                    return false
                }
                return true
            }
            if gone {
                continuation.resume()
            }
        }
    }

    /// Parses the finished lines of `data` and wakes their waiters.
    private func received(_ data: Data) {
        let woken = state.withLock { state -> [Wake] in
            state.partial += data
            var woken: [Wake] = []
            while let newline = state.partial.firstIndex(of: 0x0A) {
                let line = Array(state.partial[..<newline])
                state.partial.removeSubrange(...newline)
                guard let root = try? JSONDocument.parse(line).root else {
                    continue
                }
                if let name = try? root[JSONKey("event")]?.string(), let data = root[JSONKey("data")] {
                    state.events.append(LineEvent(name: name, data: data))
                    if name == "signal" {
                        woken.append(.signal(data))
                    }
                    let matching = state.eventWaiters.filter { $0.name == name && $0.predicate(data) }
                    state.eventWaiters.removeAll { $0.name == name && $0.predicate(data) }
                    woken += matching.map { .event($0.continuation, data) }
                } else if let identifier = try? root[JSONKey("id")]?.int64(),
                    let waiter = state.answerWaiters.removeValue(forKey: Int(identifier))
                {
                    woken.append(.answer(waiter, root))
                }
            }
            return woken
        }
        for wake in woken {
            switch wake {
            case .signal(let data): signalSink.yield(data)
            case .event(let continuation, let data): continuation.resume(returning: data)
            case .answer(let continuation, let answer): continuation.resume(returning: answer)
            }
        }
    }

    /// The peer's output ended: the signals end.
    private func outputEnded() {
        signalSink.finish()
    }

    /// The peer exited with `status`: every wait fails and every `stop()` returns.
    private func exited(_ status: Int32) {
        let parted = state.withLock { state -> LineWaiters in
            state.exit = status
            defer {
                state.answerWaiters = [:]
                state.eventWaiters = []
                state.exitWaiters = []
            }
            return LineWaiters(
                answers: Array(state.answerWaiters.values), events: state.eventWaiters.map(\.continuation), exits: state.exitWaiters)
        }
        signalSink.finish()
        for waiter in parted.answers {
            waiter.resume(throwing: NegotiationRigFailure.peerExited(status))
        }
        for waiter in parted.events {
            waiter.resume(throwing: NegotiationRigFailure.peerExited(status))
        }
        for waiter in parted.exits {
            waiter.resume()
        }
    }
}

/// What one parsed line wakes.
private enum Wake {
    /// A `signal` event for the pump.
    case signal(JSONView)
    /// A wait for an event.
    case event(CheckedContinuation<JSONView, any Error>, JSONView)
    /// A command's answer.
    case answer(CheckedContinuation<JSONView, any Error>, JSONView)
}

/// The waiters an exit fails or wakes.
private struct LineWaiters {
    /// Commands waiting for answers.
    let answers: [CheckedContinuation<JSONView, any Error>]
    /// Waits for events.
    let events: [CheckedContinuation<JSONView, any Error>]
    /// `stop()` calls.
    let exits: [CheckedContinuation<Void, Never>]
}

/// The peer's parsed output and its waiters.
private struct LineState: Sendable {
    /// The next command id.
    var nextIdentifier = 1
    /// Bytes of an unfinished line.
    var partial: [UInt8] = []
    /// Events in arrival order.
    var events: [LineEvent] = []
    /// Commands waiting for their answer, by id.
    var answerWaiters: [Int: CheckedContinuation<JSONView, any Error>] = [:]
    /// Waits for an event.
    var eventWaiters: [EventWaiter] = []
    /// `stop()` calls waiting for the exit.
    var exitWaiters: [CheckedContinuation<Void, Never>] = []
    /// The exit status, once the peer exited.
    var exit: Int32?
}

/// One event line.
private struct LineEvent: Sendable {
    /// The event name.
    let name: String
    /// Its data.
    let data: JSONView
}

/// A wait for an event.
private struct EventWaiter: Sendable {
    /// The event name.
    let name: String
    /// What its data must satisfy.
    let predicate: @Sendable (JSONView) -> Bool
    /// Its wake-up.
    let continuation: CheckedContinuation<JSONView, any Error>
}

/// No STUN or TURN: loopback calls use host candidates only (ES 4.2).
private struct NoServers: IceServerSource {
    /// None.
    func iceServers() async -> [IceServer] {
        []
    }
}

/// Why the rig failed.
enum NegotiationRigFailure: Error, CustomStringConvertible {
    /// The call peer exited with this status.
    case peerExited(Int32)
    /// The call peer answered a command with an error.
    case peerRefused(String, String)
    /// An identifier or a peer line did not have the expected shape.
    case malformed(String)
    /// The call ended while a test waited for something of it.
    case callEnded(String)

    /// A readable description for test failures.
    var description: String {
        switch self {
        case .callEnded(let what): what
        case .peerExited(let status): "the call peer exited with status \(status)"
        case .peerRefused(let command, let error): "the call peer refused \(command): \(error)"
        case .malformed(let what): "malformed \(what)"
        }
    }
}

