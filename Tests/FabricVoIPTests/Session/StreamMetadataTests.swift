import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// `sdp_stream_metadata` through the session machine (spec `voip_events.md` "Streams", CR-W14-17 (1), (5)): the one
/// stream Fabric sends is described in its invite, answer and negotiations and in mute changes, and the peer's
/// description reaches the engine before the description it came with, from the selected party only.
@Suite struct StreamMetadataTests {
    /// The room of every test.
    private let room = TestIDs.room("streams")
    /// A camera call's capture.
    private static let camera = CapturePlan(audio: .microphone, video: .camera(.systemDefault))
    /// A voice call's capture.
    private static let voice = CapturePlan(audio: .microphone, video: .none)
    /// A call placed by sharing.
    private static let share = CapturePlan(audio: .microphone, video: .screen(ScreenShareSelection(contentID: "window-1")))

    /// A camera call's invite lists its one `m.usermedia` stream with both tracks sending, and the answer to a voice
    /// invite lists its stream with the audio sending and `video_muted`, on the wire as on the signal.
    @Test func outgoingInviteAndAnswerDescribeTheirStreams() async throws {
        // Arrange
        let caller = SessionHarness()
        let callee = SessionHarness()
        await callee.remote("m.call.invite", CallContent.invite("voice-call", party: "BOBPARTY"), in: room)

        // Act
        _ = try await caller.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: Self.camera)
        await caller.advance(.milliseconds(200))
        await callee.registry.answer(in: room, capture: Self.voice)
        await callee.advance(.milliseconds(200))

        // Assert
        let invite = caller.sender.last("m.call.invite")
        let answer = callee.sender.last("m.call.answer")
        #expect(Self.streams(of: invite) == [Self.userMedia(audio: .unmuted, video: .unmuted)])
        #expect(Self.streams(of: answer) == [Self.userMedia(audio: .unmuted, video: .muted)])
        #expect(
            try Self.wireMetadata(of: invite)
                == [WireStream(id: "fabric-usermedia", purpose: "m.usermedia", audioMuted: false, videoMuted: false)])
        #expect(
            try Self.wireMetadata(of: answer)
                == [WireStream(id: "fabric-usermedia", purpose: "m.usermedia", audioMuted: false, videoMuted: true)])
    }

    /// A call placed by sharing prepares the screen with the microphone and describes exactly one stream, its own
    /// `fabric-screenshare` with purpose `m.screenshare`, holding both tracks.
    @Test func callPlacedBySharingDescribesOneScreenShareStream() async throws {
        // Arrange
        let harness = SessionHarness()

        // Act
        _ = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: Self.share)
        await harness.advance(.milliseconds(200))

        // Assert
        let invite = harness.sender.last("m.call.invite")
        #expect(harness.engine.requests[MediaSessionID(1)]?.capture == Self.share)
        #expect(
            try Self.wireMetadata(of: invite)
                == [WireStream(id: "fabric-screenshare", purpose: "m.screenshare", audioMuted: false, videoMuted: false)])
    }

    /// A mute during a call is sent once in `m.call.sdp_stream_metadata_changed`; muting a track that is already
    /// muted, or the screen of a call that shares none, sends nothing; the ICE restart's negotiation describes the
    /// mute state at that time.
    @Test func mutesAreSentOnceAndNegotiationsDescribeThem() async throws {
        // Arrange
        let harness = SessionHarness()
        _ = try await self.connectedCall(harness, capture: Self.camera)
        let before = harness.sender.types

        // Act
        await harness.registry.setMute(.camera, .muted, in: room)
        await harness.registry.setMute(.camera, .muted, in: room)
        await harness.registry.setMute(.screen, .muted, in: room)
        await harness.registry.networkChanged()
        await harness.advance(.milliseconds(200))

        // Assert
        #expect(harness.sender.types == before + ["m.call.sdp_stream_metadata_changed", "m.call.negotiate"])
        let changed = harness.sender.last("m.call.sdp_stream_metadata_changed")
        let negotiate = harness.sender.last("m.call.negotiate")
        #expect(Self.streams(of: changed) == [Self.userMedia(audio: .unmuted, video: .muted)])
        #expect(Self.streams(of: negotiate) == [Self.userMedia(audio: .unmuted, video: .muted)])
        #expect(
            try Self.wireMetadata(of: changed)
                == [WireStream(id: "fabric-usermedia", purpose: "m.usermedia", audioMuted: false, videoMuted: true)])
    }

    /// Stop Sharing while a call placed by sharing rings mutes the screen at once and is sent again in one
    /// `m.call.sdp_stream_metadata_changed` right after the answer is selected, because the invite described the
    /// screen as sending.
    @Test func muteWhileRingingIsSentAgainOnceTheAnswerIsSelected() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: Self.share)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.registry.setMute(.screen, .muted, in: room)
        let ringing = harness.sender.types
        await harness.remote("m.call.answer", Self.answer(call.call.rawValue, party: "BOBONE", metadata: nil), in: room)

        // Assert
        #expect(harness.engine.operations.contains(.setMute(MediaSessionID(1), .screen, .muted)))
        #expect(ringing == ["m.call.invite"])
        #expect(harness.sender.types == ["m.call.invite", "m.call.select_answer", "m.call.sdp_stream_metadata_changed"])
        #expect(
            Self.streams(of: harness.sender.last("m.call.sdp_stream_metadata_changed"))
                == [DescribedStream(id: LocalStream.screenShareID, purpose: .screenShare, audio: .unmuted, video: .muted)])
    }

    /// A mute undone before the answer leaves the invite's description true, so nothing is sent again.
    @Test func muteUndoneWhileRingingIsNotSentAgain() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .voice, capture: Self.voice)
        await harness.advance(.milliseconds(200))

        // Act
        await harness.registry.setMute(.microphone, .muted, in: room)
        await harness.registry.setMute(.microphone, .unmuted, in: room)
        await harness.remote("m.call.answer", Self.answer(call.call.rawValue, party: "BOBONE", metadata: nil), in: room)

        // Assert
        #expect(harness.sender.types == ["m.call.invite", "m.call.select_answer"])
    }

    /// A refused metadata change is not a signalling failure: the mute stays and the call stays connected.
    @Test func refusedMetadataChangeLeavesTheMuteAndTheCall() async throws {
        // Arrange
        let harness = SessionHarness()
        _ = try await self.connectedCall(harness, capture: Self.camera)
        await harness.registry.setMute(.microphone, .muted, in: room)
        let change = harness.sender.last("m.call.sdp_stream_metadata_changed")

        // Act
        await change.reporter.report(.transmitAttempted)
        await change.reporter.report(.failed(.refused))
        let phase = await harness.phase(in: room)

        // Assert
        guard case .connected(let party, _) = phase else {
            Issue.record("expected a connected call, got \(String(describing: phase))")
            return
        }
        #expect(party.mute.microphone == .muted)
    }

    /// The peer's stream metadata is decoded on the answer, the negotiation and the metadata change, keeping an
    /// unknown purpose, and an invite without it is not described.
    @Test func answerNegotiateAndMetadataChangeCarryTheStreams() throws {
        // Arrange
        let metadata: JSONValue = [
            "cam": ["purpose": "m.usermedia", "video_muted": true],
            "odd": ["purpose": "org.example.hologram"],
        ]
        let expected = RemoteStreamDescription.described([
            DescribedStream(id: MediaStreamID("cam"), purpose: .userMedia, audio: .unmuted, video: .muted),
            DescribedStream(id: MediaStreamID("odd"), purpose: .unknown("org.example.hologram"), audio: .unmuted, video: .unmuted),
        ])

        // Act
        let answer = Signals.decode("m.call.answer", Self.answer("c1", party: "BOBONE", metadata: metadata), from: SessionHarness.bob)
        let negotiate = Signals.decode("m.call.negotiate", Self.negotiate("c1", party: "BOBONE", type: "offer", metadata: metadata), from: SessionHarness.bob)
        let changed = Signals.decode("m.call.sdp_stream_metadata_changed", Self.changed("c1", party: "BOBONE", metadata: metadata), from: SessionHarness.bob)
        let invite = Signals.decode("m.call.invite", CallContent.invite("c1", party: "BOBONE"), from: SessionHarness.bob)

        // Assert
        guard case .answer(let answered) = answer.kind, case .negotiate(let negotiated) = negotiate.kind,
            case .streamMetadataChanged(let streams) = changed.kind, case .invite(let invited) = invite.kind
        else {
            Issue.record("the contents decoded to other kinds")
            return
        }
        #expect(answered.streams == expected)
        #expect(negotiated.streams == expected)
        #expect(RemoteStreamDescription.described(streams) == expected)
        #expect(invited.streams == .notDescribed)
    }

    /// The callee hands the invite's description to the engine before the offer is applied, and a metadata change of
    /// the caller's party redescribes the streams; one from another party or this device's own echo changes nothing.
    @Test func calleeFollowsOnlyTheCallersDescription() async throws {
        // Arrange
        let harness = SessionHarness()
        let first: JSONValue = ["s1": ["purpose": "m.screenshare"]]
        let second: JSONValue = ["s1": ["purpose": "m.screenshare", "video_muted": true]]
        await harness.remote("m.call.invite", Self.invite("c1", party: "BOBPARTY", metadata: first), in: room)
        await harness.registry.answer(in: room, capture: Self.voice)
        await harness.advance(.milliseconds(200))
        let ownParty = try #require(await harness.registry.sessions().first?.party)

        // Act
        await harness.remote("m.call.sdp_stream_metadata_changed", Self.changed("c1", party: "BOBOTHER", metadata: [:]), in: room)
        await harness.remote(
            "m.call.sdp_stream_metadata_changed", Self.changed("c1", party: ownParty.rawValue, metadata: [:]), from: SessionHarness.alice,
            in: room)
        await harness.remote("m.call.sdp_stream_metadata_changed", Self.changed("c1", party: "BOBPARTY", metadata: second), in: room)

        // Assert
        let media = MediaSessionID(1)
        let described = harness.engine.operations.compactMap { operation -> RemoteStreamDescription? in
            guard case .describeRemote(media, let description) = operation else {
                return nil
            }
            return description
        }
        #expect(
            described == [
                .described([DescribedStream(id: MediaStreamID("s1"), purpose: .screenShare, audio: .unmuted, video: .unmuted)]),
                .described([DescribedStream(id: MediaStreamID("s1"), purpose: .screenShare, audio: .unmuted, video: .muted)]),
            ])
        let order = harness.engine.operations.filter { operation in
            switch operation {
            case .describeRemote, .answer: true
            case .prepare, .makeOffer, .accept, .addRemote, .setMute, .sendTone, .shareScreen, .setHold, .addVideo, .removeVideo, .rollback, .end:
                false
            }
        }
        #expect(order.first.map { if case .describeRemote = $0 { true } else { false } } == true)
        #expect(order.dropFirst().first == .answer(media))
    }

    /// An answer without metadata fixes the single-stream rule for the whole call: the engine is told so before the
    /// answer is applied, and a later negotiation or metadata change that carries metadata does not lift it.
    @Test func answerWithoutMetadataFixesNotDescribedForTheCall() async throws {
        // Arrange
        let harness = SessionHarness()
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: Self.camera)
        await harness.advance(.milliseconds(200))
        let described: JSONValue = ["s1": ["purpose": "m.usermedia"]]

        // Act
        await harness.remote("m.call.answer", Self.answer(call.call.rawValue, party: "BOBONE", metadata: nil), in: room)
        await harness.remote(
            "m.call.negotiate", Self.negotiate(call.call.rawValue, party: "BOBONE", type: "offer", metadata: described), in: room)
        await harness.remote("m.call.sdp_stream_metadata_changed", Self.changed(call.call.rawValue, party: "BOBONE", metadata: described), in: room)

        // Assert
        let media = MediaSessionID(1)
        let tail = harness.engine.operations.drop(while: { $0 != .describeRemote(media, .notDescribed) })
        #expect(Array(tail.prefix(2)) == [.describeRemote(media, .notDescribed), .accept(media)])
        #expect(harness.engine.operations.filter { if case .describeRemote = $0 { true } else { false } }.count == 1)
        #expect(harness.engine.operations.last == .answer(media))
    }

    /// A capture that fails before the invite is sent ends the call as a media failure and sends nothing at all, not
    /// even a hangup, because no event of the call exists yet.
    @Test func captureFailureBeforeTheInviteSendsNothing() async throws {
        // Arrange
        let harness = SessionHarness()
        harness.engine.failNext(.permissionDenied(.screen))

        // Act
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: Self.share)
        let outcome = await harness.registry.outcome(of: call)

        // Assert
        #expect(outcome == .mediaFailed(.permissionDenied(.screen)))
        #expect(harness.sender.submissions.isEmpty)
    }

    // MARK: - Helpers

    /// Places a call with `capture`, has Bob answer without metadata and connects it.
    private func connectedCall(_ harness: SessionHarness, capture: CapturePlan) async throws -> CallKey {
        let call = try await harness.registry.startCall(in: room, target: .user(SessionHarness.bob), media: .video, capture: capture)
        await harness.advance(.milliseconds(200))
        await harness.remote("m.call.answer", Self.answer(call.call.rawValue, party: "BOBONE", metadata: nil), in: room)
        await harness.registry.deliver(.connection(.connected), from: MediaSessionID(1))
        return call
    }

    /// Fabric's user-media stream with these mute states.
    private static func userMedia(audio: MuteState, video: MuteState) -> DescribedStream {
        DescribedStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: audio, video: video)
    }

    /// The streams an outgoing signal describes.
    private static func streams(of submission: Submission) -> [DescribedStream] {
        switch submission.signal.kind {
        case .invite(_, _, _, let streams), .answer(_, let streams), .negotiate(_, _, let streams), .streamMetadataChanged(let streams):
            streams
        case .candidates, .selectAnswer, .reject, .hangup:
            []
        }
    }

    /// The `sdp_stream_metadata` of the content a submission is sent with, in order.
    private static func wireMetadata(of submission: Submission) throws -> [WireStream] {
        let draft = submission.signal.revealForSending()
        let document = try JSONDocument.parse(draft.content.encoded())
        return try document.root.member("sdp_stream_metadata").members().map { member in
            WireStream(
                id: member.key.rawValue, purpose: try member.value.decode(String.self, at: "purpose"),
                audioMuted: try member.value.decode(Bool.self, at: "audio_muted"),
                videoMuted: try member.value.decode(Bool.self, at: "video_muted"))
        }
    }

    /// An `m.call.invite` with a video offer and `metadata`.
    private static func invite(_ call: String, party: String, metadata: JSONValue) -> JSONValue {
        content(
            call, party: party,
            [
                "lifetime": 60_000, "offer": ["type": "offer", "sdp": .string(CallContent.sdp(video: true))],
                "sdp_stream_metadata": metadata,
            ])
    }

    /// An `m.call.answer`, with `metadata` when given.
    private static func answer(_ call: String, party: String, metadata: JSONValue?) -> JSONValue {
        var members: [JSONObject.Member] = [.init(key: "answer", value: ["type": "answer", "sdp": .string(CallContent.sdp(video: true))])]
        if let metadata {
            members.append(.init(key: "sdp_stream_metadata", value: metadata))
        }
        return content(call, party: party, .object(JSONObject(members: members)))
    }

    /// An `m.call.negotiate` of `type` with `metadata`.
    private static func negotiate(_ call: String, party: String, type: String, metadata: JSONValue) -> JSONValue {
        content(
            call, party: party,
            [
                "lifetime": 60_000, "description": ["type": .string(type), "sdp": .string(CallContent.sdp(video: true))],
                "sdp_stream_metadata": metadata,
            ])
    }

    /// An `m.call.sdp_stream_metadata_changed` with `metadata`.
    private static func changed(_ call: String, party: String, metadata: JSONValue) -> JSONValue {
        content(call, party: party, ["sdp_stream_metadata": metadata])
    }

    /// `members` with the call's identity, version `"1"`.
    private static func content(_ call: String, party: String, _ members: JSONValue) -> JSONValue {
        guard case .object(let object) = members else {
            return members
        }
        let identity: [JSONObject.Member] = [
            .init(key: "call_id", value: .string(call)), .init(key: "party_id", value: .string(party)), .init(key: "version", value: "1"),
        ]
        return .object(JSONObject(members: identity + object.members))
    }
}

/// One `sdp_stream_metadata` entry as sent on the wire.
private struct WireStream: Equatable {
    /// The key.
    let id: String
    /// `purpose`.
    let purpose: String
    /// `audio_muted`.
    let audioMuted: Bool
    /// `video_muted`.
    let videoMuted: Bool
}
