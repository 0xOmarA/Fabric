import FabricAPI
import FabricCore
import FabricE2EE
import FabricNet
import FabricStore
import FabricSync
import Foundation
import Synchronization

/// Records what the sync engine reports, so tests read activity, progress, health and freshness as data.
final class RecordingSyncObserver: SyncObserver {
    /// Everything reported, in order.
    private let reports = Mutex<[SyncReport]>([])

    /// An empty recorder.
    init() {}

    /// Records the activity.
    func activity(_ activity: SyncActivity) {
        reports.withLock { $0.append(.activity(activity)) }
    }

    /// Records the progress.
    func progressed(_ progress: SyncProgress) {
        reports.withLock { $0.append(.progress(progress)) }
    }

    /// Records the health.
    func health(_ health: SyncHealth) {
        reports.withLock { $0.append(.health(health)) }
    }

    /// Records the freshness.
    func freshness(_ freshness: StreamFreshness) {
        reports.withLock { $0.append(.freshness(freshness)) }
    }

    /// Everything so far.
    var all: [SyncReport] {
        reports.withLock { $0 }
    }

    /// The activities so far.
    var activities: [SyncActivity] {
        all.compactMap { report in
            guard case .activity(let activity) = report else {
                return nil
            }
            return activity
        }
    }

    /// The health values so far.
    var healths: [SyncHealth] {
        all.compactMap { report in
            guard case .health(let health) = report else {
                return nil
            }
            return health
        }
    }

    /// The freshness values so far.
    var freshnesses: [StreamFreshness] {
        all.compactMap { report in
            guard case .freshness(let freshness) = report else {
                return nil
            }
            return freshness
        }
    }

    /// The byte counts reported so far.
    var byteReports: [Int] {
        all.compactMap { report in
            guard case .progress(.responseBytes(let count)) = report else {
                return nil
            }
            return count
        }
    }

    /// The committed unit indexes so far.
    var committedUnits: [Int] {
        all.compactMap { report in
            guard case .progress(.segmentCommitted(let index, _)) = report else {
                return nil
            }
            return index
        }
    }
}

/// One report of the engine.
enum SyncReport: Sendable, Equatable {
    /// An activity.
    case activity(SyncActivity)
    /// A unit of progress.
    case progress(SyncProgress)
    /// A health value.
    case health(SyncHealth)
    /// A freshness value.
    case freshness(StreamFreshness)
}

/// The coordinator's received byte counts as the engine reads them.
struct CoordinatorBytes: ResponseByteSource {
    /// The coordinator.
    let coordinator: RequestCoordinator

    /// The totals of `trace`.
    func receivedBytes(of trace: TraceID) -> AsyncStream<Int> {
        let board = coordinator.progress.receivedBytes(of: trace)
        return AsyncStream { continuation in
            let task = Task {
                for await received in board {
                    continuation.yield(received.total)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Membership at an event that no test of the engine needs: unknown, so undecryptable reasons stay `unknown`.
struct UnknownMembershipAtEvent: EventMembershipSource {
    /// Unknown.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<MembershipAtEvent> {
        .unknown(.notYetLoaded)
    }
}

/// Every encrypted event would notify, so late keys decrypt it inline first (EI 1.20).
struct NotifyingRelevance: NotificationRelevance {
    /// Would notify.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<EventRelevance> {
        .known(.candidate)
    }
}
