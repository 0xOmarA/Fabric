import FabricAppRole
import FabricCallMedia
import FabricCore
import FabricProtocol
import FabricVoIP
import Synchronization

/// The call media of a calls capability test: an engine that stands where WebRTC and the Mac's microphone and camera
/// answer (the `calls` row of `InterfaceParts`' test column), so the registry, the signalling sends, the intake, the
/// call window and the ring mirror above it are the shipping composition's.
///
/// The engine prepares a session at once, makes the offer and answer SDPs below, and records the descriptions the
/// signalling handed it (the peer's offer it answered, the peer's answer it accepted). A session's event stream stays
/// open until the session ends and reports the connection only when the test says the network connected it
/// (`connect(_:)`), so a call is connected exactly when the test says.
///
/// ```swift
/// let media = AnsweringCallMedia()
/// let app = try await scenario.launchApp(calls: media)
/// media.engine.connect(session)
/// ```
@MainActor
final class AnsweringCallMedia: CallMediaMaking {
    /// The engine every account's calls use.
    let engine = AnsweringCallEngine()

    /// Media whose engine answers.
    init() {}

    /// The answering engine, no pictures, no picked screens and no picker.
    func media() -> CallMediaParts {
        CallMediaParts(engine: engine, surfaces: NoCallPictures(), screens: NoPickedScreens(), picker: NoScreenPicker())
    }
}

/// A media engine that answers at once (see `AnsweringCallMedia`).
final class AnsweringCallEngine: CallMediaEngine {
    /// The offer this engine makes: one audio section, origin 1.
    static let offerSDP = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
    /// The answer this engine makes: one audio section, origin 2.
    static let answerSDP = "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"

    /// What the engine did.
    private let state = Mutex(AnsweringEngineRecord())

    /// An engine with no session.
    init() {}

    /// The sessions prepared, in order.
    var prepared: [MediaSessionID] {
        state.withLock { $0.prepared }
    }

    /// The sessions ended, in order.
    var ended: [MediaSessionID] {
        state.withLock { $0.ended }
    }

    /// The SDPs of the peer's offers this engine answered, in order.
    var answeredOffers: [String] {
        state.withLock { $0.answeredOffers }
    }

    /// The SDPs of the peer's answers this engine accepted, in order.
    var acceptedAnswers: [String] {
        state.withLock { $0.acceptedAnswers }
    }

    /// Reports that the network connected `session`'s call.
    func connect(_ session: MediaSessionID) {
        let stream = state.withLock { $0.streams[session] }
        stream?.yield(.connection(.connected))
    }

    /// Creates a session.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        state.withLock { state in
            let session = MediaSessionID(UInt64(state.prepared.count + 1))
            state.prepared.append(session)
            return session
        }
    }

    /// The offer.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        SignallingPayload(SessionDescription(type: .offer, sdp: Self.offerSDP))
    }

    /// Records the peer's offer and makes the answer.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        state.withLock { $0.answeredOffers.append(offer.revealForEngine().sdp) }
        return SignallingPayload(SessionDescription(type: .answer, sdp: Self.answerSDP))
    }

    /// Records the peer's answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {
        state.withLock { $0.acceptedAnswers.append(answer.revealForEngine().sdp) }
    }

    /// Ignores remote candidates: the network is the test's.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}

    /// Ignores holds: these calls are never renegotiated.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {}

    /// Adds nothing: these calls are never renegotiated.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {}

    /// Removes nothing.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}

    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}

    /// Ignores mute changes.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}

    /// Ignores stream descriptions.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Shares nothing: these calls are never placed by sharing.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {}

    /// The session's events, open until the session ends; an ended session's stream ends at once.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        let open = state.withLock { state in
            guard !state.ended.contains(session) else {
                return false
            }
            state.streams[session] = events.continuation
            return true
        }
        if !open {
            events.continuation.finish()
        }
        return events.stream
    }

    /// Records the end and ends the session's events.
    func end(_ session: MediaSessionID) async {
        let stream = state.withLock { state in
            state.ended.append(session)
            return state.streams.removeValue(forKey: session)
        }
        stream?.finish()
    }
}

/// What the answering engine recorded.
private struct AnsweringEngineRecord {
    /// Sessions prepared, in order.
    var prepared: [MediaSessionID] = []
    /// Sessions ended, in order.
    var ended: [MediaSessionID] = []
    /// The peer's offers answered, in order.
    var answeredOffers: [String] = []
    /// The peer's answers accepted, in order.
    var acceptedAnswers: [String] = []
    /// The open event streams, by session.
    var streams: [MediaSessionID: TrackedStream<CallMediaEvent>.Continuation] = [:]
}
