import FabricAPI
import FabricCore
import FabricStore
@testable import FabricSync
import Testing

/// The pace of `/sync` after connection failures (DC 6.3 failure table; backbone 4.6; common rule "a request that fails
/// is tried again at a bounded, growing pace"): whatever each failure took, a refusal in a second or a certificate
/// failure in two, the first two in a row are retried at once, so the coordinator sees two in a row as fast as before
/// and the "Can't reach" line shows as soon as it did; every later one waits the central policy's `userVisible` pause,
/// 2 s doubling to 60 s. A success, an indexed answer and a retry request of the runtime (the path returned or changed,
/// the Mac woke, the person brought Fabric forward) start the streak again, the retry request at most once per 60 s.
struct ConnectionFailurePaceTests {
    /// The delays (none: retried at once) of `count` connection failures in a row that each took `elapsed`.
    static func delays(_ policy: inout FailurePolicy, _ count: Int, elapsed: Duration, failure: ConnectivityFailure = .refused) throws -> [Duration?] {
        let plan = try FailurePolicyHealthTests.longPoll()
        return (0..<count).map { _ in
            switch policy.network(.connectivity(failure), plan: plan, elapsed: elapsed, receivedBytes: false, jitter: .none) {
            case .retryNow: nil
            case .backoff(let delay, _, _, _): delay
            case .reread, .continuityLoss, .exit: .zero
            }
        }
    }

    /// Ten refusals that each took 2 s: two at once, then 2, 4, 8, 16, 32 s and the 60 s cap, the backbone's
    /// `userVisible` formula with no jitter; a TLS failure and a connect timeout pace the same.
    @Test(arguments: [ConnectivityFailure.refused, .tls(.handshake), .connectTimeout])
    func slowConnectionFailuresWaitAGrowingPause(_ failure: ConnectivityFailure) throws {
        // Arrange
        var policy = FailurePolicy()

        // Act
        let delays = try Self.delays(&policy, 10, elapsed: .seconds(2), failure: failure)

        // Assert
        #expect(delays == [nil, nil, .seconds(2), .seconds(4), .seconds(8), .seconds(16), .seconds(32), .seconds(60), .seconds(60), .seconds(60)])
    }

    /// The pause is the central policy's, not a copy: each wait equals `RetryPolicy.backoff` of `userVisible` at the
    /// streak's count past the immediate retries, with the engine's jitter applied.
    @Test func thePauseIsTheCentralPolicysBackoff() throws {
        // Arrange
        var policy = FailurePolicy()
        let plan = try FailurePolicyHealthTests.longPoll()
        let jitter = try Jitter(0.5)

        // Act
        let decisions = (0..<6).map { _ in policy.network(.connectivity(.refused), plan: plan, elapsed: .seconds(1), receivedBytes: false, jitter: jitter) }

        // Assert
        let expected = try (1...4).map { attempt in
            FailureDecision.backoff(
                RetryPolicy.backoff(profile: .userVisible, attempt: try RetryAttempt(attempt), jitter: jitter), cause: .failure(.connectivity),
                blocker: .offline, health: nil)
        }
        #expect(Array(decisions.dropFirst(2)) == expected)
    }

    /// A success and an indexed answer each start the streak again: the next two failures are retried at once.
    @Test func anAnswerStartsTheStreakAgain() throws {
        // Arrange
        var succeeded = FailurePolicy()
        var indexed = FailurePolicy()
        _ = try Self.delays(&succeeded, 5, elapsed: .seconds(2))
        _ = try Self.delays(&indexed, 5, elapsed: .seconds(2))

        // Act
        succeeded.succeeded()
        indexed.answerIndexed()

        // Assert
        #expect(try Self.delays(&succeeded, 3, elapsed: .seconds(2)) == [nil, nil, .seconds(2)])
        #expect(try Self.delays(&indexed, 3, elapsed: .seconds(2)) == [nil, nil, .seconds(2)])
    }

    /// A retry request is admitted and starts the streak again; a second one within 60 s of it is refused and changes
    /// nothing, and one 60 s after it is admitted (backbone 4.6, attack R1-P11).
    @Test func aRetryRequestStartsTheStreakAgainAtMostOncePerMinute() throws {
        // Arrange
        var policy = FailurePolicy()
        let start = Duration.seconds(100)
        _ = try Self.delays(&policy, 4, elapsed: .seconds(2))

        // Act
        let first = policy.retryRequested(at: start)
        let afterFirst = try Self.delays(&policy, 3, elapsed: .seconds(2))
        let second = policy.retryRequested(at: start + .seconds(59))
        let withinAMinute = try Self.delays(&policy, 1, elapsed: .seconds(2))
        let third = policy.retryRequested(at: start + .seconds(60))
        let aMinuteLater = try Self.delays(&policy, 3, elapsed: .seconds(2))

        // Assert
        #expect([first, second, third] == [true, false, true])
        #expect(afterFirst == [nil, nil, .seconds(2)])
        #expect(withinAMinute == [.seconds(4)])
        #expect(aMinuteLater == [nil, nil, .seconds(2)])
    }

    /// A connection failure that waited out the request's whole first-byte deadline (a connect that never completed, a
    /// long poll never answered) is paced by that deadline: it is asked again at once with a longer one and not counted,
    /// so two refusals after it are still retried at once and the third waits the first pause.
    @Test func aFailureThatWaitedOutTheDeadlineIsNotCounted() throws {
        // Arrange
        var policy = FailurePolicy()
        let plan = try FailurePolicyHealthTests.longPoll()
        _ = try Self.delays(&policy, 2, elapsed: .seconds(2))

        // Act
        let timedOut = policy.network(
            .connectivity(.connectTimeout), plan: plan, elapsed: plan.profile.firstByteDeadline, receivedBytes: false, jitter: .none)
        let next = try Self.delays(&policy, 1, elapsed: .seconds(2))

        // Assert
        #expect(timedOut == .retryNow(.firstByteTimedOut))
        #expect(next == [.seconds(2)])
    }

    /// A network epoch's cancellation is retried at once and is no failure of the connection: it neither counts nor
    /// ends the streak.
    @Test func aNetworkChangeIsRetriedAtOnceAndNotCounted() throws {
        // Arrange
        var policy = FailurePolicy()
        let plan = try FailurePolicyHealthTests.longPoll()
        _ = try Self.delays(&policy, 3, elapsed: .seconds(2))

        // Act
        let changed = policy.network(.connectivity(.networkChanged), plan: plan, elapsed: .seconds(2), receivedBytes: false, jitter: .none)
        let next = try Self.delays(&policy, 1, elapsed: .seconds(2))

        // Assert
        #expect(changed == .retryNow(.connectivityRegained))
        #expect(next == [.seconds(4)])
    }
}
