import FabricSync
import Synchronization

/// Records the engine's activity and health for the loop tests.
final class LoopObserver: SyncObserver {
    /// The activities, in order.
    private let activities = Mutex<[SyncActivity]>([])
    /// The health values, in order.
    private let healths = Mutex<[SyncHealth]>([])

    /// An empty recorder.
    init() {}

    /// Records an activity.
    func activity(_ activity: SyncActivity) {
        activities.withLock { $0.append(activity) }
    }

    /// Ignored.
    func progressed(_ progress: SyncProgress) {}

    /// Records a health value.
    func health(_ health: SyncHealth) {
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
}
