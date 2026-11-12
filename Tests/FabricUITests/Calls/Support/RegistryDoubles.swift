import FabricCore
import FabricProtocol
import FabricVoIP
import Synchronization

/// A media engine that answers at once and records which media sessions it prepared and ended, so a test sees
/// that pressing hang up in the window released the media of the call.
final class ScriptedEngine: CallMediaEngine {
    /// The recorded state.
    private let state = Mutex(ScriptedEngineState())

    /// Sessions prepared and not ended.
    var live: Set<MediaSessionID> {
        state.withLock { Set($0.prepared).subtracting($0.ended) }
    }

    /// Sessions ended, in order.
    var ended: [MediaSessionID] {
        state.withLock { $0.ended }
    }

    /// The capture plans of the prepared sessions, in order.
    var plans: [CapturePlan] {
        state.withLock { $0.plans }
    }

    /// The renegotiating operations asked of the engine, in order.
    var operations: [EngineOperation] {
        state.withLock { $0.operations }
    }

    /// Creates a session.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        state.withLock { state in
            state.next += 1
            let session = MediaSessionID(state.next)
            state.prepared.append(session)
            state.plans.append(request.capture)
            return session
        }
    }

    /// An offer with one audio section.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        SignallingPayload(SessionDescription(type: .offer, sdp: Self.sdp))
    }

    /// An answer with one audio section.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        SignallingPayload(SessionDescription(type: .answer, sdp: Self.sdp))
    }

    /// Accepts any answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {}

    /// Ignores remote candidates.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}

    /// Records the hold.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {
        state.withLock { $0.operations.append(.setHold(change)) }
    }

    /// Records the added video, which starts at once.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {
        state.withLock { $0.operations.append(.addVideo(video)) }
    }

    /// Records the removal.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {
        state.withLock { $0.operations.append(.removeVideo(stream)) }
    }

    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}

    /// Records the mute change.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ mute: MuteState) async {
        state.withLock { $0.operations.append(.setMute(track, mute)) }
    }

    /// Records a tone sent.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {
        state.withLock { $0.operations.append(.sendTone(tone)) }
    }

    /// Ignores stream descriptions.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Shares nothing: these calls are never placed by sharing.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {}

    /// A stream that ends with the session.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        events.continuation.finish()
        return events.stream
    }

    /// Records the end.
    func end(_ session: MediaSessionID) async {
        state.withLock { $0.ended.append(session) }
    }

    /// An SDP with one audio section.
    private static let sdp = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\n"
}

/// The engine's recorded state.
private struct ScriptedEngineState: Sendable {
    /// The last session number.
    var next: UInt64 = 0
    /// Sessions prepared, in order.
    var prepared: [MediaSessionID] = []
    /// Sessions ended, in order.
    var ended: [MediaSessionID] = []
    /// The capture plans of the prepared sessions, in order.
    var plans: [CapturePlan] = []
    /// The renegotiating operations, in order.
    var operations: [EngineOperation] = []
}

/// What a call asked of the engine beyond setting up and ending its media.
enum EngineOperation: Sendable, Equatable {
    /// A hold or resume.
    case setHold(HoldChange)
    /// A video track added.
    case addVideo(AddedVideo)
    /// A video track removed.
    case removeVideo(MediaStreamID)
    /// A local track muted or unmuted.
    case setMute(LocalTrackKind, MuteState)
    /// `sendTone`.
    case sendTone(DialTone)
}

/// A signalling path that accepts every send and reports nothing.
struct SilentSender: CallSignalSender {
    /// Accepts the send.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {}

    /// Nothing is pending.
    func cancelPending(_ call: CallKey) async {}
}

/// No ICE servers: host and reflexive candidates only.
struct NoIceServers: IceServerSource {
    /// None.
    func iceServers() async -> [IceServer] {
        []
    }
}

/// A signalling path that accepts every send and keeps each submission's reporter, so a test reports the delivery of
/// the signal a call waits on (the invite of a call it places) when the call's scenario has it delivered.
final class DeliveringSender: CallSignalSender {
    /// The reporters of the submissions, by event type, in order.
    private let reporters = Mutex<[String: [CallSignalReporter]]>([:])

    /// Keeps the submission's reporter.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        reporters.withLock { $0[signal.eventType, default: []].append(reporter) }
    }

    /// Nothing is pending that this sender would cancel.
    func cancelPending(_ call: CallKey) async {}

    /// Reports the last submitted signal of `type` as delivered as `event`; returns whether one was submitted.
    func deliverLast(_ type: String, as event: EventId) async -> Bool {
        guard let reporter = reporters.withLock({ $0[type]?.last }) else {
            return false
        }
        await reporter.report(.delivered(event))
        return true
    }
}
