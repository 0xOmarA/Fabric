@testable import FabricCallMedia
import FabricJSON
import FabricProtocol
import FabricVoIP
import Testing
import WebRTC

/// The engine over real WebRTC without a network or a device: the descriptions it creates, glare's rollback,
/// unknown sessions, and what an ended session still holds.
///
/// Weaker oracle (ES 4.2) where a test answers one Fabric session's offer with another's: the property checked is
/// the engine's own transceiver handling; interoperability is the aiortc call peer's job in the `calls` suite.
@Suite struct WebRTCCallEngineTests {
    /// Receive-only audio and no video.
    private static let listenOnly = CapturePlan(audio: .receiveOnly, video: .none)
    /// Receive-only audio and synthetic video.
    private static let synthetic = CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))

    /// A voice call without microphone offers exactly one audio section, receive-only, so no microphone opens (E5).
    @Test func listenOnlyVoiceOfferHasOneReceiveOnlyAudioSection() async throws {
        // Arrange
        let engine = await WebRTCCallEngine(configuration: .automated)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))

        // Act
        let offer = try await engine.makeOffer(session, .none)
        await engine.end(session)

        // Assert
        #expect(offer.descriptionType == .offer)
        #expect(SDPSection.sections(of: offer.revealForEngine().sdp) == [SDPSection(kind: "audio", direction: "recvonly")])
        #expect(offer.offeredMedia == .voice)
    }

    /// Synthetic video is offered sending and receiving, after the receive-only audio section.
    @Test func syntheticVideoOfferListsReceiveOnlyAudioThenSendingVideo() async throws {
        // Arrange
        let engine = await WebRTCCallEngine(configuration: .automated)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))

        // Act
        let offer = try await engine.makeOffer(session, .none)
        await engine.end(session)

        // Assert
        #expect(
            SDPSection.sections(of: offer.revealForEngine().sdp) == [
                SDPSection(kind: "audio", direction: "recvonly"), SDPSection(kind: "video", direction: "sendrecv"),
            ])
        #expect(offer.offeredMedia == .video)
    }

    /// Glare: a session whose own offer is out answers an incoming offer by rolling its offer back; its video
    /// track is reused for the incoming video section and no stray transceiver is left, so the answer has
    /// exactly the remote offer's two sections.
    @MainActor @Test func answeringAfterOwnOfferRollsBackAndReusesTheVideoTrack() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated)
        let own = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        let other = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        _ = try await engine.makeOffer(own, .none)
        let incoming = try await engine.makeOffer(other, .none)

        // Act
        let answer = try await engine.answer(own, incoming)
        let transceivers = engine.sessions[own]?.peerConnection.transceivers.filter { !$0.isStopped }.count
        await engine.end(own)
        await engine.end(other)

        // Assert
        #expect(answer.descriptionType == .answer)
        #expect(
            SDPSection.sections(of: answer.revealForEngine().sdp) == [
                SDPSection(kind: "audio", direction: "inactive"), SDPSection(kind: "video", direction: "sendrecv"),
            ])
        #expect(transceivers == 2)
    }

    /// Operations on a session the engine does not know fail as `unknownSession`, and its event stream is
    /// already finished.
    @Test func unknownSessionFailsAsUnknownSession() async {
        // Arrange
        let engine = await WebRTCCallEngine(configuration: .automated)
        let unknown = MediaSessionID(99)

        // Act
        let failure = await #expect(throws: CallMediaFailure.self) {
            try await engine.makeOffer(unknown, .none)
        }
        var events: [CallMediaEvent] = []
        for await event in engine.events(unknown) {
            events.append(event)
        }

        // Assert
        #expect(failure == .unknownSession)
        #expect(events.isEmpty)
    }

    /// With sampling on (the call window is visible) a quality sample arrives after the 2 s interval, and a
    /// session that received nothing reads as poor.
    @Test func sampledSessionThatReceivedNothingReadsAsPoor() async throws {
        // Arrange
        let engine = await WebRTCCallEngine(configuration: .automated)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        let events = engine.events(session)

        // Act
        await engine.setStatisticsSampling(.whileVisible, for: session)
        var received: [CallMediaEvent] = []
        for await event in events {
            received.append(event)
            if case .stats = event {
                await engine.setStatisticsSampling(.paused, for: session)
                await engine.end(session)
            }
        }

        // Assert
        #expect(received == [.stats(.poor)])
    }

    /// Ending a session releases its capture and peer connection, finishes its event stream, and ending it again
    /// changes nothing.
    @Test func endedSessionHoldsNothingAndFinishesItsEvents() async throws {
        // Arrange
        let engine = await WebRTCCallEngine(configuration: .automated)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        let events = engine.events(session)
        let during = await engine.resources()

        // Act
        await engine.end(session)
        await engine.end(session)
        var received: [CallMediaEvent] = []
        for await event in events {
            received.append(event)
        }
        let after = await engine.resources()

        // Assert
        #expect(during == EngineResources(sessions: 1, runningCaptures: 1, powerActivities: 0, retainedRemoteVideoTracks: 0))
        #expect(after == .idle)
        #expect(received.isEmpty)
    }
}
