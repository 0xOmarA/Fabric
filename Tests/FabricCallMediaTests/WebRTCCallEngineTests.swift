@testable import FabricCallMedia
import FabricCore
import FabricJSON
import FabricProtocol
import FabricTestTime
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
        let engine = await WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))

        // Act
        let offer = try await engine.makeOffer(session, .none)
        await engine.end(session)

        // Assert
        #expect(offer.descriptionType == .offer)
        #expect(SDPSection.sections(of: offer.revealForEngine().sdp) == [SDPSection(kind: "audio", direction: "recvonly")])
        #expect(offer.offeredMedia == .voice)
    }

    /// New relay servers replace the ones the session was prepared with in its peer connection's configuration, with the
    /// new username and password, for the next gathering (an ICE restart); the rest of the configuration is kept.
    @MainActor @Test func newRelayServersReplaceThePreparedOnes() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let first = IceServer(
            uris: [try IceServerURI(validating: "turn:192.0.2.1:3478?transport=udp")],
            credential: .turn(IceCredential(username: "1000:@alice:fabric.test", password: Passphrase("first"))))
        let renewed = IceServer(
            uris: [try IceServerURI(validating: "turn:192.0.2.2:3478?transport=udp")],
            credential: .turn(IceCredential(username: "2000:@alice:fabric.test", password: Passphrase("renewed"))))
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [first], capture: Self.listenOnly))

        // Act
        await engine.setIceServers(session, [renewed])
        let configuration = engine.sessions[session]?.peerConnection.configuration
        let urls = configuration?.iceServers.map(\.urlStrings)
        let usernames = configuration?.iceServers.map(\.username)
        let credentials = configuration?.iceServers.map(\.credential)
        let gathersOnce = configuration?.continualGatheringPolicy == .gatherOnce
        await engine.end(session)

        // Assert
        #expect(urls == [["turn:192.0.2.2:3478?transport=udp"]])
        #expect(usernames == ["2000:@alice:fabric.test"])
        #expect(credentials == ["renewed"])
        #expect(gathersOnce)
    }

    /// Synthetic video is offered sending and receiving, after the receive-only audio section.
    @Test func syntheticVideoOfferListsReceiveOnlyAudioThenSendingVideo() async throws {
        // Arrange
        let engine = await WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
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
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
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
        let engine = await WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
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

    /// Ending a session releases its capture and peer connection, finishes its event stream, and ending it again
    /// changes nothing.
    @Test func endedSessionHoldsNothingAndFinishesItsEvents() async throws {
        // Arrange
        let engine = await WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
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

    /// While the call window is visible the engine asks the peer connection for one quality sample exactly 2 s after
    /// sampling resumed, and not a nanosecond before; pausing ends the sampling loop, so a session that received
    /// nothing reads one `.poor` sample and nothing more, however long the clock then runs.
    @MainActor @Test func samplerTakesOneSampleAfterExactlyTwoSeconds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engine = WebRTCCallEngine(configuration: .automated, time: time.timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        var events = engine.events(session).makeAsyncIterator()
        engine.setStatisticsSampling(.whileVisible, for: session)
        await time.settle()
        let firstDeadline = time.nextDeadline?.after

        // Act
        await time.advance(by: .seconds(2) - .nanoseconds(1))
        let sleepersJustBefore = time.sleeperCount
        await time.advance(by: .nanoseconds(1))
        let sample = await events.next()
        engine.setStatisticsSampling(.paused, for: session)
        await time.settle()
        let sleepersAfterPause = time.sleeperCount
        await time.advance(by: .seconds(10))
        await engine.end(session)
        var later: [CallMediaEvent] = []
        while let event = await events.next() {
            later.append(event)
        }

        // Assert
        #expect(firstDeadline == .seconds(2))
        #expect(sleepersJustBefore == 1)
        #expect(sample == .stats(.poor))
        #expect(sleepersAfterPause == 0)
        #expect(later.isEmpty)
    }

    /// Synthetic video is timed on the engine's clock: the first frame is drawn at once and one more every thirtieth of
    /// a second, so one second of the clock draws exactly 31 frames; ending the session stops the loop, so no frame
    /// follows however long the clock then runs.
    @MainActor @Test func syntheticVideoDrawsThirtyFramesPerSecondOfTheClock() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engine = WebRTCCallEngine(configuration: .automated, time: time.timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        await time.settle()
        guard case .synthetic(let capture, _) = engine.sessions[session]?.local.video else {
            Issue.record("the session has no synthetic capture")
            return
        }
        let atStart = capture.framesProduced

        // Act
        await time.advance(by: .seconds(1))
        let afterOneSecond = capture.framesProduced
        await engine.end(session)
        await time.settle()
        let sleepersAfterEnd = time.sleeperCount
        await time.advance(by: .seconds(1))

        // Assert
        #expect(atStart == 1)
        #expect(afterOneSecond == 31)
        #expect(sleepersAfterEnd == 0)
        #expect(capture.framesProduced == 31)
    }

    /// A sample whose wakeup came a minute late (a main-actor stall, or a machine sleep the continuous clock counted) is
    /// the only one: the loop skips the 29 points of the 2 s grid it missed instead of asking WebRTC for each of them
    /// back to back, and waits for the next grid point after the clock's reading, 2 s away.
    @MainActor @Test func samplerWokenAMinuteLateTakesOneSampleNotOneForEveryMissedTick() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engine = WebRTCCallEngine(configuration: .automated, time: time.timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.listenOnly))
        var events = engine.events(session).makeAsyncIterator()
        engine.setStatisticsSampling(.whileVisible, for: session)
        await time.settle()
        time.holdWakeups()
        await time.advance(by: .seconds(60))

        // Act
        await time.releaseWakeups()
        let late = await events.next()
        _ = await time.continuous.sleepers(atLeast: 1)
        let nextDeadline = time.nextDeadline?.after
        engine.setStatisticsSampling(.paused, for: session)
        await engine.end(session)
        var later: [CallMediaEvent] = []
        while let event = await events.next() {
            later.append(event)
        }

        // Assert
        #expect(late == .stats(.poor))
        #expect(later.isEmpty)
        #expect(nextDeadline == .seconds(2))
    }

    /// Synthetic frames whose wakeup came a minute late are not drawn in a burst on the main actor: the late frame is
    /// the only one, and the loop waits for the next point of the 1/30 s grid after the clock's reading.
    @MainActor @Test func syntheticCaptureWokenAMinuteLateDrawsOneFrameNotTheFramesItMissed() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engine = WebRTCCallEngine(configuration: .automated, time: time.timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        await time.settle()
        guard case .synthetic(let capture, _) = engine.sessions[session]?.local.video else {
            Issue.record("the session has no synthetic capture")
            return
        }
        let atStart = capture.framesProduced
        time.holdWakeups()
        await time.advance(by: .seconds(60))

        // Act
        await time.releaseWakeups()
        let afterRelease = capture.framesProduced
        let nextDeadline = time.nextDeadline?.after
        await engine.end(session)

        // Assert
        #expect(atStart == 1)
        #expect(afterRelease == 2)
        #expect(nextDeadline.map { $0 > .zero && $0 <= SyntheticCapture.frameInterval } == true)
    }
}
