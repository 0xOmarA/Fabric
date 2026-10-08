import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

/// The engine's transactions begin at its injected continuous clock's instant (backbone 3.7, CR-W6-4): attention
/// recency and a ring's time since receipt are judged against `CommitContext.now`, so after a jump of the process clock
/// (a machine sleep in a test host) a batch must begin at the jumped instant, never at the system clock behind it.
@Suite(.scratchDirectory)
struct SyncEngineClockTests {
    /// A batch applied an hour of process time after the clock's start begins exactly an hour after it, and the
    /// context source is asked for the facts at that instant.
    @Test func batchTransactionBeginsAtTheInjectedClocksInstant() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let clock = ImmediateClock()
        let time = clock.timeSource
        let start = time.continuousNow
        try await clock.sleep(until: clock.now.advanced(by: .seconds(3_600)), tolerance: nil)
        let beginnings = InstantLog()
        let contexts = CommitContextSource { now in
            beginnings.append(now)
            return .none
        }

        // Act
        _ = try await local.run(observer: LoopObserver(), time: time, contexts: contexts) {
            !beginnings.instants.isEmpty
        }

        // Assert
        #expect(beginnings.instants.first.map { start.duration(to: $0) } == .seconds(3_600))
    }
}

/// The instants a context source was asked for, in order.
private final class InstantLog: Sendable {
    /// The instants.
    private let log = Mutex<[ContinuousClock.Instant]>([])

    /// Records an instant.
    func append(_ instant: ContinuousClock.Instant) {
        log.withLock { $0.append(instant) }
    }

    /// The instants so far.
    var instants: [ContinuousClock.Instant] {
        log.withLock { $0 }
    }
}
