import FabricAPI
import FabricCore
import FabricE2EE
import FabricNet
import FabricStore
import FabricSync
import FabricTestTime
import Foundation
import Synchronization

/// Records what the sync engine reports, so tests read activity, progress, health and freshness as data, and wait for
/// the engine to have reported a number of backoffs or byte counts (`untilBackoffs`, `untilByteReports`), resumed by
/// the report itself, never by a poll.
final class RecordingSyncObserver: SyncObserver {
    /// Everything reported, in order.
    private let reports = Mutex<[SyncReport]>([])
    /// The backoffs reported (`SyncActivity.backingOff`), for the waits on them.
    private let backoffs = CountWaiters()
    /// The byte counts reported (`SyncProgress.responseBytes`), for the waits on them.
    private let bytes = CountWaiters()
    /// The units committed (`SyncProgress.segmentCommitted`), for the waits on them.
    private let units = CountWaiters()

    /// An empty recorder.
    init() {}

    /// Records the activity.
    func activity(_ activity: SyncActivity) {
        reports.withLock { $0.append(.activity(activity)) }
        if case .backingOff = activity {
            backoffs.increment()
        }
    }

    /// Records the progress.
    func progressed(_ progress: SyncProgress) {
        reports.withLock { $0.append(.progress(progress)) }
        switch progress {
        case .responseBytes: bytes.increment()
        case .segmentCommitted: units.increment()
        case .requestCompleted: break
        }
    }

    /// The units committed so far.
    var unitCount: Int {
        units.count
    }

    /// Returns once the engine or job has committed at least `target` units; each is reported right after its commit.
    func untilUnits(atLeast target: Int) async {
        await units.wait(atLeast: target)
    }

    /// Returns once the engine has reported at least `target` backoffs; the engine reports one just before it
    /// waits out its delay.
    func untilBackoffs(atLeast target: Int) async {
        await backoffs.wait(atLeast: target)
    }

    /// Returns once the engine has reported at least `target` counts of response bytes received.
    func untilByteReports(atLeast target: Int) async {
        await bytes.wait(atLeast: target)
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

    /// The causes of the backoffs the engine reported, in order.
    var backoffCauses: [BackoffCause] {
        activities.compactMap { activity in
            guard case .backingOff(let cause) = activity else {
                return nil
            }
            return cause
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

    /// Whether the coordinator's request carrying `trace` has received its head or body bytes.
    func hasResponseBytes(of trace: TraceID) async -> Bool {
        await coordinator.hasResponseBytes(trace: trace)
    }

    /// The totals of `trace`, from the coordinator's progress board, read as an external wait (`CoordinatorWait`): the
    /// board's stream is a plain one until C-NET tracks it. `receive` does not outlive the call: the wait returns only
    /// once its child has ended.
    func forwardReceivedBytes(of trace: TraceID, to receive: @Sendable (Int) -> Void) async {
        let coordinator = coordinator
        await withoutActuallyEscaping(receive) { receive in
            await CoordinatorWait.external(on: "net.progress") {
                for await received in coordinator.progress.receivedBytes(of: trace) {
                    receive(received.total)
                }
            }
        }
    }
}

/// The engine's sender over the coordinator (or a recorder in front of it), each request an external wait
/// (`CoordinatorWait`): the coordinator does not track its exchanges until C-NET does.
struct CoordinatorSends: RequestSender {
    /// The sender the requests go to.
    let base: any RequestSender

    /// Sends through `base` as an external wait on `net.send`.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let base = base
        let result = await CoordinatorWait.external(on: "net.send") { () async -> Result<Received<E.Response>, NetworkFailure> in
            do throws(NetworkFailure) {
                return .success(try await base.send(endpoint, scope: scope, options: options))
            } catch {
                return .failure(error)
            }
        }
        return try result.get()
    }

    /// Reads through `base` as an external wait on `net.send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        let base = base
        let result = await CoordinatorWait.external(on: "net.send") { () async -> Result<Received<E.Response>, NetworkFailure> in
            do throws(NetworkFailure) {
                return .success(try await base.read(endpoint, scope: scope, options: options))
            } catch {
                return .failure(error)
            }
        }
        return try result.get()
    }
}

/// The coordinator's waits, declared external for an engine on the fixture's tracked manual clock (backbone 3.7).
///
/// The engine races its request, the byte forwarding and the stop switch in a tracked group, so each child is busy
/// until it parks at a tracked wait. The coordinator's send and progress board are not tracked waits until C-NET
/// converts them (its exchange wait becomes an `ExternalWait` on `net.exchange`, its board a `TrackedStream`); until
/// then a child waiting on them stays busy for as long as the request is outstanding, and every `advance` of the
/// fixture's clock blocks behind it. Here the wait runs in a child that clears the tracked mark, behind one
/// `ExternalWait`, so the waiting child is idle and listed under the snapshot's `external`; cancelling the caller
/// cancels the wait. Drop it once C-NET's coordinator is merged.
enum CoordinatorWait {
    /// Runs `operation` as an external wait on `source` and returns its value.
    static func external<Value: Sendable>(on source: String, _ operation: @escaping @Sendable () async -> Value) async -> Value {
        await withTrackedTaskGroup(in: .untracked, of: Void.self, returning: Value.self) { group in
            await ExternalWait.wait(on: source) { (resumer: TrackedResumer<Value, Never>) in
                group.addTask(source) {
                    resumer.resume(returning: await operation())
                }
            }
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

/// Membership at an event for tests whose events all come after Alice's join: visible, so an undecryptable event
/// whose key has not arrived is `keyNotYetReceived` and EI asks the own devices for it (EI 1.20, 1.22). DC's
/// `membershipAt` is not wired into the engine tests, so this stands in for it.
struct VisibleMembershipAtEvent: EventMembershipSource {
    /// Visible.
    func membership(at event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<MembershipAtEvent> {
        .known(.visible)
    }
}

/// Every encrypted event would notify, so late keys decrypt it inline first (EI 1.20).
struct NotifyingRelevance: NotificationRelevance {
    /// Would notify.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<EventRelevance> {
        .known(.candidate)
    }
}

/// Notification relevance a test chooses: the marked events would notify, every other event would not, so late
/// keys decrypt the marked ones inline first (EI 1.20).
final class MarkedRelevance: NotificationRelevance {
    /// The events that would notify.
    private let marked = Mutex<Set<EventId>>([])

    /// No event marked.
    init() {}

    /// Marks `events` as notification candidates.
    func mark(_ events: [EventId]) {
        marked.withLock { $0.formUnion(events) }
    }

    /// A candidate when marked, else not.
    func relevance(of event: EncryptedEventRef, in room: RoomId, txn: borrowing WriteTransaction) throws(StoreFailure) -> Knowledge<EventRelevance> {
        let candidate = marked.withLock { $0.contains(event.id) }
        return .known(candidate ? .candidate : .muted)
    }
}
