import FabricCore
import FabricStore
import FabricWork
import Foundation
import Synchronization

/// What a `HookedCheckJoinKind` calls from inside the engine's snapshots: its observation checks' and its scheduling
/// snapshots'.
protocol CheckHook: Sendable {
    /// Called by the kind's `isObserved` inside a check's snapshot before it answers; a failure thrown here is the
    /// check's storage trouble.
    func checking() throws(StoreFailure)
    /// Called by the kind's start order inside every scheduling snapshot of the engine that holds one of its intents.
    func scheduled(in snapshot: borrowing ReadTransaction) throws(StoreFailure)
}

/// Storage faults thrown by the next observation checks, one per check (backbone 5.2: storage trouble of a check).
extension StoreFaults: CheckHook {
    /// Throws the next fault, if one is left.
    func checking() throws(StoreFailure) {
        try raiseNext()
    }

    /// Nothing.
    func scheduled(in snapshot: borrowing ReadTransaction) throws(StoreFailure) {}
}

/// Holds the first observation check of a `HookedCheckJoinKind` inside its snapshot while a change of the room's
/// membership commits, so that check's snapshot predates the commit and the engine reads the commit while the check is
/// in flight (DC 5.4).
///
/// The gate drives the interleaving itself, so a test only runs the engine to quiescence and nothing in the test waits
/// on the gate: the first check holds, the gate commits `change` from a task of its own, and the first scheduling
/// snapshot the engine reads after the hold began ends it, recording whether it showed the change. The engine's
/// reconcile matches the commit against the watches after that snapshot and before it absorbs the check's answer, so
/// the commit reaches the engine with the check still in flight. A commit that fails ends the hold at once and is
/// recorded, so a test whose arrangement broke fails on `holdEnd` instead of hanging.
///
/// The hold blocks one reader of the engine's pool, and `ReaderPool` hands readers out in strict rotation: a read
/// that rotates onto the held reader waits for the hold. The scheduling read that ends the hold is the next read, so
/// it lands on another reader; the tests run the engine on `readers` connections, so it still does when up to
/// `readers - 2` reads that are not scheduling snapshots come first. `release()` ends a hold for good; a test calls it
/// in a `defer`.
final class ObservationGate: CheckHook {
    /// The reader connections of the pool a test runs the gated engine on.
    static let readers = 4

    /// The checks so far and where the hold stands.
    private let state = Mutex(ObservationGateState())
    /// Signalled once to end the hold.
    private let gate = DispatchSemaphore(value: 0)
    /// The effect (`TestEffects`) the gate commits while the first check holds.
    let change: String
    /// The room whose membership the change marks.
    let room: RoomId
    /// The owner the change commits through.
    let owner: Owner

    /// A gate whose first check holds while `change` commits through `owner`, marking `room`'s membership.
    init(committing change: String, room: RoomId, owner: Owner) {
        self.change = change
        self.room = room
        self.owner = owner
    }

    /// The observation checks that reached the kind so far, the held one included.
    var checks: Int {
        state.withLock { $0.checks }
    }

    /// How the hold ended; absent while no check held or the hold goes on.
    var holdEnd: HoldEnd? {
        state.withLock { state in
            guard case .ended(let end) = state.stage else {
                return nil
            }
            return end
        }
    }

    /// Ends the hold for good: a hold under way ends now, and a check that comes later does not hold.
    func release() {
        end(.released)
    }

    /// Counts the check; the first one holds its snapshot after starting the change's commit, until a scheduling
    /// snapshot, a failed commit or `release()` ends the hold.
    func checking() throws(StoreFailure) {
        let holds = state.withLock { state -> Bool in
            state.checks += 1
            guard state.checks == 1, case .waiting = state.stage else {
                return false
            }
            state.stage = .holding
            return true
        }
        guard holds else {
            return
        }
        commitChange()
        gate.wait()
    }

    /// Ends a hold under way, recording whether this scheduling snapshot shows the change.
    func scheduled(in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        let shows = try snapshot.query(EffectQuery.count, change).first == 1
        end(.snapshot(showingChange: shows))
    }

    /// Commits the change on a task of its own; a failure ends the hold.
    private func commitChange() {
        let owner = owner
        let change = change
        let room = room
        Task.detached {
            do {
                try await owner.write { txn throws(StoreFailure) in
                    try TestEffects.record(change, room: room, in: &txn)
                }
            } catch {
                self.end(.commitFailed(String(describing: error)))
            }
        }
    }

    /// Ends the hold with `end` unless it has ended; a gate that never held ends only for `release()`.
    private func end(_ end: HoldEnd) {
        let signal = state.withLock { state -> Bool in
            switch state.stage {
            case .holding:
                state.stage = .ended(end)
                return true
            case .waiting where end == .released:
                state.stage = .ended(end)
                return false
            case .waiting, .ended:
                return false
            }
        }
        if signal {
            gate.signal()
        }
    }
}

/// How an `ObservationGate`'s hold ended.
enum HoldEnd: Sendable, Equatable {
    /// The first scheduling snapshot after the hold began ended it; whether it showed the change.
    case snapshot(showingChange: Bool)
    /// The change's commit failed with this.
    case commitFailed(String)
    /// The test released the gate.
    case released
}

/// Where an `ObservationGate` stands.
private struct ObservationGateState {
    /// The checks so far.
    var checks = 0
    /// The hold.
    var stage = HoldStage.waiting
}

/// The hold of an `ObservationGate`.
private enum HoldStage {
    /// No check has held yet.
    case waiting
    /// The first check holds its snapshot.
    case holding
    /// The hold ended (or the gate was released before any check came).
    case ended(HoldEnd)
}

/// `JoinKind`'s join under another identifier whose observation checks and scheduling snapshots reach a `CheckHook`.
struct HookedCheckJoinKind: IntentKind {
    /// `test.hookedCheckJoin`.
    static let id = IntentKindID("test.hookedCheckJoin")
    /// As `JoinKind`.
    static let profile = JoinKind.profile
    /// As `JoinKind`.
    static let initialStep = JoinKind.initialStep
    /// As `JoinKind`.
    static let userParking = JoinKind.userParking
    /// As `JoinKind`.
    static let permittedLanes = JoinKind.permittedLanes
    /// As `JoinKind`.
    static let payloadVersions = JoinKind.payloadVersions

    /// The kind whose join this one runs.
    let join: JoinKind
    /// What its checks and scheduling snapshots call.
    let hook: any CheckHook

    /// As `JoinKind`.
    func placement(of step: JoinStep) -> StepPlacement {
        join.placement(of: step)
    }

    /// As `JoinKind`.
    func lane(for payload: RoomPayload) -> Lane {
        join.lane(for: payload)
    }

    /// As `JoinKind`.
    func runLocal(_ step: JoinStep, _ payload: RoomPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<JoinStep, RoomPayload>
    {
        try join.runLocal(step, payload, in: &txn)
    }

    /// As `JoinKind`.
    func runRemote(_ step: JoinStep, _ payload: RoomPayload, trace: TraceID) async throws(RemoteFailure) -> String {
        try await join.runRemote(step, payload, trace: trace)
    }

    /// As `JoinKind`.
    func record(_ step: JoinStep, _ response: String, _ payload: RoomPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<JoinStep, RoomPayload>
    {
        try join.record(step, response, payload, in: &txn)
    }

    /// As `JoinKind`.
    func interpret(_ rejection: ErrorCode, at step: JoinStep) -> RejectionMeaning {
        join.interpret(rejection, at: step)
    }

    /// As `JoinKind`.
    func verify(_ step: JoinStep, _ payload: RoomPayload, trace: TraceID) async -> VerificationOutcome<String> {
        await join.verify(step, payload, trace: trace)
    }

    /// Calls the hook (which may hold the snapshot or fail the check), then answers as `JoinKind` from the same
    /// snapshot.
    func isObserved(_ step: JoinStep, _ payload: RoomPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        try hook.checking()
        return try join.isObserved(step, payload, in: snapshot)
    }

    /// As `JoinKind`.
    func watchedChanges(for step: JoinStep, _ payload: RoomPayload) -> ObservationWatch {
        join.watchedChanges(for: step, payload)
    }

    /// As `JoinKind`.
    func resumption(of step: JoinStep) -> Resumption<JoinStep> {
        join.resumption(of: step)
    }

    /// Calls the hook with the scheduling snapshot, then creation order.
    func startOrder(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IntentStartOrder {
        try hook.scheduled(in: snapshot)
        return .creation
    }
}
