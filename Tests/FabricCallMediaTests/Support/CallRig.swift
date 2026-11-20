@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestTime
import FabricVoIP
import Foundation
import Synchronization

/// Fabric's real call stack against the aiortc call peer for the media tests, waiting on events only (docs/TESTING.md
/// section 2): `CallSessionRegistry` (FabricVoIP) driving a `WebRTCCallEngine` with the automated capture policy and the
/// silent audio device, signalling through a pipe to `call_peer.py` (`LinePeer`). The peer's tone is decoded and its
/// level measured in Fabric, then dropped: nothing reaches the Mac's speakers.
///
/// Nothing polls and nothing has a deadline; a wait that never ends is a hang the test run's guard reports. The peer's
/// output lines resume whatever waits for them (a command's answer, a `call_state` event, the pump that hands each
/// `signal` line to the registry), Fabric's state is read from the registry's `updates()` (`CallLog`) and its
/// submissions from `PipeSignalSender`. The registry's call timers run on a manual clock that never moves, so no call
/// deadline passes. The engine's synthetic frames run on another manual clock that the rig advances by one frame
/// interval for every frame the peer's video delivers to Fabric (`paceFrames`): Fabric's frames follow the peer's
/// real-time 30 frames a second (`CounterVideoTrack`, the L28 allowance of `call_peer.py`), and each advance draws exactly
/// one frame and pulls the received audio of that interval from WebRTC (`SilentAudioPump`, every 10 ms of the clock).
/// ICE, DTLS and media run on the loopback interface in WebRTC's and aiortc's own threads.
///
/// `run` starts the peer, runs the registry's background work, the pump (a tracked task of the call clock's activity, so
/// `settle()` covers what it hands the registry) and the frame pacing, runs the test body, then hangs up whatever is
/// left, settles the registry and stops the peer, also when the body throws. The pump can be held, so a test decides
/// when the peer's events reach Fabric (glare).
struct CallRig {
    /// Fabric's account.
    static let fabricUser = "@fabric:fabric.test"
    /// The peer's account.
    static let peerUser = "@aiortc:fabric.test"
    /// The room of every call.
    static let roomText = "!call:fabric.test"

    /// The clocks of the registry's call timers and the activity its tasks and the pump are tracked in; never advanced.
    let callTime: ManualTimeSource
    /// The clocks of the engine's synthetic frames, advanced one frame interval per remote frame.
    let engineTime: ManualTimeSource
    /// The engine under test.
    let engine: WebRTCCallEngine
    /// The session registry over it.
    let registry: CallSessionRegistry
    /// Fabric's signalling path to the peer.
    let sender: PipeSignalSender
    /// The aiortc call peer.
    let peer: LinePeer
    /// Whether the peer's events are handed to the registry.
    let inbound: InboundGate
    /// The room.
    let room: RoomId
    /// The room's sessions as the registry published them, and the waits for them.
    let sessions: CallLog
    /// What stopped the pump, when something did.
    let pumpFailure: PumpFailure
    /// The power-activity reason of this rig's engine, unique so `pmset` finds only its assertions.
    let powerReason: String

    /// Runs `body` against a fresh peer and stack; the caller's test needs the `.scratchDirectory` trait. The engine's
    /// capture follows `captureAccess`: receive-only audio by default, or under `.syntheticMicrophone` (a suite bundle's
    /// policy) a sending audio track that records the silent device's tone, never a microphone.
    static func run<T: Sendable>(
        captureAccess: CaptureAccessPolicy = .neverRequest, _ body: @Sendable (CallRig) async throws -> T
    ) async throws -> T {
        let peer = try LinePeer.launch(user: peerUser, folder: try TestScratch.newFolder(named: "call-peer"))
        let rig: CallRig
        do {
            rig = try await make(peer: peer, captureAccess: captureAccess)
        } catch {
            await peer.stop()
            throw error
        }
        let outcome: Result<T, any Error>
        do {
            outcome = .success(
                try await withThrowingTaskGroup(of: Void.self) { group in
                    let logged = await rig.registry.updates()
                    let paced = await rig.registry.updates()
                    group.addTask {
                        for await snapshot in logged where snapshot.call.room == rig.room {
                            rig.sessions.record(snapshot)
                        }
                    }
                    group.addTask { await rig.registry.run() }
                    group.addTask { await rig.paceFrames(paced) }
                    let pump = rig.callTime.activity.throwingRoot("callRig.pump") { try await rig.pump() }
                    let result: Result<T, any Error>
                    do {
                        result = .success(try await body(rig))
                    } catch {
                        result = .failure(error)
                    }
                    await rig.wind()
                    pump.cancel()
                    _ = await pump.result
                    group.cancelAll()
                    if let failure = rig.pumpFailure.failure {
                        throw failure
                    }
                    return try result.get()
                })
        } catch {
            outcome = .failure(error)
        }
        await peer.stop()
        return try outcome.get()
    }

    /// The stack over `peer`.
    private static func make(peer: LinePeer, captureAccess: CaptureAccessPolicy) async throws -> CallRig {
        guard let fabric = try? UserId(fabricUser), let room = try? RoomId(roomText) else {
            throw CallRigFailure.malformed("rig identifiers")
        }
        let reason = "Fabric call test \(UUID().uuidString)"
        let callTime = ManualTimeSource()
        let engineTime = ManualTimeSource()
        let engine = await WebRTCCallEngine(
            configuration: CallMediaConfiguration(captureAccess: captureAccess, audio: .silent, powerActivityReason: reason),
            time: engineTime.timeSource)
        let sender = PipeSignalSender(peer: peer, ownUser: fabricUser)
        let registry = CallSessionRegistry(
            ownUser: fabric, engine: engine, sender: sender, iceServers: NoIceServers(), time: callTime.timeSource)
        return CallRig(
            callTime: callTime, engineTime: engineTime, engine: engine, registry: registry, sender: sender, peer: peer,
            inbound: InboundGate(), room: room, sessions: CallLog(), pumpFailure: PumpFailure(), powerReason: reason)
    }

    /// Hands each of the peer's `signal` lines to the registry, in order, as it arrives and once the inbound gate is open.
    private func pump() async throws {
        do {
            guard let peerID = try? UserId(Self.peerUser) else {
                throw CallRigFailure.malformed("peer user")
            }
            for await event in peer.signals {
                try await inbound.passed()
                let type = try event.decode(String.self, at: "type")
                let content = try event.member("content")
                guard case .signal(let signal) = CallSignal.decode(type: type, content: content, sender: peerID) else {
                    throw CallRigFailure.malformed("peer signal \(type)")
                }
                await registry.receive(
                    signal, in: room, age: .unknown(.notReportedByServer), sinceReceipt: .zero, joinRule: .notPublic)
            }
        } catch is CancellationError {
            return
        } catch {
            pumpFailure.record(error)
            throw error
        }
    }

    /// Advances the engine's clock by one frame interval for every remote frame of each media session the room's calls
    /// prepare, so each frame the peer's video delivers draws exactly one synthetic frame; a session's frames end with
    /// the session.
    private func paceFrames(_ updates: TrackedStream<CallSessionSnapshot>) async {
        await withDiscardingTaskGroup { group in
            var paced: Set<MediaSessionID> = []
            for await snapshot in updates where snapshot.call.room == room {
                guard let media = snapshot.phase.mediaSession, paced.insert(media).inserted,
                    let frames = try? await engine.remoteVideoFrames(of: media)
                else {
                    continue
                }
                group.addTask {
                    for await _ in frames {
                        await engineTime.advance(by: SyntheticCapture.frameInterval)
                    }
                }
            }
        }
    }

    /// Hangs up the room's call and settles the registry's tasks and the pump.
    private func wind() async {
        inbound.open()
        try? await sender.release()
        await registry.hangUp(in: room)
        await callTime.settle()
    }

    /// Hangs up the room's call, waits for its ended snapshot and for the registry's tasks and the pump to settle, and
    /// returns what the registry still holds then.
    func hangUpAndSettle(_ call: CallKey) async throws -> RegistryActivity {
        await registry.hangUp(in: room)
        _ = try await sessions.first { $0.call == call && $0.phase.isEnded }
        await callTime.settle()
        return await registry.activity()
    }

    /// The room's session once a snapshot satisfies `matches`: at once when the latest one does, otherwise at the first
    /// change the registry publishes that does.
    func session(_ what: String = "a call session phase", where matches: @escaping @Sendable (CallSessionPhase) -> Bool) async throws -> CallSessionSnapshot {
        try await sessions.first(what) { matches($0.phase) }
    }

    /// The media session of `call` once it has one.
    func mediaSession(of call: CallKey) async throws -> MediaSessionID {
        let snapshot = try await sessions.first("the call's media session") { $0.call == call && $0.phase.mediaSession != nil }
        guard let media = snapshot.phase.mediaSession else {
            throw CallRigFailure.malformed("a snapshot without a media session")
        }
        return media
    }

    /// The peer's call description from the first `call_state` event, received before this call or after it, of a call
    /// `filter` selects in `phase`.
    func peerCall(in phase: String, _ filter: PeerCallFilter) async throws -> JSONView {
        try await peer.waitForEvent(named: "call_state") { data in
            guard (try? data.decode(String.self, at: "phase")) == phase else {
                return false
            }
            switch filter {
            case .any: return true
            case .call(let call): return (try? data.decode(String.self, at: "call_id")) == call.call.rawValue
            }
        }
    }

    /// Collects `count` remote frames whose counter reads, from a probe attached to `media` now; the session ending
    /// first fails the wait.
    func readableFrames(_ count: Int, of media: MediaSessionID) async throws -> [UInt16] {
        var counters: [UInt16] = []
        for await frame in try await engine.remoteVideoFrames(of: media) {
            if case .counter(let counter) = frame.counter {
                counters.append(counter)
            }
            if counters.count >= count {
                return counters
            }
        }
        throw CallRigFailure.sessionEnded("\(count) readable remote frames, \(counters.count) arrived")
    }

    /// The remote candidate types of `media`'s selected candidate pairs at the first remote video frame at which none is
    /// `prflx` (an address WebRTC learnt only from the peer's checks), or at the `frames`th frame: read once per frame the
    /// peer delivers, never on a timer, so a call whose signalled candidates never reach WebRTC answers `prflx` after a
    /// bounded number of frames; the session ending first fails the wait.
    func signalledRemoteCandidateTypes(of media: MediaSessionID, withinFrames frames: Int) async throws -> [String] {
        var seen = 0
        for await _ in try await engine.remoteVideoFrames(of: media) {
            seen += 1
            let types = try await engine.statistics(of: media).selectedRemoteCandidateTypes
            if (!types.isEmpty && !types.contains("prflx")) || seen >= frames {
                return types
            }
        }
        throw CallRigFailure.sessionEnded("the selected candidate pair after \(seen) frames")
    }

    /// Fabric's inbound audio of `media` at the first remote video frame at which it reports packets and a level above
    /// zero: the statistics are read once per frame the peer delivers, never on a timer; the session ending first fails
    /// the wait.
    func heardAudio(of media: MediaSessionID) async throws -> InboundAudio {
        for await _ in try await engine.remoteVideoFrames(of: media) {
            let audio = try await engine.statistics(of: media).audioIn
            if audio.packetsReceived > 0, case .reported(let level) = audio.level, level > 0 {
                return audio
            }
        }
        throw CallRigFailure.sessionEnded("aiortc's tone at Fabric")
    }
}

/// Which of the peer's calls a wait for its `call_state` selects.
enum PeerCallFilter: Sendable {
    /// Whichever call reaches the phase first.
    case any
    /// The peer's side of this call.
    case call(CallKey)
}

/// Whether the rig's pump hands the peer's events to the registry; a pump waiting at a held gate is a tracked wait.
final class InboundGate: Sendable {
    /// Open or held.
    private let state = Mutex(Flow.open)
    /// Woken at every change of `state`.
    private let changed = WakeSignal()

    /// An open gate.
    init() {}

    /// Returns once the gate is open, at once when it is; cancellation throws.
    func passed() async throws {
        while true {
            let generation = changed.generation
            if state.withLock({ $0 == .open }) {
                return
            }
            await changed.wait(since: generation)
            try Task.checkCancellation()
        }
    }

    /// Stops the flow.
    func hold() {
        state.withLock { $0 = .held }
        changed.notify()
    }

    /// Restarts the flow.
    func open() {
        state.withLock { $0 = .open }
        changed.notify()
    }
}

/// Whether events flow through a gate.
private enum Flow: Sendable {
    /// They flow.
    case open
    /// They wait.
    case held
}

/// The first error that stopped the rig's pump, thrown by `run` after the body.
final class PumpFailure: Sendable {
    /// The error, once the pump stopped on one.
    private let state = Mutex<(any Error)?>(nil)

    /// No failure yet.
    init() {}

    /// The recorded error.
    var failure: (any Error)? {
        state.withLock { $0 }
    }

    /// Keeps `error` unless an earlier one is kept.
    func record(_ error: any Error) {
        state.withLock { kept in
            if kept == nil {
                kept = error
            }
        }
    }
}

/// The room's session as the registry published it, fed by one subscription the rig holds from before the first call, so
/// no change is missed; each change wakes the waits it satisfies. Unlike the renegotiation rig's `SessionLog`, an ended
/// snapshot fails nothing: glare ends one call of the room while the other goes on.
final class CallLog: Sendable {
    /// The latest snapshot and the waits.
    private let state = Mutex(CallLogState())

    /// An empty log.
    init() {}

    /// The first snapshot from now on that satisfies `matches`, the latest one counting.
    func first(_ what: String = "a matching call snapshot", where matches: @escaping @Sendable (CallSessionSnapshot) -> Bool) async throws -> CallSessionSnapshot {
        try await PendingWaits.shared.awaiting(what) {
            try await matching(matches)
        }
    }

    /// Reads the current snapshot or parks until the registry reports a matching one.
    private func matching(_ matches: @escaping @Sendable (CallSessionSnapshot) -> Bool) async throws -> CallSessionSnapshot {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<CallSessionSnapshot, any Error>) in
            let found = state.withLock { state -> CallSessionSnapshot? in
                if let latest = state.latest, matches(latest) {
                    return latest
                }
                state.waiters.append(CallLogWaiter(matches: matches, continuation: continuation))
                return nil
            }
            if let found {
                continuation.resume(returning: found)
            }
        }
    }

    /// Records `snapshot` and wakes the waits it satisfies.
    func record(_ snapshot: CallSessionSnapshot) {
        let due = state.withLock { state -> [CheckedContinuation<CallSessionSnapshot, any Error>] in
            state.latest = snapshot
            let due = state.waiters.filter { $0.matches(snapshot) }
            state.waiters.removeAll { $0.matches(snapshot) }
            return due.map(\.continuation)
        }
        for continuation in due {
            continuation.resume(returning: snapshot)
        }
    }
}

/// The log's latest snapshot and its waits.
private struct CallLogState: Sendable {
    /// The latest snapshot of the room's session.
    var latest: CallSessionSnapshot?
    /// Waits for a snapshot.
    var waiters: [CallLogWaiter] = []
}

/// A wait for a snapshot.
private struct CallLogWaiter: Sendable {
    /// What the snapshot must satisfy.
    let matches: @Sendable (CallSessionSnapshot) -> Bool
    /// Its wake-up.
    let continuation: CheckedContinuation<CallSessionSnapshot, any Error>
}

extension CallSessionPhase {
    /// Whether the session ended.
    var isEnded: Bool {
        if case .ended = self { true } else { false }
    }
}

/// Why a media-test rig step failed.
enum CallRigFailure: Error, CustomStringConvertible {
    /// An identifier or a peer line did not have the expected shape.
    case malformed(String)
    /// The media session ended while a test waited for something of it.
    case sessionEnded(String)

    /// A readable description for test failures.
    var description: String {
        switch self {
        case .malformed(let what): "malformed \(what)"
        case .sessionEnded(let what): "the media session ended before \(what)"
        }
    }
}

/// No STUN or TURN: loopback calls use host candidates only (ES 4.2, TURN is a weaker oracle).
struct NoIceServers: IceServerSource {
    /// None.
    func iceServers() async -> [IceServer] {
        []
    }
}
