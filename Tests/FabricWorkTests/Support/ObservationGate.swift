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

/// The observation checks and scheduling snapshots of a `HookedCheckJoinKind` as a test scripts them: it counts the
/// checks, gives each of the first ones its scripted outcome (a storage failure the check throws, or `nil` for a check
/// that reads), and fails the next scheduling snapshot once with a failure the test arms (backbone 5.2: storage
/// trouble of a check, or of the engine's own scheduling read).
final class CheckScript: CheckHook {
    /// The checks so far, the scripted outcomes left and the armed scheduling failure.
    private let state: Mutex<CheckScriptState>

    /// A script whose first checks meet `outcomes` in order; the checks after them read.
    init(checks outcomes: [StoreFailure?] = []) {
        state = Mutex(CheckScriptState(outcomes: outcomes))
    }

    /// The observation checks that reached the kind so far.
    var checks: Int {
        state.withLock { $0.checks }
    }

    /// The scheduling snapshots the script failed so far.
    var schedulingFailures: Int {
        state.withLock { $0.schedulingFailures }
    }

    /// Fails the next scheduling snapshot of the engine with `failure`.
    func failNextScheduling(with failure: StoreFailure) {
        state.withLock { $0.armed = failure }
    }

    /// Counts the check and throws its scripted failure, if it has one.
    func checking() throws(StoreFailure) {
        let failure = state.withLock { state -> StoreFailure? in
            state.checks += 1
            return state.outcomes.isEmpty ? nil : state.outcomes.removeFirst()
        }
        if let failure {
            throw failure
        }
    }

    /// Throws the armed failure, once.
    func scheduled(in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        let failure = state.withLock { state -> StoreFailure? in
            defer { state.armed = nil }
            if state.armed != nil {
                state.schedulingFailures += 1
            }
            return state.armed
        }
        if let failure {
            throw failure
        }
    }
}

/// Where a `CheckScript` stands.
private struct CheckScriptState {
    /// The outcomes of the next checks.
    var outcomes: [StoreFailure?]
    /// The checks so far.
    var checks = 0
    /// The failure of the next scheduling snapshot.
    var armed: StoreFailure?
    /// The scheduling snapshots failed so far.
    var schedulingFailures = 0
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
/// Once the change has committed, the held check counts as parked in the engine's `activity` (backbone 3.7): the
/// commit has already made the engine's commit subscription busy, so the activity is quiescent only when nothing but
/// the held check is left to run, which means no scheduling snapshot is coming. The gate then ends the hold as
/// `engineIdle`, so an engine that never reads the store after the commit fails its test at once instead of holding
/// the check, and the test's run to quiescence, until the runner's watchdog. The activity must be a tracked one (a
/// `ManualTimeSource`'s): an untracked activity is quiescent at once.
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
    /// The tracked activity the engine runs in, whose quiescence with the check held ends the hold.
    let activity: Activity

    /// A gate whose first check holds while `change` commits through `owner`, marking `room`'s membership, in an engine
    /// whose tasks `activity` tracks.
    init(committing change: String, room: RoomId, owner: Owner, activity: Activity) {
        self.change = change
        self.room = room
        self.owner = owner
        self.activity = activity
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

    /// Counts the check; the first one holds its snapshot while the change commits and after, parked in the activity
    /// once the commit is in, until a scheduling snapshot, a failed commit, the engine going idle or `release()` ends
    /// the hold.
    func checking() throws(StoreFailure) {
        let holds = state.withLock { state -> Bool in
            state.checks += 1
            guard state.checks == 1, case .waiting = state.stage else {
                return false
            }
            state.stage = .committing
            return true
        }
        guard holds else {
            return
        }
        commitChange()
        let parked = state.withLock { state -> Bool in
            guard case .committing = state.stage else {
                return false
            }
            let token = ParkToken.current
            state.stage = .holding(token)
            token?.park()
            return true
        }
        if parked {
            endWhenIdle()
        }
        gate.wait()
    }

    /// Ends a hold under way, recording whether this scheduling snapshot shows the change.
    func scheduled(in snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        let shows = try snapshot.query(TestEffectSQL.count, change).first == 1
        end(.snapshot(showingChange: shows))
    }

    /// Commits the change on a task of its own and returns once it committed, when the feed has handed it to the
    /// engine's commit subscription, or failed, which ends the hold. The held check stays busy meanwhile, so the
    /// activity is never quiescent between the hold and the commit.
    private func commitChange() {
        let owner = owner
        let change = change
        let room = room
        let committed = DispatchSemaphore(value: 0)
        Task.detached {
            defer { committed.signal() }
            do {
                try await owner.write { txn throws(StoreFailure) in
                    try TestEffects.record(change, room: room, in: &txn)
                }
            } catch {
                self.end(.commitFailed(String(describing: error)))
            }
        }
        committed.wait()
    }

    /// Ends the hold as `engineIdle` when the activity is next quiescent with the check parked: nothing else is left to
    /// run, so no scheduling snapshot will end it. A hold that ended first is left as it ended.
    private func endWhenIdle() {
        let activity = activity
        Task.detached {
            await activity.quiescent()
            self.end(.engineIdle)
        }
    }

    /// Ends the hold with `end` unless it has ended, counting a parked check busy again before it resumes; a gate that
    /// never held ends only for `release()`.
    private func end(_ end: HoldEnd) {
        let signal = state.withLock { state -> Bool in
            switch state.stage {
            case .committing:
                state.stage = .ended(end)
                return true
            case .holding(let token):
                state.stage = .ended(end)
                token?.unpark()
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
    /// The activity went quiescent with the check held: no scheduling snapshot came after the change committed.
    case engineIdle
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
    /// The first check holds its snapshot while the change commits.
    case committing
    /// The first check holds its snapshot after the commit, parked with this token (absent on an untracked task).
    case holding(ParkToken?)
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
