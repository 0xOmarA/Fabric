package import FabricCore
package import FabricStore
internal import FabricWork

/// The anomaly detectors of DC 6.9, one function per anomaly, each a pure reading of what the store or one
/// application shows. Whoever runs the detecting code reports a firing detector through `RoomAnomalies`:
///
/// | Anomaly | Run by |
/// |---------|--------|
/// | `ownMembershipMismatch`, `encryptionDowngrade` | the batch applier, from the room's `RoomStateOutcome` (ingest) |
/// | `missingCreate`, `memberCountMismatch` | the per-room stage after the room's projections |
/// | `quarantined` | `QuarantineWrite` and the gap fill's merge fault |
/// | `projectionMismatch` | `ProjectionAuditJob` |
/// | `userRequested` | the "Repair room" command |
///
/// Repair's `verify` step re-runs the ones that read stored rows (`storedStateAnomaly`).
///
/// ```swift
/// if let anomaly = AnomalyDetectors.ingestAnomaly(of: outcome) { try anomalies.report(anomaly, room: room, trace: trace, in: &txn) }
/// ```
package enum AnomalyDetectors {
    /// The anomaly one room's state application shows: an own-membership contradiction or a newly observed
    /// encryption downgrade.
    package static func ingestAnomaly(of outcome: RoomStateOutcome) -> RoomAnomaly? {
        if case .mismatch = outcome.membership {
            return .ownMembershipMismatch
        }
        return outcome.encryption.downgradeObserved ? .encryptionDowngrade : nil
    }

    /// The anomaly the room's stored state shows: a joined room with full state coverage and no
    /// `m.room.create`, or an encrypted room whose encryption state went missing or invalid.
    package static func storedStateAnomaly<T: RoomStateQuerying & ~Copyable>(of room: RoomId, in store: borrowing T) throws(StoreFailure)
        -> RoomAnomaly?
    {
        guard case .interned(let nid) = try store.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: store) else {
            return nil
        }
        if case .joined = meta.ownMembership, case .full = meta.stateCoverage,
            try store.query(StateRowQuery.byKey, Parameters(nid, StateTypes.create, "")).isEmpty
        {
            return .missingCreate
        }
        if case .encrypted(_, .encryptionStateMissingOrInvalid) = try RoomEncryptionStore.encryption(of: nid, in: store) {
            return .encryptionDowngrade
        }
        return nil
    }

    /// One more batch touched the room: compares the server's joined-count hint with the local joined count
    /// while member coverage is complete, and fires `memberCountMismatch` at the third consecutive mismatch
    /// (DC 6.9). The streak is kept per room in `job_mark` under `memberCountWatch`, a durable counter that a
    /// matching batch clears.
    package static func observeMemberCount(of room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> RoomAnomaly? {
        guard case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn),
            case .complete = meta.memberCoverage, let hint = try txn.query(JoinedHintQuery.ofRoom, nid).first?.joinedCount
        else {
            return nil
        }
        let local = try txn.query(JoinedCountQuery.ofRoom, nid).first ?? 0
        let item = Array(room.rawValue.utf8)
        let previous = try txn.query(StreakQuery.ofItem, Parameters(memberCountWatch.rawValue, item)).first ?? 0
        try JobMarks.remove(job: memberCountWatch, item: item, in: &txn)
        guard hint != local else {
            return nil
        }
        let streak = previous + 1
        guard streak >= mismatchesBeforeAnomaly else {
            try JobMarks.add(job: memberCountWatch, item: item, priority: MarkPriority(streak), in: &txn)
            return nil
        }
        return .memberCountMismatch
    }

    /// The `job_mark` name of the member-count streaks.
    static let memberCountWatch = JobName("memberCountWatch")

    /// Consecutive mismatching batches that make the anomaly.
    private static let mismatchesBeforeAnomaly: Int64 = 3
}

/// The joined-count hint of one room.
private struct JoinedHint: Sendable, SQLRowDecodable {
    /// `joined_count`, when the server sent it.
    let joinedCount: Int64?

    /// Decodes `joined_count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        joinedCount = try row.optionalInt64(0)
    }
}

/// Reads a room's joined-count hint.
private enum JoinedHintQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The hint.
    typealias Row = JoinedHint

    /// The SQL.
    var sql: StaticString { "SELECT joined_count FROM server_hint WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Counts a room's joined members.
private enum JoinedCountQuery: StoreQuery {
    /// One room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The count.
    typealias Row = Int64

    /// The SQL; the `room_member_by_membership` index answers it.
    var sql: StaticString { "SELECT COUNT(*) FROM room_member WHERE room_nid = ?1 AND membership = 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Reads one room's member-count streak.
private enum StreakQuery: StoreQuery {
    /// By job and item.
    case ofItem

    /// Job name, item.
    typealias Bindings = Parameters<String, [UInt8]>
    /// The streak.
    typealias Row = Int64

    /// The SQL; a primary-key lookup.
    var sql: StaticString { "SELECT priority FROM job_mark WHERE job = ?1 AND item = ?2" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
