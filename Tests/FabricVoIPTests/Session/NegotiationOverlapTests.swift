import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// What reaches a renegotiation while it runs or after it was undone (ES 1.6.4, the `Negotiation.media` rule; A100,
/// A102, A103, A121): an engine result that arrives after its negotiation expired or lost a collision is undone in
/// the engine, a system-stopped share during another negotiation is muted at once, and the remote streams, drawn
/// media, quality and ICE interruptions the engine reports meanwhile are kept for the call the negotiation returns to.
@Suite struct NegotiationOverlapTests {
    /// The room of every test.
    private let room = TestIDs.room("overlap")
    /// The camera an upgrade turns on: generated frames, no device.
    private static let camera = CameraSource.synthetic(.frameCounter)
    /// The screen a share shows.
    private static let screen = ScreenShareSelection(contentID: "display-1")

    /// A hold whose offer is still being made when its 90 s lifetime passes is undone at once (the tracks come back);
    /// the offer the engine applies afterwards is rolled back and never sent, so the engine is not left with a local
    /// offer the peer never sees.
    @Test func offerMadeAfterItsHoldExpiredIsRolledBack() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        harness.engine.holdNext(.makeOffer)
        let registry = harness.registry
        let room = room
        let holding = Task { await registry.requestChange(.hold, in: room) }
        await harness.engine.parked()
        let before = harness.engine.operations.count

        // Act
        await harness.advance(.seconds(90))
        harness.engine.releaseParked()
        let outcome = await holding.value.settledOutcome()

        // Assert
        let media = ConnectedCalls.media
        #expect(
            Array(harness.engine.operations.dropFirst(before)) == [
                .makeOffer(media, .none), .setHold(media, .resume), .rollback(media),
            ])
        #expect(outcome == .failed(.negotiationFailed))
        #expect(!harness.sender.types.contains("m.call.negotiate"))
        #expect(await harness.phase(in: room).isConnected)
        #expect(await ConnectedCalls.party(harness, in: room)?.hold == HoldState.none)
    }

    /// The polite callee gives up its Turn On Camera for Bob's offer while the camera is still starting: once the
    /// camera has started it is removed again, so the voice call does not keep a capturing camera nobody negotiated.
    @Test func cameraThatStartsAfterItsUpgradeWasGivenUpIsRemoved() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        harness.engine.holdNext(.addVideo)
        let registry = harness.registry
        let room = room
        let upgrading = Task { await registry.requestChange(.turnOnCamera(Self.camera), in: room) }
        await harness.engine.parked()
        let before = harness.engine.operations.count
        let offer = NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendrecv"))

        // Act
        await harness.remote("m.call.negotiate", offer, in: room)
        harness.engine.releaseParked()
        let outcome = await upgrading.value.settledOutcome()
        let party = await ConnectedCalls.party(harness, in: room)

        // Assert
        let media = ConnectedCalls.media
        #expect(
            Array(harness.engine.operations.dropFirst(before)) == [
                .addVideo(media, AddedVideo(stream: LocalStream.userMediaID, source: .camera(Self.camera))), .answer(media),
                .removeVideo(media, LocalStream.userMediaID),
            ])
        #expect(outcome == .failed(.negotiationFailed))
        #expect(party?.stream.video == .absent)
        #expect(party?.media == .voice)
        #expect(harness.sender.submissions.filter { $0.signal.eventType == "m.call.negotiate" }.map(NegotiationContent.descriptionType) == [.answer])
    }

    /// The system stops a share made during the call (its menu bar item) while a hold negotiates: the screen is muted
    /// and described `video_muted` at once, and the hold goes on undisturbed.
    @Test func shareStoppedBySystemDuringAHoldIsMutedAtOnce() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await share(harness)
        _ = await harness.registry.requestChange(.hold, in: room)
        let operations = harness.engine.operations.count
        let sent = harness.sender.submissions.count

        // Act
        await harness.registry.deliver(.screenShareStopped, from: ConnectedCalls.media)

        // Assert
        let after = Array(harness.sender.submissions.dropFirst(sent))
        #expect(Array(harness.engine.operations.dropFirst(operations)) == [.setMute(ConnectedCalls.media, .screen, .muted)])
        #expect(after.map(\.signal.eventType) == ["m.call.sdp_stream_metadata_changed"])
        #expect(after.first.map(NegotiationContent.streams)?.first { $0.purpose == .screenShare }?.video == .muted)
        #expect(await ConnectedCalls.party(harness, in: room)?.mute.screen == .muted)
        #expect(await harness.phase(in: room).negotiationProgress == .awaitingAnswer)
    }

    /// The remote streams, drawn media and quality the engine reports while Turn On Camera waits for Bob's answer
    /// survive the answer: the window keeps drawing Bob's new stream after the upgrade.
    @Test func remoteMediaReportedDuringAnUpgradeIsKept() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let upgrading = await harness.registry.requestChange(.turnOnCamera(Self.camera), in: room)
        let streams = RemoteStreams(audio: 1, video: 1)
        let drawn = RemoteMedia(userMedia: .present(audio: .playing, video: .drawn), screenShare: .absent)
        let answer = NegotiationContent.negotiate(
            "c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv", video: "sendrecv"))

        // Act
        await harness.registry.deliver(.remoteStreams(streams), from: ConnectedCalls.media)
        await harness.registry.deliver(.remoteMedia(drawn), from: ConnectedCalls.media)
        await harness.registry.deliver(.stats(.degraded), from: ConnectedCalls.media)
        await harness.remote("m.call.negotiate", answer, in: room)
        let outcome = await upgrading.settledOutcome()
        let phase = await harness.phase(in: room)

        // Assert
        guard case .connected(_, let media) = phase else {
            Issue.record("the upgraded call is not connected: \(String(describing: phase))")
            return
        }
        #expect(outcome == .changed)
        #expect(media.remote == streams)
        #expect(media.drawn == drawn)
        #expect(media.quality == .degraded)
    }

    /// ICE disconnecting while a hold negotiates is kept: once Bob answers, the held call is still interrupted, so its
    /// one ICE restart starts 5 s after the interruption as in any connected call.
    @Test func interruptionDuringAHoldRestartsIceAfterTheHold() async {
        // Arrange
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let holding = await harness.registry.requestChange(.hold, in: room)
        let answer = NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "recvonly"))

        // Act
        await harness.registry.deliver(.connection(.disconnected), from: ConnectedCalls.media)
        await harness.remote("m.call.negotiate", answer, in: room)
        let outcome = await holding.settledOutcome()
        let before = harness.engine.operations.count
        await harness.advance(.seconds(5))
        let phase = await harness.phase(in: room)

        // Assert
        #expect(outcome == .changed)
        #expect(Array(harness.engine.operations.dropFirst(before)) == [.makeOffer(ConnectedCalls.media, .restart)])
        guard case .renegotiating(let party, let negotiation) = phase else {
            Issue.record("no ICE restart runs: \(String(describing: phase))")
            return
        }
        #expect(negotiation.purpose == .iceRestart)
        #expect(party.hold == .local)
    }

    /// Shares the screen in the room's connected call and has Bob answer.
    private func share(_ harness: SessionHarness) async {
        let sharing = await harness.registry.requestChange(.startSharing(Self.screen), in: room)
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate(
                "c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv", screen: "recvonly")),
            in: room)
        _ = await sharing.settledOutcome()
    }
}
