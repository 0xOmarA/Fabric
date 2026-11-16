import FabricCore
import FabricStore
import FabricTestHarness
import FabricTestTime
import Synchronization

/// Drives a device's tracked work against tuwunel on its manual clock until an outcome is known (docs/TESTING.md 2,
/// "Waiting"; run-17 XD-E2EE-IDENTITY). The identity gate's owner and the identity operations' device both use it.
///
/// A manual clock's `settle()` only waits for quiescence, which holds while a request to tuwunel is on the wire, so an
/// outcome judged after it would depend on how fast tuwunel answered. The driver judges only at `Activity.idle()`:
/// no tracked task busy and none parked at an external wait, so nothing more happens without a stimulus. At idle:
///
/// - the outcome, once known, is returned;
/// - otherwise, when the earliest sleeper carries a label the call passes, the clock moves by exactly its `after`,
///   the advance is logged, and the drive goes on;
/// - otherwise a strict drive throws `OutcomeDriverFailure.stuck` with the clock's report at once, and a drive that
///   waits for the test's stimulus (`DriveMode.testCommits`) waits for the store's next commit, which the test's own
///   write makes, and goes on.
///
/// Every wait is a pending wait of the running test, so a stimulus that never comes is named by the runner's watchdog.
/// The shape is `LifecycleMac.driven`'s; over a real server only `idle()` is safe, because `quiescent()` would let
/// the driver move time while an answer is still coming.
///
/// ```swift
/// let watch = await engine.watch(id)
/// _ = try await engine.runUntilQuiescent()
/// let outcome = try await driver.drive("operation \(id) settles", mode: .strict(OutcomeDriver.standardPassable)) { watch.settled }
/// ```
struct OutcomeDriver: Sendable {
    /// The engine's retry backoff: the timer a failed attempt arms before the next one.
    static let retryTimer = "work.intent.retryTimer"
    /// The bound of a pause for a backup winner's key (`BackupRowWaiter.awaitSyncedBackupKeyChange`).
    static let backupRowsBound = "backupRows.bound"
    /// The pause before step 3 reads the own keys again after a read that did not show the upload
    /// (`BackupRowWaiter.pause`).
    static let publicationPause = "identity.publicationPause"
    /// What a drive passes unless the call names more: the three waits that only time ends in these scenarios.
    static let standardPassable: Set<String> = [retryTimer, backupRowsBound, publicationPause]

    /// The device's clocks, shared with its coordinator.
    let time: ManualTimeSource
    /// Every advance the driver made, oldest first.
    let advances = AdvanceLog()

    /// A driver of the work composed over `time`.
    init(time: ManualTimeSource) {
        self.time = time
    }

    /// Drives until `outcome` returns a value at idle, advancing past the sleepers `mode` passes; `purpose` names the
    /// drive in pending waits and failures.
    func drive<Value: Sendable>(
        _ purpose: String, mode: DriveMode, until outcome: () async throws -> Value?
    ) async throws -> Value {
        var stimulus = mode.commits.map { $0.wakeups.makeAsyncIterator() }
        let activity = time.activity
        while true {
            _ = await PendingWaits.shared.awaiting("\(purpose): no tracked task busy and no request on the wire") {
                await activity.idle()
            }
            if let value = try await outcome() {
                return value
            }
            if let advance = nextAdvance(passing: mode.passable) {
                advances.record(advance)
                await time.advance(by: advance.after)
                continue
            }
            guard var commits = stimulus, let subscription = mode.commits else {
                throw OutcomeDriverFailure.stuck(purpose: purpose, report: time.report)
            }
            let report = time.report
            let woke = await PendingWaits.shared.awaiting("\(purpose): the test's next commit (idle at \(report))") {
                await commits.next() != nil
            }
            guard woke else {
                throw OutcomeDriverFailure.stuck(purpose: purpose, report: report)
            }
            _ = subscription.drain()
            stimulus = commits
        }
    }

    /// The advance that wakes the earliest sleeper, when its label is one of `passable`.
    private func nextAdvance(passing passable: Set<String>) -> ClockAdvance? {
        guard let first = time.sleepers.first, let label = first.label, passable.contains(label), let deadline = time.nextDeadline else {
            return nil
        }
        return ClockAdvance(label: label, after: deadline.after)
    }
}

/// What a drive does at idle when the outcome is still open.
enum DriveMode: Sendable {
    /// Advances past the earliest sleeper when its label is one of these, and fails at once otherwise.
    case strict(Set<String>)
    /// Waits for the next commit of this subscription (the test's stimulus, taken before the engine started so no
    /// commit is missed), passing only the engine's retry timers on the way.
    case testCommits(ChangeSubscription)

    /// The labels this mode advances past.
    var passable: Set<String> {
        switch self {
        case .strict(let labels): labels
        case .testCommits: [OutcomeDriver.retryTimer]
        }
    }

    /// The subscription a stimulus drive waits on.
    var commits: ChangeSubscription? {
        switch self {
        case .strict: nil
        case .testCommits(let subscription): subscription
        }
    }
}

/// One advance a driver made: the label of the sleeper it woke and how far the clock moved.
struct ClockAdvance: Sendable, Hashable, CustomStringConvertible {
    /// The sleeping task's label.
    let label: String
    /// The distance the clock moved.
    let after: Duration

    /// `label+after`, for failure messages.
    var description: String {
        "\(label)+\(after)"
    }
}

/// The advances of a device's drives, in order, so a test asserts exactly how much time its outcome took.
final class AdvanceLog: Sendable {
    /// The advances so far.
    private let entries = Mutex<[ClockAdvance]>([])

    /// An empty log.
    init() {}

    /// Every advance so far, oldest first.
    var all: [ClockAdvance] {
        entries.withLock { $0 }
    }

    /// The number of advances so far: a mark for `since(_:)`.
    var count: Int {
        entries.withLock { $0.count }
    }

    /// The advances made after `mark` advances had been made.
    func since(_ mark: Int) -> [ClockAdvance] {
        entries.withLock { Array($0.dropFirst(mark)) }
    }

    /// Appends `advance`.
    func record(_ advance: ClockAdvance) {
        entries.withLock { $0.append(advance) }
    }
}

/// Why a drive stopped without an outcome.
enum OutcomeDriverFailure: Error, CustomStringConvertible {
    /// The device was idle with the outcome open and no sleeper the drive passes: nothing more would happen.
    case stuck(purpose: String, report: ClockReport)

    /// The purpose and the clock's report.
    var description: String {
        switch self {
        case .stuck(let purpose, let report): "\(purpose): idle with the outcome open and nothing to pass\n\(report)"
        }
    }
}
