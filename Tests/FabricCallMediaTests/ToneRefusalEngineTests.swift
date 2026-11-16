@testable import FabricCallMedia
import FabricCore
import FabricTestTime
import FabricVoIP
import Testing

/// The engine's side of a keypad tone WebRTC does not carry (spec "DTMF"), over real WebRTC without a device: the tones
/// the session's pacer gives up reach the call's session as `tonesRefused`, which tells the person, instead of being
/// dropped with only a log line.
@MainActor
@Suite struct ToneRefusalEngineTests {
    /// Receive-only audio and synthetic video: a session that captures nothing.
    private static let synthetic = CapturePlan(audio: .receiveOnly, video: .synthetic(.frameCounter))

    /// Tones sent in a session whose audio carries none (never connected, so WebRTC's sender cannot insert tones) are
    /// given up and reported, with their number, as the session's events: every tone sent is reported. The events are read
    /// once the session ended, which finishes them, so a report that never comes fails the test instead of holding it.
    @Test func tonesTheAudioDoesNotCarryAreReportedAsRefused() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engine = WebRTCCallEngine(configuration: .automated, time: time.timeSource)
        let session = try await engine.prepare(MediaSessionRequest(iceServers: [], capture: Self.synthetic))
        let events = engine.events(session)

        // Act
        await engine.sendTone(session, .one)
        await engine.sendTone(session, .two)
        await time.settle()
        let givenUp = engine.sessions[session]?.tones.givenUp
        await engine.end(session)
        var reported = 0
        for await event in events {
            if case .tonesRefused(let count) = event {
                reported += count
            }
        }

        // Assert
        #expect(givenUp == [.one, .two])
        #expect(reported == 2)
    }
}
