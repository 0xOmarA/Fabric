import FabricAPI
import FabricCore
import FabricStore
@testable import FabricSync
import Testing

/// The health the sync engine's failure policy attaches to its decisions (DC 6.3 failure table; ES 1.3.7; CR-W13-169):
/// answers that refuse `/sync` for the server's own reasons (5xx, rate limits, a 4xx with no narrower meaning) report
/// `serverTrouble` from the third in a row; connection-level failures report no health, since the coordinator's
/// connectivity of the homeserver says when it is unreachable; a storage fault reports nothing of the server's; and an
/// indexed answer ends the server's streak.
struct FailurePolicyHealthTests {
    /// Three refusing answers in a row report `serverTrouble` at the third, whatever mix of 503, rate limit and a
    /// proxy's 404 they are, and every later one keeps reporting it.
    @Test func thirdRefusingAnswerInARowReportsServerTrouble() throws {
        // Arrange
        var policy = FailurePolicy()
        let plan = try Self.longPoll()
        let jitter = try Jitter(1)
        let answers: [NetworkFailure] = [
            .serverUnavailable(status: 503), .rateLimited(retryAfter: nil), .rejected(.notFound, status: 404), .serverUnavailable(status: 502),
        ]

        // Act
        let healths = answers.map { Self.health(of: policy.network($0, plan: plan, elapsed: .milliseconds(20), receivedBytes: true, jitter: jitter)) }

        // Assert
        #expect(healths == [.none, .none, .reported(.serverTrouble), .reported(.serverTrouble)])
    }

    /// Connection-level failures report no health of their own: slow ones are retried at once, and fast ones back off
    /// blocked offline from the third, however many there are; the homeserver's reach is the coordinator's to say.
    @Test func connectionFailuresReportNoHealth() throws {
        // Arrange
        var slow = FailurePolicy()
        var fast = FailurePolicy()
        let plan = try Self.longPoll()
        let jitter = try Jitter(1)
        let failures: [ConnectivityFailure] = [.connectTimeout, .refused, .dns, .lostAfterSend, .tls(.handshake), .refused]

        // Act
        let slowDecisions = failures.map { slow.network(.connectivity($0), plan: plan, elapsed: .seconds(2), receivedBytes: false, jitter: jitter) }
        let fastDecisions = failures.map { fast.network(.connectivity($0), plan: plan, elapsed: .milliseconds(50), receivedBytes: false, jitter: jitter) }

        // Assert
        #expect(slowDecisions == Array(repeating: .retryNow(.connectivityRegained), count: failures.count))
        #expect(fastDecisions.prefix(2) == [.retryNow(.connectivityRegained), .retryNow(.connectivityRegained)])
        #expect(fastDecisions.dropFirst(2).map(Self.health) == Array(repeating: .none, count: failures.count - 2))
        #expect(fastDecisions.dropFirst(2).map(Self.blocker) == Array(repeating: .offline, count: failures.count - 2))
    }

    /// A storage fault after server trouble reports nothing of the server's: the disk, I/O, a busy store and a local
    /// fault back off with their own blocker and no health, although the server's streak still stands at three.
    @Test func storageFaultAfterServerTroubleCarriesNoServerHealth() throws {
        // Arrange
        var policy = FailurePolicy()
        let plan = try Self.longPoll()
        let jitter = try Jitter(1)
        for _ in 0..<3 {
            _ = policy.network(.serverUnavailable(status: 503), plan: plan, elapsed: .milliseconds(20), receivedBytes: true, jitter: jitter)
        }
        let constraint = StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "test"))

        // Act
        let faults: [StoreFailure] = [.diskFull, .io(code: 10), .busy, constraint]
        let decisions = faults.map { policy.storage($0, jitter: jitter) }

        // Assert
        #expect(decisions.map(Self.health) == [ReportedHealth.none, .none, .none, .none])
        #expect(decisions.map(Self.blocker) == [ReportedBlocker.storage(.full), .storage(.unavailable), .storage(.unavailable), .none])
    }

    /// An indexed answer ends the server's streak: two refusals, an indexed answer and two more report nothing, and only
    /// the third after the answer reports `serverTrouble` again.
    @Test func indexedAnswerEndsTheServersStreak() throws {
        // Arrange
        var policy = FailurePolicy()
        let plan = try Self.longPoll()
        let jitter = try Jitter(1)
        let refusal = NetworkFailure.serverUnavailable(status: 503)
        for _ in 0..<2 {
            _ = policy.network(refusal, plan: plan, elapsed: .milliseconds(20), receivedBytes: true, jitter: jitter)
        }

        // Act
        policy.answerIndexed()
        let after = (0..<3).map { _ in Self.health(of: policy.network(refusal, plan: plan, elapsed: .milliseconds(20), receivedBytes: true, jitter: jitter)) }

        // Assert
        #expect(after == [.none, .none, .reported(.serverTrouble)])
    }

    /// A long poll from `s1`.
    static func longPoll() throws -> RequestPlan {
        RequestPlan(
            planned: .incremental(try SyncToken("s1"), epoch: .first), kind: .incremental, filter: .live(.app), serverTimeout: .seconds(30),
            profile: .longPoll(serverTimeout: .seconds(30), attempt: 0), presence: .online, issuedAt: try CommitSeq(1))
    }

    /// The health `decision` reports.
    static func health(of decision: FailureDecision) -> ReportedHealth {
        guard case .backoff(_, _, _, let health) = decision, let health else {
            return .none
        }
        return .reported(health)
    }

    /// The blocker `decision` reports.
    static func blocker(_ decision: FailureDecision) -> ReportedBlocker {
        guard case .backoff(_, _, let blocker, _) = decision else {
            return .none
        }
        switch blocker {
        case .some(.offline): return .offline
        case .some(.storage(let storage)): return .storage(storage)
        case .some(.credentials), .some(.resourceLimit), .none: return .none
        }
    }
}

/// The health a decision carries, for comparison.
enum ReportedHealth: Equatable {
    /// None.
    case none
    /// This one.
    case reported(SyncHealth)
}

/// The blocker a backoff carries, for comparison.
enum ReportedBlocker: Equatable {
    /// None, or one these tests do not tell apart.
    case none
    /// No usable path.
    case offline
    /// Storage.
    case storage(StorageHealth)
}
