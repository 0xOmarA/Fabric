import FabricCore
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing

/// Sharing a screen during a connected call (A121, decision 4, CR-W14-17 (1)): a second, video-only `m.screenshare`
/// stream added through `m.call.negotiate`, offered only when the peer describes its streams; Stop Sharing stops the
/// capture and sends `video_muted` first, and only then removes the stream; a failed removal leaves it muted.
@Suite struct CallSharingTests {
    /// The room of every test.
    private let room = TestIDs.room("sharing")
    /// The screen every test shares.
    private static let screen = ScreenShareSelection(contentID: "display-1")
    /// The added stream with its screen in `video`.
    private static func shared(_ video: MuteState) -> DescribedStream {
        DescribedStream(id: LocalStream.screenShareID, purpose: .screenShare, audio: .muted, video: video)
    }
    /// The voice call's own stream, receive-only audio and no camera.
    private static let callStream = DescribedStream(id: LocalStream.userMediaID, purpose: .userMedia, audio: .muted, video: .muted)

    /// Share My Screen during a voice call starts the screen in a second, video-only `m.screenshare` stream, sends a
    /// negotiate offer describing both streams, and the session says it shares once Bob answers.
    @Test func startSharingAddsAVideoOnlyScreenShareStream() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        let before = harness.engine.operations.count

        let sharing = await harness.registry.requestChange(.startSharing(Self.screen), in: room)
        let offer = harness.sender.last("m.call.negotiate")
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate(
                "c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv", screen: "recvonly")),
            in: room)
        let outcome = await sharing.settledOutcome()
        let party = await ConnectedCalls.party(harness, in: room)

        let media = ConnectedCalls.media
        #expect(
            Array(harness.engine.operations.dropFirst(before)) == [
                .addVideo(media, AddedVideo(stream: LocalStream.screenShareID, source: .screen(Self.screen))), .makeOffer(media, .none),
                .accept(media),
            ])
        #expect(NegotiationContent.streams(of: offer) == [Self.callStream, Self.shared(.unmuted)])
        #expect(outcome == .changed)
        #expect(party?.sharesDuringCall == true)
        #expect(party?.media == .video)
    }

    /// Stop Sharing mutes the screen (the engine stops the track and capture) and sends `video_muted` true in
    /// `m.call.sdp_stream_metadata_changed` before anything else, then removes the stream's track and offers the
    /// removal; once Bob answers the call no longer shares and describes only its own stream.
    @Test func stopSharingRemovesTheScreenStream() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await share(harness)
        let operations = harness.engine.operations.count
        let sent = harness.sender.submissions.count

        let stopping = await harness.registry.requestChange(.stopSharing, in: room)
        await harness.remote(
            "m.call.negotiate",
            NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "sendrecv", screen: "inactive")),
            in: room)
        let outcome = await stopping.settledOutcome()
        let party = await ConnectedCalls.party(harness, in: room)

        let media = ConnectedCalls.media
        #expect(
            Array(harness.engine.operations.dropFirst(operations)) == [
                .setMute(media, .screen, .muted), .removeVideo(media, LocalStream.screenShareID), .makeOffer(media, .none), .accept(media),
            ])
        let after = Array(harness.sender.submissions.dropFirst(sent))
        #expect(after.map(\.signal.eventType) == ["m.call.sdp_stream_metadata_changed", "m.call.negotiate"])
        #expect(after.first.map(NegotiationContent.streams) == [Self.callStream, Self.shared(.muted)])
        #expect(after.last.map(NegotiationContent.streams) == [Self.callStream])
        #expect(outcome == .changed)
        #expect(party?.sharesDuringCall == false)
        #expect(party?.added == nil)
    }

    /// A removal that gets no answer leaves the stream described and muted, is no error for the window (sharing
    /// stopped), and sends nothing more.
    @Test func failedRemovalLeavesTheStreamMuted() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await share(harness)
        let stopping = await harness.registry.requestChange(.stopSharing, in: room)
        let sent = harness.sender.submissions.count

        await harness.advance(.seconds(90))
        let outcome = await stopping.settledOutcome()
        let party = await ConnectedCalls.party(harness, in: room)

        #expect(outcome == .changed)
        #expect(party?.added?.purpose == .screenShare)
        #expect(party?.mute.screen == .muted)
        #expect(party?.sharesDuringCall == false)
        #expect(harness.sender.submissions.count == sent)
        #expect(harness.engine.operations.last == .rollback(ConnectedCalls.media))
    }

    /// The screen capture stopping on its own (the system's menu bar item) during a share is Stop Sharing: muted and
    /// described at once, then removed through `m.call.negotiate`.
    @Test func systemStoppedShareIsRemovedLikeStopSharing() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await share(harness)
        let sent = harness.sender.submissions.count

        await harness.registry.deliver(.screenShareStopped, from: ConnectedCalls.media)

        let after = Array(harness.sender.submissions.dropFirst(sent))
        #expect(after.map(\.signal.eventType) == ["m.call.sdp_stream_metadata_changed", "m.call.negotiate"])
        #expect(harness.engine.operations.contains(.removeVideo(ConnectedCalls.media, LocalStream.screenShareID)))
        #expect(await harness.phase(in: room).negotiationProgress == .awaitingAnswer)
    }

    /// A peer that answered without `sdp_stream_metadata` would draw only one stream, so sharing during the call is not
    /// offered and asking starts no capture.
    @Test func sharingIsNotOfferedWithoutPeerMetadata() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room, metadata: nil)

        let controls = await harness.phase(in: room)?.controls
        let attempt = await ConnectedCalls.attempt(.startSharing(Self.screen), harness, in: room)

        #expect(controls?.sharing == .absent)
        #expect(attempt.outcome == .unavailable)
        #expect(attempt.operations.isEmpty)
    }

    /// While Bob holds the call, sharing is drawn but disabled, and asking starts nothing.
    @Test func sharingIsDisabledWhileTheCallIsHeld() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await harness.remote(
            "m.call.negotiate", NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "offer", sdp: NegotiationContent.sdp(audio: "sendonly")),
            in: room)

        let controls = await harness.phase(in: room)?.controls
        let attempt = await ConnectedCalls.attempt(.startSharing(Self.screen), harness, in: room)

        #expect(controls == NegotiatedControls(hold: .enabled, camera: .disabled, sharing: .disabled))
        #expect(attempt.outcome == .unavailable)
        #expect(attempt.operations.isEmpty)
    }

    @Test func stopAShareBeforeResumingAHeldCall() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await share(harness)
        let hold = await harness.registry.requestChange(.hold, in: room)
        let held = NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "recvonly", screen: "recvonly"))
        await harness.remote("m.call.negotiate", held, in: room)
        #expect(await hold.settledOutcome() == .changed)
        #expect(await harness.phase(in: room)?.controls.sharing == .enabled)
        let stop = await harness.registry.requestChange(.stopSharing, in: room)
        let stopped = NegotiationContent.negotiate("c1", party: "BOBPARTY", type: "answer", sdp: NegotiationContent.sdp(audio: "recvonly", screen: "inactive"))
        await harness.remote("m.call.negotiate", stopped, in: room)
        #expect(await stop.settledOutcome() == .changed)
        let party = await ConnectedCalls.party(harness, in: room)
        #expect(party?.hold == .local && party?.added == nil)
        #expect(await harness.phase(in: room)?.controls.sharing == .disabled)
    }

    /// Stop Sharing while an ICE restart waits for Bob's answer is offered and acts at once: the screen is muted (the
    /// engine stops the track and its capture) and `video_muted` true is sent, with no wait for the restart, which goes
    /// on. Share My Screen during the same restart is not offered, since it needs a negotiation of its own.
    @Test func stopSharingActsWhileAnotherNegotiationRuns() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)
        await share(harness)
        await harness.registry.networkChanged()
        let sharingControls = await harness.phase(in: room)?.controls

        let stopping = await harness.registry.requestChange(.stopSharing, in: room)
        let outcome = await stopping.settledOutcome()
        let phase = await harness.phase(in: room)
        let party = await ConnectedCalls.party(harness, in: room)

        #expect(sharingControls?.sharing == .enabled)
        #expect(outcome == .changed)
        #expect(harness.engine.operations.last == .setMute(ConnectedCalls.media, .screen, .muted), "\(harness.engine.operations)")
        #expect(NegotiationContent.streams(of: harness.sender.last("m.call.sdp_stream_metadata_changed")) == [Self.callStream, Self.shared(.muted)])
        #expect(party?.sharesDuringCall == false)
        guard case .renegotiating(_, let negotiation) = phase else {
            Issue.record("the restart did not go on: \(String(describing: phase))")
            return
        }
        #expect(negotiation.purpose == .iceRestart)
    }

    /// Share My Screen is not offered while an ICE restart runs in a call that does not share.
    @Test func shareMyScreenWaitsForTheRunningNegotiation() async {
        let harness = SessionHarness()
        await ConnectedCalls.asCallee(harness, in: room)

        await harness.registry.networkChanged()
        let controls = await harness.phase(in: room)?.controls

        #expect(controls?.sharing == .disabled)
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
