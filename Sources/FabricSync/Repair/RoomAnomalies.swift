package import FabricCore
package import FabricStore
package import FabricWork

/// Records a detected room anomaly and asks for the room's repair (DC 6.9 "Health and repair"): the room's
/// `room_health` becomes `degraded(reason)` and `sync.repairRoom` is enqueued with the idempotency key
/// `repair:<room>`, unique among live intents, so a room that faults on every batch has one repair queued
/// while a failed repair never blocks the next one (backbone 4.2).
///
/// Automatic repair stops for a room whose last two consecutive repairs ended with the same anomaly still
/// present: the room stays visibly degraded with the manual action offered (`userRequested` always queues),
/// so a fault no snapshot can cure never loops.
///
/// ```swift
/// let anomalies = RoomAnomalies(kinds: registry)
/// try anomalies.report(.encryptionDowngrade, room: room, trace: trace, in: &txn)
/// ```
package struct RoomAnomalies: Sendable {
    /// Creates the repair intents.
    private let creator: IntentCreator

    /// A reporter whose repairs are created through `kinds`, where `RepairRoomKind` is registered.
    package init(kinds: IntentKindRegistry) {
        creator = IntentCreator(kinds: kinds)
    }

    /// Records `anomaly` for `room` and queues its repair unless one is running or automatic repair stopped.
    @discardableResult
    package func report(_ anomaly: RoomAnomaly, room: RoomId, trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> AnomalyOutcome
    {
        switch try RoomHealthStore.health(of: room, in: txn) {
        case .repairing:
            return .repairRunning
        case .degraded(let record) where record.reason == anomaly && record.repairs >= Self.repairsBeforeStopping && anomaly != .userRequested:
            return .automaticRepairStopped
        case .degraded(let record):
            try RoomHealthStore.markDegraded(room, reason: anomaly, repairs: record.reason == anomaly ? record.repairs : 0, in: &txn)
        case .healthy:
            try RoomHealthStore.markDegraded(room, reason: anomaly, repairs: 0, in: &txn)
        }
        return .repairQueued(try enqueueRepair(of: room, reason: anomaly, id: .random(), source: .internalWork, trace: trace, in: &txn))
    }

    /// Records `anomaly` only for a healthy room: the gap fill's deterministic merge fault, which a degraded
    /// room already shows (DC 7.4).
    @discardableResult
    package func reportUnlessDegraded(_ anomaly: RoomAnomaly, room: RoomId, trace: TraceID, in txn: inout WriteTransaction)
        throws(StoreFailure) -> AnomalyOutcome
    {
        guard case .healthy = try RoomHealthStore.health(of: room, in: txn) else {
            return .alreadyDegraded
        }
        return try report(anomaly, room: room, trace: trace, in: &txn)
    }

    /// Queues `sync.repairRoom` for `room` as intent `id`; returns the live repair when one already holds the
    /// room's key.
    package func enqueueRepair(
        of room: RoomId, reason: RoomAnomaly, id: IntentID, source: IntentSource, trace: TraceID, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> IntentID {
        let new = NewIntent<RepairRoomKind>(
            id: id, payload: RepairRoomPayload(intent: id, room: room, reason: reason), key: RepairRoomKind.key(for: room), source: source,
            dependencies: [], trace: trace)
        switch try creator.insert(new, in: &txn) {
        case .inserted(let intent), .alreadyPresent(let intent), .alreadyLive(let intent): return intent
        }
    }

    /// Consecutive repairs that ended with the same anomaly after which automatic repair stops: `report` queues no
    /// repair for that anomaly, and a repair's `verify` ends the intent instead of running its second pass.
    static let repairsBeforeStopping: Int64 = 2
}

/// What reporting an anomaly did.
package enum AnomalyOutcome: Sendable, Equatable {
    /// The room is degraded and this repair is queued (new, or the live one holding the room's key).
    case repairQueued(IntentID)
    /// A repair is running; its `verify` judges the room again (`RepairRoomKind`): when an anomaly remains after the
    /// intent's first pass and the count of consecutive repairs that ended with that anomaly, this one included, is
    /// still below `RoomAnomalies.repairsBeforeStopping`, a second pass from `capture` follows, which replays a
    /// quarantine reported while the repair ran; the second pass ends the intent whatever it finds.
    case repairRunning
    /// Two consecutive repairs ended with this anomaly: the room stays degraded and waits for the user.
    case automaticRepairStopped
    /// The room was already degraded; nothing was recorded.
    case alreadyDegraded
}
