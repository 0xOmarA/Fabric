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
/// The engine prepares a session at once, makes the offer and answer SDPs below (with a video section when the
/// session's capture plan sends video, as WebRTC adds a video transceiver for a camera), and records the capture plans
/// it was asked for and the descriptions the signalling handed it (the peer's offer it answered, the peer's answer it
/// accepted). A session's event stream stays open until the session ends and reports the connection only when the
/// test says the network connected it (`connect(_:)`), so a call is connected exactly when the test says.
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
    /// The offer this engine makes for a voice call: one audio section, origin 1.
    static let offerSDP = "v=0\r\no=- 1 1 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
    /// The answer this engine makes for a voice call: one audio section, origin 2.
    static let answerSDP = "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
    /// The offer this engine makes for a session that sends video: an audio and a video section, origin 3.
    static let videoOfferSDP =
        "v=0\r\no=- 3 3 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
        + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
    /// The answer this engine makes for a session that sends video: an audio and a video section, origin 4.
    static let videoAnswerSDP =
        "v=0\r\no=- 4 4 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"
        + "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=sendrecv\r\n"

    /// What the engine did.
    private let state = Mutex(AnsweringEngineRecord())

    /// An engine with no session.
    init() {}

    /// The sessions prepared, in order.
    var prepared: [MediaSessionID] {
        state.withLock { $0.prepared }
    }

    /// The ICE servers each session was prepared with, in order.
    var preparedServers: [[IceServer]] {
        state.withLock { $0.servers }
    }

    /// The capture plans of the sessions prepared, in order.
    var preparedCaptures: [CapturePlan] {
        state.withLock { state in state.prepared.compactMap { state.captures[$0] } }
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

    /// How many event streams this engine handed out are neither finished nor released by their reader: a session's
    /// stream ends when the session ends or when its events are asked for again.
    var openStreams: Int {
        state.withLock { $0.openStreams }
    }

    /// Reports that the network connected `session`'s call, and then, as WebRTC does at each connection, whether its
    /// audio carries telephone tones: only when the peer's description for the session names a `telephone-event` codec
    /// (WebRTC's `canInsertDtmf` rule, stood in for here; `AiortcToneCallsTests` checks the rule itself).
    func connect(_ session: MediaSessionID) {
        let (stream, remote) = state.withLock { ($0.streams[session], $0.remote[session]) }
        stream?.yield(.connection(.connected))
        let tones = remote?.contains("telephone-event/") == true
        stream?.yield(.keypad(tones ? .available : .unavailable))
    }

    /// The tones sent, in order, with their session.
    var sentTones: [SentTone] {
        state.withLock { $0.tones }
    }

    /// Creates a session capturing as `request` says.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        state.withLock { state in
            let session = MediaSessionID(UInt64(state.prepared.count + 1))
            state.prepared.append(session)
            state.captures[session] = request.capture
            state.servers.append(request.iceServers)
            return session
        }
    }

    /// The offer: with a video section when the session sends video.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        let sdp = sendsVideo(session) ? Self.videoOfferSDP : Self.offerSDP
        return SignallingPayload(SessionDescription(type: .offer, sdp: sdp))
    }

    /// Records the peer's offer and makes the answer: with a video section when the session sends video.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure)
        -> SignallingPayload<SessionDescription>
    {
        state.withLock { state in
            let sdp = offer.revealForEngine().sdp
            state.answeredOffers.append(sdp)
            state.remote[session] = sdp
        }
        let sdp = sendsVideo(session) ? Self.videoAnswerSDP : Self.answerSDP
        return SignallingPayload(SessionDescription(type: .answer, sdp: sdp))
    }

    /// Records the peer's answer.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {
        state.withLock { state in
            let sdp = answer.revealForEngine().sdp
            state.acceptedAnswers.append(sdp)
            state.remote[session] = sdp
        }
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

    /// Records the tone.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {
        state.withLock { $0.tones.append(SentTone(session: session, tone: tone)) }
    }

    /// Ignores stream descriptions.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Shares nothing: these calls are never placed by sharing.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {}

    /// The session's events, open until the session ends; an ended session's stream ends at once. Asking again
    /// finishes the stream handed out before, so no reader is left waiting on a stream nothing feeds any more.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        state.withLock { $0.openStreams += 1 }
        events.continuation.onTermination = { [weak self] _ in
            self?.state.withLock { $0.openStreams -= 1 }
        }
        let opened = state.withLock { state -> (open: Bool, replaced: TrackedStream<CallMediaEvent>.Continuation?) in
            guard !state.ended.contains(session) else {
                return (false, nil)
            }
            let replaced = state.streams[session]
            state.streams[session] = events.continuation
            return (true, replaced)
        }
        opened.replaced?.finish()
        if !opened.open {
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

    /// Whether `session`'s capture plan sends video; an unknown session sends none.
    private func sendsVideo(_ session: MediaSessionID) -> Bool {
        switch state.withLock({ $0.captures[session]?.video }) {
        case .camera, .screen, .synthetic: true
        case .none?, nil: false
        }
    }
}

/// What the answering engine recorded.
private struct AnsweringEngineRecord {
    /// Sessions prepared, in order.
    var prepared: [MediaSessionID] = []
    /// The capture plan of each session prepared.
    var captures: [MediaSessionID: CapturePlan] = [:]
    /// The ICE servers of each session prepared, in order.
    var servers: [[IceServer]] = []
    /// Sessions ended, in order.
    var ended: [MediaSessionID] = []
    /// The peer's offers answered, in order.
    var answeredOffers: [String] = []
    /// The peer's answers accepted, in order.
    var acceptedAnswers: [String] = []
    /// The open event streams, by session.
    var streams: [MediaSessionID: TrackedStream<CallMediaEvent>.Continuation] = [:]
    /// The event streams handed out and not ended yet.
    var openStreams = 0
    /// The tones sent, in order.
    var tones: [SentTone] = []
    /// The peer's last description of each session.
    var remote: [MediaSessionID: String] = [:]
}

/// A tone the answering engine was asked to send.
struct SentTone: Sendable, Equatable {
    /// Its session.
    let session: MediaSessionID
    /// The tone.
    let tone: DialTone
}
