package import FabricCore
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// The production digest audit (DC 4.1, 5.5 `projectionAudit`; attack R1-P6): app only, when the app has
/// been idle for 5 minutes, one room per hour, cycling through the rooms in `room_nid` order.
///
/// A chunk computes every projection's digest of the room from primary data and the digest of its stored
/// rows on a reader, off the writer (`ProjectionAudit`), so a matching room writes nothing but the cursor. A
/// mismatch is a Fabric bug: it is logged at `fault`, and the room becomes `degraded(projectionMismatch)` with
/// its repair queued, whose `rebuild` step recomputes the room in chunks with the `room_epoch` check
/// (`RoomAnomalies`, `RepairRoomKind`). The agent never runs it.
///
/// ```swift
/// let pacing = IdleAuditPacing(idle: inputIdle, time: time)
/// try jobs.register(ProjectionAuditJob(audit: ProjectionAudit(registry: registry, readers: readers), anomalies: anomalies, pacing: pacing))
/// ```
package struct ProjectionAuditJob: DeferredJob {
    /// `projectionAudit`.
    package static let name = JobName.projectionAudit
    /// The app only.
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 6.
    package static let priority = JobPriority.idle

    /// The digest comparison.
    private let audit: ProjectionAudit
    /// Records a mismatch and queues the repair.
    private let anomalies: RoomAnomalies
    /// When a room may be audited.
    private let pacing: any AuditPacing

    /// A job auditing through `audit`, paced by `pacing`.
    package init(audit: ProjectionAudit, anomalies: RoomAnomalies, pacing: any AuditPacing) {
        self.audit = audit
        self.anomalies = anomalies
        self.pacing = pacing
    }

    /// The next room after the cursor (wrapping to the first), when the pacing admits an audit now.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<AuditPlan> {
        guard case .admitted = pacing.admission() else {
            return .drained
        }
        let cursor = try snapshot.query(AuditCursorQuery.current, Parameters(Self.name.rawValue, Self.cursorItem)).first ?? 0
        let following = try snapshot.query(AuditRoomQuery.after, cursor).first
        let first = try snapshot.query(AuditRoomQuery.after, 0).first
        guard let next = following ?? first else {
            return .drained
        }
        let nid: RoomNid
        do {
            nid = try RoomNid(next)
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "room_meta.room_nid", defect: .outOfRange))
        }
        guard case .interned(let room) = try snapshot.identifier(of: nid) else {
            return .drained
        }
        return .chunk(AuditPlan(room: room, nid: nid))
    }

    /// Compares the room's digests on a reader.
    package func compute(_ plan: AuditPlan) async throws(JobFailure) -> AuditResult {
        do {
            let report = try await audit.audit([.room(plan.room)])
            return AuditResult(plan: plan, mismatches: report.mismatches.map(\.projection))
        } catch {
            throw .classified(error.failureClass(under: .salvageReadOnly))
        }
    }

    /// Moves the cursor past the room; a mismatch degrades the room and queues its repair.
    package func commit(_ output: AuditResult, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        try txn.execute(
            AuditCursorWrite.upsert, Parameters(Self.name.rawValue, Self.cursorItem, output.plan.nid.value), effect: .bookkeeping)
        pacing.audited()
        guard !output.mismatches.isEmpty else {
            return .progressed(processed: 1)
        }
        for projection in output.mismatches {
            Log.store.fault("projection \(projection.rawValue, privacy: .public) of an audited room differs from its rebuild")
        }
        try anomalies.report(.projectionMismatch, room: output.plan.room, trace: .random(), in: &txn)
        return .progressed(processed: 1)
    }

    /// The `job_mark` item that holds the cursor (its priority is the last audited `room_nid`).
    private static let cursorItem: [UInt8] = Array("cursor".utf8)
}

/// The room one audit chunk compares.
package struct AuditPlan: Sendable, Equatable {
    /// The room.
    package let room: RoomId
    /// Its integer, the cursor's next value.
    package let nid: RoomNid
}

/// What the comparison found.
package struct AuditResult: Sendable, Equatable {
    /// The audited room.
    package let plan: AuditPlan
    /// The projections whose stored rows differ from their rebuild.
    package let mismatches: [ProjectionName]
}

/// When the production audit may audit a room (DC 4.1): supplied by the app's runtime, which knows the user's
/// input idleness.
package protocol AuditPacing: Sendable {
    /// Whether a room may be audited now.
    func admission() -> AuditAdmission
    /// Records that a room was audited.
    func audited()
}

/// Whether the audit may run now.
package enum AuditAdmission: Sendable, Equatable {
    /// Audit one room.
    case admitted
    /// Not now: the user is active, or the last room was audited less than the interval ago.
    case notNow
}

/// The pacing of DC 4.1: the app idle for 5 minutes, and an hour since the last audited room, on the injected
/// continuous clock (backbone 3.7, never the wall clock and never the system clock behind the process's clock), so a
/// host's or a test's clock decides when the hour has passed.
package final class IdleAuditPacing: AuditPacing {
    /// The user's input idleness.
    private let idle: any InputIdleSource
    /// The process's clocks, whose continuous clock measures the interval.
    private let time: TimeSource
    /// The time between two audited rooms.
    private let interval: Duration
    /// The idleness an audit needs.
    private let idleThreshold: Duration
    /// The instant of the last audited room in this process.
    private let last = Mutex<ContinuousClock.Instant?>(nil)

    /// A pacing over `idle` on the continuous clock of `time`, with DC 4.1's 5 minutes and one hour unless given.
    package init(
        idle: any InputIdleSource, time: TimeSource, interval: Duration = .seconds(3_600), idleThreshold: Duration = .seconds(300)
    ) {
        self.idle = idle
        self.time = time
        self.interval = interval
        self.idleThreshold = idleThreshold
    }

    /// Admitted when idle long enough and the interval has passed since the last audit.
    package func admission() -> AuditAdmission {
        guard idle.idleNow() >= idleThreshold else {
            return .notNow
        }
        let current = time.continuousNow
        let passed = last.withLock { last in last.map { $0.duration(to: current) >= interval } ?? true }
        return passed ? .admitted : .notNow
    }

    /// Remembers the audit's instant.
    package func audited() {
        let current = time.continuousNow
        last.withLock { $0 = current }
    }
}

/// Reads the audit cursor.
private enum AuditCursorQuery: StoreQuery {
    /// The current cursor.
    case current

    /// Job name, item.
    typealias Bindings = Parameters<String, [UInt8]>
    /// The last audited room integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT priority FROM job_mark WHERE job = ?1 AND item = ?2" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Writes the audit cursor.
private enum AuditCursorWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// Job name, item, cursor.
    typealias Bindings = Parameters<String, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO job_mark (job, item, priority) VALUES (?1, ?2, ?3) ON CONFLICT (job, item) DO UPDATE SET priority = excluded.priority"
    }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Finds the next room to audit.
private enum AuditRoomQuery: StoreQuery {
    /// The first room after an integer.
    case after

    /// The cursor.
    typealias Bindings = Int64
    /// The room integer.
    typealias Row = Int64

    /// The SQL; the primary key answers it.
    var sql: StaticString { "SELECT room_nid FROM room_meta WHERE room_nid > ?1 ORDER BY room_nid LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
