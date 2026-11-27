import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Synchronization
import Testing

/// A sign-out confirmed while the server could not be reached reaches it as soon as it is back (lead 2026-11-27): while
/// the network is up and only the server refuses, the attempts are never more than 30 s apart in the sign-out's first
/// day, where the `mustSucceed` pause grew to five minutes (row A18 waited 141 s after the server came back). Each order
/// of events is forced by the scripted answers and the manual clock, never by repeats. And when the server turns
/// reachable during a pause (a request to it answered, or the path came back), the logout leaves at once.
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

    /// The server refused the logout twice and the journal pauses 4 s; the server turns reachable 1 s into that pause (a
    /// request to it was answered, or the path came back): the logout leaves at once, the clock not moving, and ends the
    /// session. A journal that waited out its pause would send nothing until the pause ended.
    @Test func aSignOutMadeWhileTheServerWasOutOfReachLeavesAtOnceWhenItIsBack() async throws {
        // Arrange
        let fixture = try await JournalFixture.make(credentials: .legacyRefreshable)
        let sender = ScriptedSender()
        sender.script(.logout, .failure(.connectivity(.refused)))
        sender.script(.logout, .failure(.connectivity(.refused)))
        sender.script(.logout, .value(JSONObject()))
        let reachability = SteppedReachability()
        let journal = fixture.journal(sender: sender, reachability: reachability)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.settle()
        await fixture.time.advance(by: .seconds(3))
        let sentWhileOutOfReach = sender.sessionEndings.count

        // Act
        reachability.turn(reachable: true)
        await fixture.time.settle()
        let sentOnceBack = sender.sessionEndings.count
        let progress = await resuming.value

        // Assert
        #expect(sentWhileOutOfReach == 2)
        #expect(sentOnceBack == 3)
        #expect(progress == .completed(.sessionEnded))
    }
}

/// A server's reachability that the test turns: each follower hears "not reachable" first, then every turn.
final class SteppedReachability: ServerReachabilitySource, Sendable {
    /// The continuations of the followers so far.
    private let followers = Mutex<[TrackedStream<Bool>.Continuation]>([])

    /// Hands "not reachable", then each turn, to `receive` until the calling task is cancelled.
    func follow(_ homeserver: HomeserverURL, _ receive: @Sendable (Bool) -> Void) async {
        let pair = TrackedStream<Bool>.makeStream()
        followers.withLock { $0.append(pair.continuation) }
        receive(false)
        for await reachable in pair.stream {
            receive(reachable)
        }
    }

    /// Tells every follower the server is now `reachable` or not.
    func turn(reachable: Bool) {
        for follower in followers.withLock({ $0 }) {
            _ = follower.yield(reachable)
        }
    }
}
