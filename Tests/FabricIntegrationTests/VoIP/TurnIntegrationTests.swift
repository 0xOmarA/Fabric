import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestDoubles
import FabricTestHarness
import FabricTestTime
import FabricVoIP
import Synchronization
import Testing

/// TURN credentials from tuwunel through the real coordinator (ES 1.6.4, V8).
@Suite struct TurnIntegrationTests {
    /// tuwunel serves its TURN URIs and an HMAC credential; the proxy appends two invalid URIs. The cache drops
    /// exactly those, strips `transport` from the STUN URI, and the call proceeds: the engine is prepared with
    /// the valid servers and the invite is submitted.
    @Test func invalidTurnUriIsDroppedAndCallProceeds() async throws {
        try await NetFixture.with(configuration: ServerConfiguration(turn: .configured(ttl: .seconds(3_600)))) { fixture in
            // Arrange
            try await fixture.proxy.addRule(
                .exactPath("/_matrix/client/v3/voip/turnServer", method: .get),
                .rewrite([.append(path: "uris", values: ["turn://127.0.0.1:3478", "turn:127.0.0.1:99999"])]))
            let cache = TurnCredentialCache(sender: fixture.coordinator, account: fixture.account, time: fixture.clocks.timeSource)
            let engine = RecordingEngine()
            let sender = RecordingSender()
            let registry = CallSessionRegistry(
                ownUser: fixture.alice.userID, engine: engine, sender: sender, iceServers: cache, time: fixture.clocks.timeSource)
            let room = try await fixture.createRoom(name: "call")

            // Act
            _ = try await registry.startCall(
                in: room, target: .anyMember, media: .voice, capture: CapturePlan(audio: .receiveOnly, video: .none))
            await fixture.clocks.advance(by: .milliseconds(200))
            await registry.fireDueTimers()
            let state = await cache.state

            // Assert
            let servers = engine.requests.first?.iceServers ?? []
            #expect(servers.map { $0.uris.map(\.description) } == [["stun:127.0.0.1:3478"], ["turn:127.0.0.1:3478?transport=udp"]])
            guard case .turn(let credential) = servers.last?.credential else {
                Issue.record("the TURN entry has no credential")
                return
            }
            #expect(credential.username.hasSuffix(":\(fixture.alice.userID.rawValue)"))
            guard case .servers(let configuration) = state else {
                Issue.record("expected cached servers, got \(state)")
                return
            }
            #expect(configuration.dropped == [.authorityForm, .invalidPort])
            #expect(sender.types == ["m.call.invite"])
        }
    }
}

/// A media engine that records prepared sessions and answers at once.
private final class RecordingEngine: CallMediaEngine {
    /// The requests in order.
    private let recorded = Mutex<[MediaSessionRequest]>([])

    /// The requests in order.
    var requests: [MediaSessionRequest] {
        recorded.withLock { $0 }
    }

    /// Records the request.
    func prepare(_ request: MediaSessionRequest) async throws(CallMediaFailure) -> MediaSessionID {
        recorded.withLock { requests in
            requests.append(request)
            return MediaSessionID(UInt64(requests.count))
        }
    }

    /// A voice offer.
    func makeOffer(_ session: MediaSessionID, _ restart: IceRestart) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        SignallingPayload(SessionDescription(type: .offer, sdp: "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n"))
    }

    /// A voice answer.
    func answer(_ session: MediaSessionID, _ offer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) -> SignallingPayload<SessionDescription> {
        SignallingPayload(SessionDescription(type: .answer, sdp: "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\na=mid:0\r\n"))
    }

    /// Nothing to apply.
    func accept(_ session: MediaSessionID, _ answer: SignallingPayload<SessionDescription>) async throws(CallMediaFailure) {}

    /// Nothing to apply.
    func addRemote(_ session: MediaSessionID, _ candidates: SignallingPayload<[IceCandidate]>) async {}

    /// Ignores holds: these calls are never renegotiated.
    func setHold(_ session: MediaSessionID, _ change: HoldChange) async {}

    /// Adds nothing: these calls are never renegotiated.
    func addVideo(_ session: MediaSessionID, _ video: AddedVideo) async throws(CallMediaFailure) {}

    /// Removes nothing.
    func removeVideo(_ session: MediaSessionID, _ stream: MediaStreamID) async {}

    /// Rolls nothing back.
    func rollback(_ session: MediaSessionID) async {}

    /// Nothing to mute.
    func setMute(_ session: MediaSessionID, _ track: LocalTrackKind, _ state: MuteState) async {}
    /// Sends no tone.
    func sendTone(_ session: MediaSessionID, _ tone: DialTone) async {}

    /// Ignores stream descriptions.
    func describeRemoteStreams(_ session: MediaSessionID, _ description: RemoteStreamDescription) async {}

    /// Shares nothing: these calls are never placed by sharing.
    func shareScreen(_ session: MediaSessionID, _ selection: ScreenShareSelection) async throws(CallMediaFailure) {}

    /// A stream that ends at once.
    func events(_ session: MediaSessionID) -> TrackedStream<CallMediaEvent> {
        let events = TrackedStream<CallMediaEvent>.makeStream()
        events.continuation.finish()
        return events.stream
    }

    /// Nothing to release.
    func end(_ session: MediaSessionID) async {}
}

/// A signalling path that records submitted event types.
private final class RecordingSender: CallSignalSender {
    /// The types in order.
    private let recorded = Mutex<[String]>([])

    /// The types in order.
    var types: [String] {
        recorded.withLock { $0 }
    }

    /// Records the type.
    func submit(_ signal: OutgoingCallSignal, reporter: CallSignalReporter) async throws(CallSignalFailure) {
        recorded.withLock { $0.append(signal.eventType) }
    }

    /// Nothing pending.
    func cancelPending(_ call: CallKey) async {}
}
