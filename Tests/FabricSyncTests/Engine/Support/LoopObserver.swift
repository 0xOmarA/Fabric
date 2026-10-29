import FabricSync
import Synchronization

/// Records the engine's activity and health for the loop tests.
final class LoopObserver: SyncObserver {
    /// The activities, in order.
    private let activities = Mutex<[SyncActivity]>([])
    /// The health values, in order.
    private let healths = Mutex<[SyncHealth]>([])
    /// The backoffs reported before the first health value, once one was.
    private let backoffsAtFirstHealth = Mutex<Int?>(nil)

    /// An empty recorder.
    init() {}

    /// Records an activity.
    func activity(_ activity: SyncActivity) {
        activities.withLock { $0.append(activity) }
    }

    /// Ignored.
    func progressed(_ progress: SyncProgress) {}

    /// Records a health value, and how many backoffs came before the first.
    func health(_ health: SyncHealth) {
        let backoffs = activities.withLock { activities in
            activities.filter { if case .backingOff = $0 { true } else { false } }.count
        }
        backoffsAtFirstHealth.withLock { $0 = $0 ?? backoffs }
        healths.withLock { $0.append(health) }
    }

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}

    /// The activities so far.
    var recordedActivities: [SyncActivity] {
        activities.withLock { $0 }
    }

    /// The health values so far.
    var recordedHealth: [SyncHealth] {
        healths.withLock { $0 }
    }

    /// The backoffs the engine reported before its first health value: the failure count at which it reported it
    /// (the engine reports a failure's health before that failure's backoff); `nil` while none was reported.
    var backoffsBeforeFirstHealth: Int? {
        backoffsAtFirstHealth.withLock { $0 }
    }
}
