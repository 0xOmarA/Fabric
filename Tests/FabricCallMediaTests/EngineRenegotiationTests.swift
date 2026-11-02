@testable import FabricCallMedia
import FabricCore
import FabricProtocol
import FabricTestTime
import FabricVoIP
import Testing
import WebRTC

/// The engine's half of renegotiation over real WebRTC without a network or a device (R151, R152, A121): hold turns the
/// offer's sections send-only or inactive and leaves every sender without a track, resume puts both back, an added video
/// track joins the stream it names in the next offer and its removal stops sending it, and rollback drops an unanswered
/// offer. The clocks are a manual time source, so no sample or synthetic frame waits on real time.
///
/// Weaker oracle (ES 4.2): each call's peer is a second session of the same engine; interoperability with another
/// implementation is the aiortc call peer's job.
@MainActor @Suite struct EngineRenegotiationTests {
    /// Receive-only audio and no video.
    private static let listenOnly = CapturePlan(audio: .receiveOnly, video: .none)
    /// Receive-only audio and synthetic video.
    private static let synthetic = CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))

    /// A held session's next offer has the receive-only audio inactive and the sending video send-only, with no track
    /// on any sender; after resume the next offer is back to `recvonly` and `sendrecv` with the video track sending.
    @Test func holdSetsTransceiversSendOnlyAndResumeRestoresSendRecv() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let pair = try await Self.negotiated(engine, Self.synthetic)

        // Act
        await engine.setHold(pair.own, .hold)
        let held = try await engine.makeOffer(pair.own, .none)
        let tracksWhileHeld = engine.sessions[pair.own]?.peerConnection.senders.compactMap(\.track).count
        await engine.rollback(pair.own)
        await engine.setHold(pair.own, .resume)
        let resumed = try await engine.makeOffer(pair.own, .none)
        let tracksAfter = engine.sessions[pair.own]?.peerConnection.senders.compactMap(\.track).count
        await engine.end(pair.own)
        await engine.end(pair.other)

        // Assert
        #expect(
            SDPSection.sections(of: held.revealForEngine().sdp) == [
                SDPSection(kind: "audio", direction: "inactive"), SDPSection(kind: "video", direction: "sendonly"),
            ])
        #expect(tracksWhileHeld == 0)
        #expect(
            SDPSection.sections(of: resumed.revealForEngine().sdp) == [
                SDPSection(kind: "audio", direction: "recvonly"), SDPSection(kind: "video", direction: "sendrecv"),
            ])
        #expect(tracksAfter == 1)
    }

    /// Turn On Camera in a voice call: the added synthetic camera runs (one capture beside the peer session's), joins the call's `fabric-usermedia` stream in a
    /// new sending video section, and its removal stops that capture itself (watched on the capture the engine
    /// added, which the resource count no longer sees once it left the session), disables its track and stops
    /// sending the section.
    @Test func addedCameraJoinsTheCallStreamAndItsRemovalStopsIt() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let pair = try await Self.negotiated(engine, Self.listenOnly)
        let stream = LocalStream.userMediaID
        let peersCaptures = engine.resources().runningCaptures

        // Act
        try await engine.addVideo(pair.own, AddedVideo(stream: stream, source: .camera(.synthetic(.frameCounter))))
        let added = engine.sessions[pair.own]?.local.added.map(\.video) ?? []
        let runningWhileAdded = added.map(\.isRunning)
        let upgrade = try await engine.makeOffer(pair.own, .none)
        let whileAdded = engine.resources()
        let answer = try await engine.answer(pair.other, upgrade)
        try await engine.accept(pair.own, answer)
        await engine.removeVideo(pair.own, stream)
        let runningAfterRemoval = added.map(\.isRunning)
        let enabledAfterRemoval = added.compactMap(\.track).map(\.isEnabled)
        let removal = try await engine.makeOffer(pair.own, .none)
        let afterRemoval = engine.resources()
        await engine.end(pair.own)
        await engine.end(pair.other)

        // Assert
        let upgraded = upgrade.revealForEngine().sdp
        #expect(SDPSection.sections(of: upgraded) == [SDPSection(kind: "audio", direction: "recvonly"), SDPSection(kind: "video", direction: "sendrecv")])
        #expect(upgraded.split(whereSeparator: \.isNewline).contains { $0.hasPrefix("a=msid:\(stream.rawValue) ") })
        #expect(upgrade.offeredMedia == .video)
        #expect(runningWhileAdded == [true])
        #expect(whileAdded.runningCaptures == peersCaptures + 1)
        #expect(runningAfterRemoval == [false])
        #expect(enabledAfterRemoval == [false])
        #expect(SDPSection.sections(of: removal.revealForEngine().sdp).last?.direction != "sendrecv")
        #expect(removal.offeredMedia == .voice)
        #expect(afterRemoval.runningCaptures == peersCaptures)
    }

    /// A share added during the call and removed while the call is held (the system stopped the capture, ES 1.6.6) stays
    /// removed after resume: no sender gets the removed track back and the next offer receives on its section without
    /// sending, as a removal without a hold leaves it, while the call's own audio section returns to `recvonly`.
    @Test func streamRemovedWhileHeldIsNotSentAgainAfterResume() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let pair = try await Self.negotiated(engine, Self.listenOnly)
        let stream = LocalStream.screenShareID
        try await engine.addVideo(pair.own, AddedVideo(stream: stream, source: .camera(.synthetic(.frameCounter))))
        let sharing = try await engine.makeOffer(pair.own, .none)
        try await engine.accept(pair.own, try await engine.answer(pair.other, sharing))
        let removed = Set(engine.sessions[pair.own]?.local.added.compactMap(\.video.track?.trackId) ?? [])
        await engine.setHold(pair.own, .hold)

        // Act
        await engine.removeVideo(pair.own, stream)
        await engine.setHold(pair.own, .resume)
        let resumed = try await engine.makeOffer(pair.own, .none)
        let senderTracks = engine.sessions[pair.own]?.peerConnection.senders.compactMap(\.track?.trackId) ?? []
        await engine.end(pair.own)
        await engine.end(pair.other)

        // Assert
        #expect(removed.count == 1)
        #expect(senderTracks.allSatisfy { !removed.contains($0) })
        #expect(
            SDPSection.sections(of: resumed.revealForEngine().sdp) == [
                SDPSection(kind: "audio", direction: "recvonly"), SDPSection(kind: "video", direction: "recvonly"),
            ])
    }

    /// Turning the camera off and on in a voice call whose camera was added during the call mutes and unmutes the
    /// added camera's track: the call has no camera of its own, so the added one is the camera the user turns off.
    @Test func cameraMuteReachesTheCameraAddedDuringTheCall() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let pair = try await Self.negotiated(engine, Self.listenOnly)
        try await engine.addVideo(
            pair.own, AddedVideo(stream: LocalStream.userMediaID, source: .camera(.synthetic(.frameCounter))))
        let tracks = engine.sessions[pair.own]?.local.added.compactMap(\.video.track) ?? []

        // Act
        await engine.setMute(pair.own, .camera, .muted)
        let whileMuted = tracks.map(\.isEnabled)
        await engine.setMute(pair.own, .camera, .unmuted)
        let afterUnmute = tracks.map(\.isEnabled)
        await engine.end(pair.own)
        await engine.end(pair.other)

        // Assert
        #expect(whileMuted == [false])
        #expect(afterUnmute == [true])
    }

    /// Ending a call stops every capture added during it, in either stream, and disables their tracks: watched on the
    /// added captures themselves, which the ended session no longer counts.
    @Test func endingTheCallStopsTheCapturesAddedDuringIt() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let pair = try await Self.negotiated(engine, Self.listenOnly)
        try await engine.addVideo(
            pair.own, AddedVideo(stream: LocalStream.userMediaID, source: .camera(.synthetic(.frameCounter))))
        try await engine.addVideo(
            pair.own, AddedVideo(stream: LocalStream.screenShareID, source: .camera(.synthetic(.frameCounter))))
        let added = engine.sessions[pair.own]?.local.added.map(\.video) ?? []
        let runningBefore = added.map(\.isRunning)

        // Act
        await engine.end(pair.own)
        let runningAfter = added.map(\.isRunning)
        let enabledAfter = added.compactMap(\.track).map(\.isEnabled)
        await engine.end(pair.other)

        // Assert
        #expect(runningBefore == [true, true])
        #expect(runningAfter == [false, false])
        #expect(enabledAfter == [false, false])
    }

    /// A screen selection the engine holds no content for adds nothing: `noDevice(.screen)`, no capture, and the next
    /// offer is unchanged.
    @Test func screenWithoutPickedContentAddsNothing() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let pair = try await Self.negotiated(engine, Self.listenOnly)
        let peersCaptures = engine.resources().runningCaptures

        // Act
        let failure = await #expect(throws: CallMediaFailure.self) {
            try await engine.addVideo(pair.own, AddedVideo(stream: LocalStream.screenShareID, source: .screen(ScreenShareSelection(contentID: "gone"))))
        }
        let offer = try await engine.makeOffer(pair.own, .none)
        let resources = engine.resources()
        await engine.end(pair.own)
        await engine.end(pair.other)

        // Assert
        #expect(failure == .noDevice(.screen))
        #expect(SDPSection.sections(of: offer.revealForEngine().sdp) == [SDPSection(kind: "audio", direction: "recvonly")])
        #expect(resources.runningCaptures == peersCaptures)
    }

    /// Rolling back an unanswered offer returns the connection to the stable state of its last negotiation; a rollback
    /// with nothing to roll back changes nothing.
    @Test func rollbackDropsAnUnansweredOffer() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let pair = try await Self.negotiated(engine, Self.listenOnly)
        _ = try await engine.makeOffer(pair.own, .none)
        let offered = engine.sessions[pair.own]?.peerConnection.signalingState

        // Act
        await engine.rollback(pair.own)
        let rolledBack = engine.sessions[pair.own]?.peerConnection.signalingState
        await engine.rollback(pair.own)
        let again = engine.sessions[pair.own]?.peerConnection.signalingState
        await engine.end(pair.own)
        await engine.end(pair.other)

        // Assert
        #expect(offered == .haveLocalOffer)
        #expect(rolledBack == .stable)
        #expect(again == .stable)
    }

    /// Two sessions of `engine`, the first's offer answered by the second and accepted, so both are stable.
    private static func negotiated(_ engine: WebRTCCallEngine, _ capture: CapturePlan) async throws -> SessionPair {
        let own = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: capture))
        let other = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        let offer = try await engine.makeOffer(own, .none)
        let answer = try await engine.answer(other, offer)
        try await engine.accept(own, answer)
        return SessionPair(own: own, other: other)
    }
}

/// The session under test and its peer.
private struct SessionPair {
    /// The session under test.
    let own: MediaSessionID
    /// The session answering it.
    let other: MediaSessionID
}
