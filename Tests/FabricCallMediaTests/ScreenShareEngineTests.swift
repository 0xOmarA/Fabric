@testable import FabricCallMedia
import FabricCore
import FabricTestTime
import FabricVoIP
import Testing

/// The engine's side of Stop Sharing and the restart from the picker (CR-W14-17 (1), A105), over real WebRTC
/// without a device: what `shareScreen` refuses before any capture starts, and the event a screen capture that
/// stopped on its own becomes. No test here captures a screen, so none asks for screen-recording access.
@MainActor
@Suite struct ScreenShareEngineTests {
    /// Receive-only audio and synthetic video: a session that captures no screen.
    private static let synthetic = CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))
    /// A selection nobody registered.
    private static let unpicked = ScreenShareSelection(contentID: "never-picked")

    /// Content that was never picked is refused as no screen, before the session's capture is touched.
    @Test func unpickedContentIsRefusedAsNoScreen() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))

        // Act
        let failure = await #expect(throws: CallMediaFailure.self) {
            try await engine.shareScreen(session, Self.unpicked)
        }
        await engine.end(session)

        // Assert
        #expect(failure == .noDevice(.screen))
    }

    /// A session the engine does not know fails as `unknownSession`.
    @Test func unknownSessionIsRefusedAsUnknownSession() async {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)

        // Act
        let failure = await #expect(throws: CallMediaFailure.self) {
            try await engine.shareScreen(MediaSessionID(99), Self.unpicked)
        }

        // Assert
        #expect(failure == .unknownSession)
    }

    /// A screen capture that stopped on its own reaches the session machine as `screenShareStopped`, which it takes
    /// as Stop Sharing, never as a capture failure that would end the call.
    @Test func captureStoppedOnItsOwnIsReportedAsScreenShareStopped() async throws {
        // Arrange
        let engine = WebRTCCallEngine(configuration: .automated, time: ManualTimeSource().timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        let events = engine.events(session)
        let deliver = try #require(engine.sessions[session]?.deliver)

        // Act
        deliver(.screenShareStopped)
        var first: CallMediaEvent?
        stream: for await event in events {
            switch event {
            case .screenShareStopped, .captureFailed:
                first = event
                break stream
            case .localCandidate, .gatheringComplete, .connection, .remoteStreams, .remoteMedia, .stats, .keypad, .tonesRefused:
                continue
            }
        }
        await engine.end(session)

        // Assert
        #expect(first == .screenShareStopped)
    }
}
