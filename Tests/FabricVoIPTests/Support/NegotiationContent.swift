import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP

/// `m.call.negotiate` contents and the descriptions they carry, as a version 1 peer sends them, for the negotiation
/// tests (spec `m.call.negotiate`, WebRTC's hold): an audio section `mid:0`, optionally a camera section `mid:1` and a
/// screen section `mid:2`, each with the direction the test names.
enum NegotiationContent {
    /// An SDP with an audio section of `audio`'s direction, and a video section of `video`'s and a second video section
    /// of `screen`'s when given.
    static func sdp(audio: String, video: String? = nil, screen: String? = nil) -> String {
        let header = "v=0\r\no=- 2 2 IN IP4 127.0.0.1\r\ns=-\r\nt=0 0\r\n"
        let audioSection = "m=audio 9 UDP/TLS/RTP/SAVPF 111\r\nc=IN IP4 0.0.0.0\r\na=mid:0\r\na=\(audio)\r\n"
        let videoSection = video.map { "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=mid:1\r\na=\($0)\r\n" } ?? ""
        let screenSection = screen.map { "m=video 9 UDP/TLS/RTP/SAVPF 96\r\nc=IN IP4 0.0.0.0\r\na=mid:2\r\na=\($0)\r\n" } ?? ""
        return header + audioSection + videoSection + screenSection
    }

    /// An `m.call.negotiate` of `type` (`offer` or `answer`) carrying `sdp`, with `metadata` when given.
    static func negotiate(
        _ call: String, party: String, type: String, sdp: String, lifetime: Int64 = 90_000, metadata: JSONValue? = nil
    ) -> JSONValue {
        var members = identity(call, party: party, version: "1") + [
            .init(key: "lifetime", value: .number(JSONNumber(lifetime))),
            .init(key: "description", value: ["type": .string(type), "sdp": .string(sdp)]),
        ]
        if let metadata {
            members.append(.init(key: "sdp_stream_metadata", value: metadata))
        }
        return .object(JSONObject(members: members))
    }

    /// An `m.call.invite` for anyone carrying a voice offer, of `version`, with `metadata` when given.
    static func invite(_ call: String, party: String?, version: JSONValue = "1", video: Bool = false, metadata: JSONValue? = nil) -> JSONValue {
        var members = identity(call, party: party, version: version) + [
            .init(key: "lifetime", value: 90_000),
            .init(key: "offer", value: ["type": "offer", "sdp": .string(sdp(audio: "sendrecv", video: video ? "sendrecv" : nil))]),
        ]
        if let metadata {
            members.append(.init(key: "sdp_stream_metadata", value: metadata))
        }
        return .object(JSONObject(members: members))
    }

    /// An `m.call.answer` of `version` sending audio, with `metadata` when given.
    static func answer(_ call: String, party: String?, version: JSONValue = "1", metadata: JSONValue? = nil) -> JSONValue {
        var members = identity(call, party: party, version: version) + [
            .init(key: "answer", value: ["type": "answer", "sdp": .string(sdp(audio: "sendrecv"))])
        ]
        if let metadata {
            members.append(.init(key: "sdp_stream_metadata", value: metadata))
        }
        return .object(JSONObject(members: members))
    }

    /// Bob's `sdp_stream_metadata` describing one `m.usermedia` stream.
    static let bobsStreams: JSONValue = ["bob-usermedia": ["purpose": "m.usermedia"]]

    /// The streams an outgoing signal describes; nothing for a signal that describes none.
    static func streams(of submission: Submission) -> [DescribedStream] {
        switch submission.signal.kind {
        case .invite(_, _, _, let streams), .answer(_, let streams), .negotiate(_, _, let streams), .streamMetadataChanged(let streams):
            streams
        case .candidates, .selectAnswer, .reject, .hangup:
            []
        }
    }

    /// The type of the description a submitted `m.call.negotiate` carries; nothing for any other signal.
    static func descriptionType(of submission: Submission) -> SessionDescriptionType? {
        guard case .negotiate(let description, _, _) = submission.signal.kind else {
            return nil
        }
        return description.descriptionType
    }

    /// The common members.
    private static func identity(_ call: String, party: String?, version: JSONValue) -> [JSONObject.Member] {
        [.init(key: "call_id", value: .string(call)), .init(key: "version", value: version)]
            + (party.map { [JSONObject.Member(key: "party_id", value: .string($0))] } ?? [])
    }
}

/// Calls brought to `connected` through the registry, for the negotiation tests.
enum ConnectedCalls {
    /// The media session of the room's first call.
    static let media = MediaSessionID(1)

    /// Bob calls with an invite of `version` describing `metadata`, the account answers with `capture`, the answer is
    /// delivered and ICE connects; the account is the callee (polite).
    static func asCallee(
        _ harness: SessionHarness, in room: RoomId, call: String = "c1", version: JSONValue = "1", metadata: JSONValue? = NegotiationContent.bobsStreams,
        capture: CapturePlan = SessionHarness.capture
    ) async {
        await harness.remote(
            "m.call.invite", NegotiationContent.invite(call, party: version == 0 ? nil : "BOBPARTY", version: version, metadata: metadata), in: room)
        await harness.registry.answer(in: room, capture: capture)
        await harness.advance(.milliseconds(200))
        await harness.sender.last("m.call.answer").reporter.report(.delivered(TestIDs.event("answer")))
        await harness.registry.deliver(.connection(.connected), from: media)
    }

    /// The account calls Bob with `capture`, the invite is delivered, Bob answers with `version` describing `metadata`
    /// and ICE connects; the account is the caller (impolite).
    static func asCaller(
        _ harness: SessionHarness, in room: RoomId, version: JSONValue = "1", metadata: JSONValue? = NegotiationContent.bobsStreams,
        capture: CapturePlan = SessionHarness.capture
    ) async throws -> CallKey {
        let call = try await harness.registry.startCall(
            in: room, target: .user(SessionHarness.bob), media: capture.video == .none ? .voice : .video, capture: capture)
        await harness.advance(.milliseconds(200))
        await harness.sender.last("m.call.invite").reporter.report(.delivered(TestIDs.event("invite")))
        await harness.remote(
            "m.call.answer",
            NegotiationContent.answer(call.call.rawValue, party: version == 0 ? nil : "BOBONE", version: version, metadata: metadata), in: room)
        await harness.registry.deliver(.connection(.connected), from: media)
        return call
    }

    /// Asks for `change` in the room's call, records what the request did, then hangs up before collecting the
    /// outcome: a refused change is `unavailable` or failed at once, and one that wrongly started a negotiation ends
    /// as `failed(.callEnded)` instead of waiting for an answer, so no test can hang on it.
    static func attempt(_ change: CallMediaChange, _ harness: SessionHarness, in room: RoomId) async -> ChangeAttempt {
        let operations = harness.engine.operations.count
        let sent = harness.sender.types.count
        let request = await harness.registry.requestChange(change, in: room)
        let attempt = ChangeAttempt(
            outcome: .unavailable, operations: Array(harness.engine.operations.dropFirst(operations)),
            sent: Array(harness.sender.types.dropFirst(sent)))
        await harness.registry.hangUp(in: room)
        return attempt.settled(await request.outcome())
    }

    /// The connected party of the room's call, when it is connected or renegotiating.
    static func party(_ harness: SessionHarness, in room: RoomId) async -> ConnectedParty? {
        switch await harness.phase(in: room) {
        case .connected(let party, _), .renegotiating(let party, _), .connecting(let party, _): party
        case .preparingInvite, .inviting, .incoming, .answering, .ended, nil: nil
        }
    }
}

/// What one change request did before the call was hung up, and its outcome.
struct ChangeAttempt: Sendable {
    /// The outcome.
    let outcome: MediaChangeOutcome
    /// The engine operations the request caused.
    let operations: [EngineOperation]
    /// The event types the request sent.
    let sent: [String]

    /// The attempt with its outcome.
    func settled(_ outcome: MediaChangeOutcome) -> ChangeAttempt {
        ChangeAttempt(outcome: outcome, operations: operations, sent: sent)
    }
}
