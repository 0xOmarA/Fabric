import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// A sign-out confirmed while the server could not be reached reaches it as soon as it is back (lead 2026-11-27): while
/// the network is up and only the server refuses, the attempts are never more than 30 s apart in the sign-out's first
/// day, where the `mustSucceed` pause grew to five minutes (row A18 waited 141 s after the server came back). Each order
/// of events is forced by the scripted answers and the manual clock, never by repeats.
@Suite(.serialized, .scratchDirectory)
struct SignOutReachesTheServerAtOnceTests {
    /// The server refuses every connection five times, then answers: the attempts go at 0, 2, 6, 14 and 30 s (pauses of
    /// 2, 4, 8 and 16 s), and the fifth pause is 30 s, not 32, so the logout that ends the session leaves at 60 s.
    @Test func aServerThatRefusesConnectionsIsTriedAgainWithinThirtySeconds() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacyRefreshable)
        let sender = ScriptedSender()
        for _ in 0..<5 {
            sender.script(.logout, .failure(.connectivity(.refused)))
        }
        sender.script(.logout, .value(JSONObject()))
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.settle()

        // Act
        for _ in 0..<6 {
            await fixture.time.advance(by: .seconds(10))
        }
        let sentBySixtySeconds = sender.sessionEndings.count
        await fixture.time.advance(by: .seconds(10))
        let progress = await resuming.value

        // Assert
        #expect(sentBySixtySeconds == 6)
        #expect(progress == .completed(.sessionEnded))
    }
}
