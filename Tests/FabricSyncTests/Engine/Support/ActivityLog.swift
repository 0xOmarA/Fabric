import FabricSync
import Synchronization

/// One ordered log of assertion begins and ends and of the engine's reports, so a test can check what ran while an
/// assertion was held.
final class ActivityLog: Sendable {
    /// The entries, in order.
    private let state = Mutex<[ActivityEntry]>([])

    /// An empty log.
    init() {}

    /// Appends `entry`.
    func append(_ entry: ActivityEntry) {
        state.withLock { $0.append(entry) }
    }

    /// The entries so far.
    var entries: [ActivityEntry] {
        state.withLock { $0 }
    }

    /// The reports made while an assertion was held, and those made while none was.
    var split: ActivitySplit {
        var depth = 0
        var held: [ActivityEntry] = []
        var free: [ActivityEntry] = []
        for entry in entries {
            switch entry {
            case .began: depth += 1
            case .ended: depth -= 1
            case .polling, .segment: depth > 0 ? held.append(entry) : free.append(entry)
            }
        }
        return ActivitySplit(held: held, free: free, open: depth)
    }
}

/// One entry of an `ActivityLog`.
enum ActivityEntry: Sendable, Equatable {
    /// An assertion began.
    case began(AssertedWork)
    /// An assertion ended.
    case ended(AssertedWork)
    /// The engine started waiting for a request.
    case polling
    /// The engine committed a unit.
    case segment
}

/// The reports of a log, by whether an assertion was held.
struct ActivitySplit: Sendable {
    /// Made while held.
    let held: [ActivityEntry]
    /// Made while nothing was held.
    let free: [ActivityEntry]
    /// Assertions begun and not ended.
    let open: Int
}

/// Assertions that log their begins and ends.
struct LoggedActivity: ActivityAssertions {
    /// The log.
    let log: ActivityLog

    /// Logs the begin.
    func begin(_ work: AssertedWork) -> any HeldActivity {
        log.append(.began(work))
        return LoggedHold(log: log, work: work)
    }
}

/// An assertion that logs its end once.
final class LoggedHold: HeldActivity {
    /// The log.
    private let log: ActivityLog
    /// The work.
    private let work: AssertedWork
    /// Whether it ended.
    private let ended = Mutex(false)

    /// A hold of `work` logging to `log`.
    init(log: ActivityLog, work: AssertedWork) {
        self.log = log
        self.work = work
    }

    /// Logs the end the first time.
    func end() {
        let first = ended.withLock { ended in
            defer { ended = true }
            return !ended
        }
        if first {
            log.append(.ended(work))
        }
    }
}

/// The engine's polling and committed units, logged.
struct LoggedSyncObserver: SyncObserver {
    /// The log.
    let log: ActivityLog

    /// Logs polling.
    func activity(_ activity: SyncActivity) {
        if case .polling = activity {
            log.append(.polling)
        }
    }

    /// Logs committed units.
    func progressed(_ progress: SyncProgress) {
        if case .segmentCommitted = progress {
            log.append(.segment)
        }
    }

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}
}
