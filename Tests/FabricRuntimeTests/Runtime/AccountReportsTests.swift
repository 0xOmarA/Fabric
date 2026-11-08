import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The reports the agent's status rows and the test host's events are written from (PN 1.10.2, PN 4.4; PN-S42): opened
/// before the runtime starts, they deliver what the board showed at opening and every ownership state and health change
/// published after it, however late their own task starts.
@Suite(.scratchDirectory)
struct AccountReportsTests {
    /// A problem the board shows before the reports are opened (a retirement the runtime read from the registry, C13) is
    /// the first health the reports deliver, although the board never publishes it again.
    @Test
    func problemShownBeforeOpeningIsDelivered() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let runtime = try unit.processRuntime()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        await unit.environment.board.report(.problem(.syncStalled), from: .sync, account: account)
        let reports = await AccountReports.open(coordinator: runtime.coordinator, board: unit.environment.board)
        let sink = RecordingReportSink()

        // Act
        let reporting = time.activity.root("test.reports") { await reports.run(into: sink) }
        let health = await sink.waitForHealth(count: 1)
        reporting.cancel()
        await reporting.value

        // Assert
        #expect(health.map(\.account) == [account])
        #expect(health.map(\.health) == [.degraded(.syncStalled)])
    }

    /// The runtime runs and owns an account, and a problem is reported, after the reports were opened but before their
    /// task starts: the account's ownership states up to its owning and the problem are still delivered, in order. The
    /// store finished its first sync before (its lifecycle `initialized`), so the owner reports no catching up of its
    /// own that could come before or after the test's report.
    @Test
    func ownershipAndHealthChangedBeforeTheReportsRunAreStillDelivered() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        let reports = await AccountReports.open(coordinator: runtime.coordinator, board: unit.environment.board)
        let running = time.activity.root("test.runtime") { await runtime.run() }
        let owned = await recorder.waitForOwning()
        await unit.environment.board.report(.problem(.posterStalled), from: .poster, account: account.key)
        let sink = RecordingReportSink()

        // Act
        let reporting = time.activity.root("test.reports") { await reports.run(into: sink) }
        let ownership = await sink.waitForOwnership(count: owned.count)
        let health = await sink.waitForHealth(count: 1)
        reporting.cancel()
        await reporting.value
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(ownership.filter { $0.account == account.key }.map(\.state).prefix(owned.count) == owned[...])
        #expect(health.map(\.health) == [.degraded(.posterStalled)])
    }
}

/// Records what the reports deliver and wakes waiters; its waits end when the waiting task is cancelled.
private final class RecordingReportSink: AccountReportSink {
    /// The ownership changes and health so far.
    private let recorded = Mutex(RecordedReports())
    /// Woken by every delivery.
    private let changed = WakeSignal()

    /// Nothing recorded.
    init() {}

    /// Records the change.
    func ownershipChanged(_ change: OwnershipChange) async {
        recorded.withLock { $0.ownership.append(change) }
        changed.notify()
    }

    /// Records the health.
    func healthChanged(_ snapshot: HealthSnapshot) async {
        recorded.withLock { $0.health.append(snapshot) }
        changed.notify()
    }

    /// The ownership changes once at least `count` arrived, or what arrived when the task was cancelled.
    func waitForOwnership(count: Int) async -> [OwnershipChange] {
        await wait { $0.ownership.count >= count }.ownership
    }

    /// The health once at least `count` snapshots arrived, or what arrived when the task was cancelled.
    func waitForHealth(count: Int) async -> [HealthSnapshot] {
        await wait { $0.health.count >= count }.health
    }

    /// What was recorded once `isReached` holds, or when the task is cancelled.
    private func wait(until isReached: (RecordedReports) -> Bool) async -> RecordedReports {
        while true {
            let generation = changed.generation
            let now = recorded.withLock { $0 }
            if isReached(now) || Task.isCancelled {
                return now
            }
            await changed.wait(since: generation)
        }
    }
}

/// What a `RecordingReportSink` holds.
private struct RecordedReports: Sendable {
    /// Every ownership change, in delivery order.
    var ownership: [OwnershipChange] = []
    /// Every health, in delivery order.
    var health: [HealthSnapshot] = []
}
