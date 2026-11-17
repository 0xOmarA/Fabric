import FabricAPI
import FabricCore
import FabricStore
@testable import FabricSync
import Testing

/// A `/sync` answer dropped for passing its bound (hostile-input audit A11, FabricNet's `ResponseBounds`) is an
/// unreadable answer to the engine: each one in a row waits a longer pause than the last, never retries at once, and from
/// the fifth the account reports unreadable responses, so a server that keeps sending one cannot make a hot loop.
struct TooLargeAnswerPolicyTests {
    /// Six too-large answers in a row: six backoffs, each longer than the one before, the fifth and sixth reporting
    /// unreadable responses.
    @Test func tooLargeAnswersBackOffEachLongerAndReportUnreadableResponses() throws {
        // Arrange
        var policy = FailurePolicy()
        let plan = RequestPlan(
            planned: .incremental(try SyncToken("s1"), epoch: .first), kind: .incremental, filter: .live(.app), serverTimeout: .seconds(30),
            profile: .longPoll(serverTimeout: .seconds(30), attempt: 0), presence: .online, issuedAt: try CommitSeq(1))
        let jitter = try Jitter(1)

        // Act
        let decisions = (0..<6).map { _ in
            policy.network(.protocolViolation(.tooLarge(limit: 512 << 20)), plan: plan, elapsed: .seconds(3), receivedBytes: true, jitter: jitter)
        }

        // Assert
        let pauses = decisions.compactMap { decision -> Duration? in
            guard case .backoff(let delay, .unreadable, _, _) = decision else {
                return nil
            }
            return delay
        }
        let healths = decisions.map { decision -> SyncHealth? in
            guard case .backoff(_, _, _, let health) = decision else {
                return nil
            }
            return health
        }
        #expect(pauses.count == 6)
        #expect(zip(pauses, pauses.dropFirst()).allSatisfy { $0 < $1 })
        #expect(pauses.allSatisfy { $0 >= .seconds(1) })
        #expect(healths == [nil, nil, nil, nil, .unreadableResponses, .unreadableResponses])
    }
}
