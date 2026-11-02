import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Voice to video through `m.call.negotiate` (spec "voice/video call up/downgrading"; R152, A103, CR-W14-17 (3), and
/// the camera of a call placed by sharing, CR-W14-17 (1)): Turn On Camera adds the camera and renegotiates, a peer's
/// upgrade or downgrade switches the call's media, and a refused camera or failed negotiation leaves the call as it was.
@Suite struct CallUpgradeTests {
    /// The room of every test.
    private let room = TestIDs.room("upgrade")
    /// The camera every test turns on: generated frames, no device.
    private static let camera = CameraSource.synthetic(.frameCounter)

    /// Turn On Camera in a connected voice call starts the camera in the call's own `m.usermedia` stream, sends a
    /// negotiate offer describing that stream with video, and once Bob answers the call is a video call with the
    /// camera on.
    @Test func voiceCallUpgradesToVideoThroughNegotiate() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let before = harness.engine.operations.count

        // Act
        let upgrading = await harness.registry.requestChange(.turnOnCamera(Self.camera), in: room)
        let offer = harness.sender.last("m.call.negotiate")
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv", video: "recvonly")),
            in: room)
        let outcome = await upgrading.settledOutcome()
        let party = await ConnectedCalls.party(harness, in: room)

        // Assert
        let media = ConnectedCalls.media
        #expect(
            Array(harness.engine.operations.dropFirst(before)) == [
                .addVideo(media, AddedVideo(stream: LocalStream.userMediaID, source: .camera(Self.camera))), .makeOffer(media, .none),
                .accept(media),
            ])
        #expect(NegotiationContent.descriptionType(of: offer) == .offer)
        #expect(
            NegotiationContent.streams(of: offer) == [
                DescribedStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: .muted, video: .unmuted)
            ])
        #expect(outcome == .changed)
        #expect(party?.media == .video)
        #expect(party?.localVideo == .sent)
        #expect(party?.mute.camera == .unmuted)
        #expect(await harness.phase(in: room)?.controls.camera == .absent)
    }

    /// Bob's negotiate offer adding a sending video section to the voice call is answered, and the call reports Bob's
    /// video, so the window switches to the video layout; the camera stays off here. His later offer without video
    /// switches it back.
    @Test func remoteVideoUpgradeIsAnsweredAndExposed() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let voice = await ConnectedCalls.party(harness, in: room)

        // Act
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv", video: "sendrecv")),
            in: room)
        let upgraded = await ConnectedCalls.party(harness, in: room)
        let answer = harness.sender.last("m.call.negotiate")
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv", video: "inactive")),
            in: room)
        let downgraded = await ConnectedCalls.party(harness, in: room)

        // Assert
        #expect(voice?.media == .voice)
        #expect(upgraded?.remoteSends.video == .sent)
        #expect(upgraded?.localVideo == .absent)
        #expect(upgraded?.media == .video)
        #expect(NegotiationContent.descriptionType(of: answer) == .answer)
        #expect(downgraded?.media == .voice)
    }

    /// A version 0 peer is never offered Turn On Camera, and asking anyway starts no camera and sends nothing.
    @Test func upgradeIsNotOfferedToAVersionZeroPeer() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room, version: 0, metadata: nil)

        // Act
        let controls = await harness.phase(in: room)?.controls
        let attempt = await ConnectedCalls.attempt(.turnOnCamera(Self.camera), harness, in: room)

        // Assert
        #expect(controls?.camera == .absent)
        #expect(attempt.outcome == .unavailable)
        #expect(attempt.operations.isEmpty)
        #expect(attempt.sent.isEmpty)
    }

    /// A camera the engine cannot start leaves the voice call as it was: nothing is offered or sent and the waiter
    /// learns the capture failure.
    @Test func refusedCameraLeavesTheVoiceCall() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        harness.engine.failNext(.permissionDenied(.camera))
        let sent = harness.sender.types

        // Act
        let request = await harness.registry.requestChange(.turnOnCamera(Self.camera), in: room)
        let party = await ConnectedCalls.party(harness, in: room)
        let phase = await harness.phase(in: room)
        let sentAfter = harness.sender.types
        await harness.registry.hangUp(in: room)
        let outcome = await request.settledOutcome()

        // Assert
        #expect(outcome == .failed(.capture(.permissionDenied(.camera))))
        #expect(sentAfter == sent)
        #expect(!harness.engine.operations.contains(.makeOffer(ConnectedCalls.media, .none)))
        #expect(party?.media == .voice)
        #expect(party?.stream.video == .absent)
        #expect(phase.isConnected)
    }

    /// An upgrade whose negotiation gets no answer within its lifetime stops the camera and rolls back to voice.
    @Test func expiredUpgradeRemovesTheCameraAndRollsBack() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let upgrading = await harness.registry.requestChange(.turnOnCamera(Self.camera), in: room)
        let before = harness.engine.operations.count

        // Act
        await harness.advance(.seconds(90))
        let outcome = await upgrading.settledOutcome()
        let party = await ConnectedCalls.party(harness, in: room)

        // Assert
        let media = ConnectedCalls.media
        #expect(outcome == .failed(.negotiationFailed))
        #expect(Array(harness.engine.operations.dropFirst(before)) == [.rollback(media), .removeVideo(media, LocalStream.userMediaID)])
        #expect(party?.media == .voice)
    }

    /// In a call placed by sharing whose peer describes its streams, Turn On Camera adds an `m.usermedia` stream holding
    /// only the camera; the microphone stays in the `m.screenshare` stream.
    @Test func cameraInACallPlacedBySharingAddsAUserMediaStream() async throws {
        // Arrange
        let harness = SessionHarness()
        _ = try await ConnectedCalls.asCaller(harness, in: room, capture: Self.sharing)
        let before = harness.engine.operations.count

        // Act
        _ = await harness.registry.requestChange(.turnOnCamera(Self.camera), in: room)
        let offer = harness.sender.last("m.call.negotiate")

        // Assert
        let media = ConnectedCalls.media
        #expect(
            Array(harness.engine.operations.dropFirst(before)) == [
                .addVideo(media, AddedVideo(stream: LocalStream.userMediaID, source: .camera(Self.camera))), .makeOffer(media, .none),
            ])
        #expect(
            NegotiationContent.streams(of: offer) == [
                DescribedStream(id: LocalStream.screenShareID, purpose: .screenShare, audio: .muted, video: .unmuted),
                DescribedStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: .muted, video: .unmuted),
            ])
    }

    /// A call placed by sharing whose peer answered without `sdp_stream_metadata` offers no camera: a second stream
    /// would never be drawn there.
    @Test func cameraInACallPlacedBySharingNeedsThePeersMetadata() async throws {
        // Arrange
        let harness = SessionHarness()
        _ = try await ConnectedCalls.asCaller(harness, in: room, metadata: nil, capture: Self.sharing)

        // Act
        let controls = await harness.phase(in: room)?.controls
        let attempt = await ConnectedCalls.attempt(.turnOnCamera(Self.camera), harness, in: room)

        // Assert
        #expect(controls?.camera == .absent)
        #expect(attempt.outcome == .unavailable)
        #expect(attempt.operations.isEmpty)
    }

    /// The capture of a call placed by sharing, with no microphone.
    private static let sharing = CapturePlan(audio: .receiveOnly, video: .screen(ScreenShareSelection(contentID: "display-1")))
}
