import FabricAPI
import FabricCore
import FabricRuntime
import FabricSync
import FabricTestTime
import Testing

/// R1-P2 (PN 1.10.2, backbone 6.4): the watchdog restarts a sync request only when it was silent for twice its
/// deadline of awake time on a satisfied path; a response still receiving bytes is never cut, a computed request
/// inside its first-byte deadline is progress, unsatisfied time and waits between requests count for nothing, and
/// `syncStalled` needs 10 minutes without a commit or received bytes.
struct WatchdogTests {
    /// Each scenario's verdicts at the readings it names, against the outcome the rule states.
    @Test func watchdogRestartsOnlyASilentRequest() {
        // Arrange
        let longPoll = TimeoutProfile.longPoll(serverTimeout: .seconds(30), attempt: 0)
        let scenarios: [(String, [Duration], (inout SyncLivenessModel) -> Void)] = [
            ("silent long poll", [.seconds(89), .seconds(90)], { $0.requestStarted(longPoll, at: .zero) }),
            ("silent computed request", [.seconds(100), .seconds(239), .seconds(240)], { $0.requestStarted(.computed(attempt: 0), at: .zero) }),
            ("bytes every 50 s for 20 minutes", [.seconds(1_200)], { model in
                model.requestStarted(.computed(attempt: 0), at: .zero)
                for second in stride(from: 10, through: 1_200, by: 50) {
                    model.responseBytes(at: .seconds(second))
                }
            }),
            ("bytes stopped at 60 s", [.seconds(179), .seconds(180)], { model in
                model.requestStarted(longPoll, at: .zero)
                model.responseBytes(at: .seconds(60))
            }),
            ("path unsatisfied for an hour", [.seconds(3_689), .seconds(3_690)], { model in
                model.requestStarted(longPoll, at: .zero)
                model.pathChanged(.unsatisfied, at: .seconds(10))
                model.pathChanged(.satisfied, at: .seconds(3_610))
            }),
            ("backoff between requests for an hour", [.seconds(3_600)], { model in
                model.requestStarted(longPoll, at: .zero)
                model.requestCompleted(at: .seconds(5))
                model.idle(at: .seconds(5))
            }),
            ("failing requests for ten minutes", [.seconds(599), .seconds(600)], { model in
                for second in stride(from: 0, to: 600, by: 20) {
                    model.requestStarted(.standard, at: .seconds(second))
                    model.requestCompleted(at: .seconds(second + 1))
                    model.idle(at: .seconds(second + 1))
                }
            }),
        ]

        // Act
        let outcomes = scenarios.map { name, readings, events -> String in
            var model = SyncLivenessModel(at: .zero)
            events(&model)
            let verdicts = readings.map { reading in WatchdogTests.describe(model.verdict(at: reading)) }
            return "\(name): " + verdicts.joined(separator: ", ")
        }

        // Assert
        #expect(
            outcomes == [
                "silent long poll: keep progressing, restart progressing",
                "silent computed request: keep preparing, keep progressing, restart progressing",
                "bytes every 50 s for 20 minutes: keep slowLink",
                "bytes stopped at 60 s: keep slowLink, restart slowLink",
                "path unsatisfied for an hour: keep progressing, restart progressing",
                "backoff between requests for an hour: keep stalled",
                "failing requests for ten minutes: keep progressing, keep stalled",
            ])
    }

    /// A sync engine blocked by a full disk makes the account `storageUnavailable(.full)` on the board, and the next
    /// committed segment clears it (backbone 5.2 `diskFull` is visible; PN-S42): before, the blocker only paused the
    /// liveness clock and the account stayed healthy.
    @Test
    func fullDiskShowsStorageUnavailableUntilASegmentCommits() async throws {
        // Arrange
        let time = ManualTimeSource()
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let watchdog = DeliveryWatchdog(account: account, board: board, time: time.timeSource)
        let watch = SyncWatch(
            watchdog: watchdog, liveness: LivenessReporter(loop: LoopName("sync")),
            freshness: AccountFreshness(account: account, reporting: NoFreshnessReporting(), path: .satisfied))
        let changesWhileBlocked = board.changes()
        let changesAfterCommit = board.changes()
        let watching = time.activity.root("test.watchdog") { await watchdog.watch() }
        defer { watching.cancel() }

        // Act
        watch.activity(.blocked(.storage(.full)))
        let blocked = await WatchdogTests.next(storageHealth: true, in: changesWhileBlocked)
        watch.progressed(.segmentCommitted(index: 0, transaction: .milliseconds(5)))
        let committed = await WatchdogTests.next(storageHealth: false, in: changesAfterCommit)

        // Assert
        #expect(blocked == .degraded(.storageUnavailable(.full)))
        #expect(committed == .healthy)
        #expect(await board.accountProblem(of: account) == nil)
    }

    /// The next published health of the board that does (`storageHealth`) or does not show a storage problem.
    private static func next(storageHealth: Bool, in changes: TrackedStream<HealthSnapshot>) async -> DeliveryHealth? {
        for await snapshot in changes {
            let isStorage: Bool =
                switch snapshot.health {
                case .degraded(.storageUnavailable): true
                default: false
                }
            if isStorage == storageHealth {
                return snapshot.health
            }
        }
        return nil
    }

    /// A short text of a verdict: the restart decision and the health.
    private static func describe(_ verdict: LivenessVerdict) -> String {
        let restart =
            switch verdict.restart {
            case .keepRunning: "keep"
            case .restart: "restart"
            }
        let health =
            switch verdict.health {
            case .progressing: "progressing"
            case .catchingUp(.slowLink): "slowLink"
            case .catchingUp(.serverPreparing): "preparing"
            case .stalled: "stalled"
            }
        return "\(restart) \(health)"
    }
}
