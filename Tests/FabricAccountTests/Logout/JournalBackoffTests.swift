import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// The logout journal's server step on a manual clock (EI 1.11; backbone 3.7): a transient failure waits out the
/// central policy's backoff on the continuous clock, so the test moves time to the backoff's last nanosecond and past
/// it and counts the requests sent.
@Suite(.serialized, .scratchDirectory)
struct JournalBackoffTests {
    /// A server logout answered 503 records one owed attempt, waits exactly the `mustSucceed` policy's first 2 s
    /// backoff, is sent again only when it ends, and the second answer ends the session and removes the owed logout
    /// and the pending item.
    @Test func aServerLogoutThatFailedTransientlyIsSentAgainExactlyWhenItsBackoffEnds() async throws {
        // Arrange
        let fixture = try await JournalFixture.make()
        let sender = ScriptedSender()
        sender.script(.logout, .failure(.serverUnavailable(status: 503)))
        sender.script(.logout, .value(JSONObject()))
        let journal = fixture.journal(sender: sender)
        _ = try await journal.beginLogout(fixture.account, consent: fixture.consent)
        let resuming = fixture.time.activity.root("test.resume") { await journal.resume(fixture.account) }
        await fixture.time.continuous.sleepers(atLeast: 1)

        // Act
        let backoff = fixture.time.nextDeadline
        let owedWhileWaiting = try await fixture.logouts.lookup(fixture.account)
        await fixture.time.advance(by: .seconds(2) - .nanoseconds(1))
        let sentBeforeTheBackoffEnded = sender.requests(.logout).count
        await fixture.time.advance(by: .nanoseconds(1))
        let progress = await resuming.value

        // Assert
        #expect(backoff?.after == .seconds(2))
        #expect(sentBeforeTheBackoffEnded == 1)
        #expect(progress == .completed(.sessionEnded))
        guard case .owed(let owed) = owedWhileWaiting else {
            Issue.record("no server logout was owed while the retry waited")
            return
        }
        #expect(owed.attempts == 1)
        #expect(owed.lastFailure == .failed(.serverTransient))
        #expect(sender.requests(.logout).count == 2)
        #expect(try await fixture.logouts.lookup(fixture.account) == .noneOwed)
        #expect(fixture.keychain.value(of: fixture.pendingItem) == nil)
    }
}
