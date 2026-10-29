import CryptoKit
import FabricCore
import FabricE2EE
import FabricStore
import FabricSync
import Foundation
import Synchronization

/// Reads of a local engine's store that several engine suites assert on.
enum EngineStore {
    /// The stored streaming token's text, or none.
    static func position(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }
}

/// What the two stores are compared on: counts of every table the batch writes and a digest of every room's order.
struct CatchUpDigest: Sendable, Equatable {
    /// Events stored.
    let events: Int64
    /// Events placed in a timeline.
    let timelineEvents: Int64
    /// State keys.
    let stateKeys: Int64
    /// Indexed members.
    let members: Int64
    /// Users EI tracks.
    let trackedUsers: Int64
    /// Summaries.
    let summaries: Int64
    /// SHA-256 over every room's events in order.
    let order: [UInt8]
    /// The stored position.
    let position: String?

    /// The digest of `snapshot`.
    static func of(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> CatchUpDigest {
        let counts = try snapshot.query(CatchUpCounts.all, NoBindings()).first ?? CatchUpCountRow.empty
        let order = try snapshot.query(CatchUpOrder.all, NoBindings()).joined(separator: "\n")
        return CatchUpDigest(
            events: counts.events, timelineEvents: counts.timeline, stateKeys: counts.state, members: counts.members, trackedUsers: counts.tracked,
            summaries: counts.summaries, order: Array(SHA256.hash(data: Data(order.utf8))), position: try EngineStore.position(snapshot))
    }
}

/// The table counts.
struct CatchUpCountRow: Sendable, SQLRowDecodable {
    /// `event`.
    let events: Int64
    /// `timeline_item` events.
    let timeline: Int64
    /// `room_state`.
    let state: Int64
    /// `room_member`.
    let members: Int64
    /// `tracked_user`.
    let tracked: Int64
    /// `room_summary`.
    let summaries: Int64

    /// No rows.
    static let empty = CatchUpCountRow(events: 0, timeline: 0, state: 0, members: 0, tracked: 0, summaries: 0)

    /// A row from its parts.
    init(events: Int64, timeline: Int64, state: Int64, members: Int64, tracked: Int64, summaries: Int64) {
        self.events = events
        self.timeline = timeline
        self.state = state
        self.members = members
        self.tracked = tracked
        self.summaries = summaries
    }

    /// Decodes the six counts.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        events = try row.int64(0)
        timeline = try row.int64(1)
        state = try row.int64(2)
        members = try row.int64(3)
        tracked = try row.int64(4)
        summaries = try row.int64(5)
    }
}

/// The table counts query.
enum CatchUpCounts: StoreQuery {
    /// One row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The counts.
    typealias Row = CatchUpCountRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT (SELECT COUNT(*) FROM event), (SELECT COUNT(*) FROM timeline_item WHERE kind = 1), (SELECT COUNT(*) FROM room_state),
               (SELECT COUNT(*) FROM room_member), (SELECT COUNT(*) FROM tracked_user), (SELECT COUNT(*) FROM room_summary)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Every room's events in order, as `room event` lines.
enum CatchUpOrder: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One line.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id || ' ' || er.event_id FROM timeline_item AS ti JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id
        JOIN room_ref AS r ON r.room_nid = ts.room_nid JOIN event_ref AS er ON er.event_nid = ti.event_nid
        WHERE ti.kind = 1 ORDER BY r.room_id, ts.role, ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// EI's tracked users.
enum LocalTrackedCount: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM tracked_user" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A room's joined members.
enum LocalJoinedCount: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT COUNT(*) FROM room_member AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1 AND m.membership = 1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's coverage codes, `member|state`.
enum LocalCoverage: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// `member|state`.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT m.member_coverage || '|' || m.state_coverage FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Kills a catch-up after one unit: requests `terminating` when the unit's commit is reported.
final class KillAfterUnit: SyncObserver {
    /// The unit after which the engine stops.
    private let unit: Int
    /// The engine's stop.
    private let stop: SyncStopSwitch
    /// Whether the unit was reported.
    private let seen = Mutex(false)

    /// A killer of the response being applied after `unit`.
    init(unit: Int, stop: SyncStopSwitch) {
        self.unit = unit
        self.stop = stop
    }

    /// Ignored.
    func activity(_ activity: SyncActivity) {}

    /// Requests the stop when `unit` of a response with more units than that committed.
    func progressed(_ progress: SyncProgress) {
        guard case .segmentCommitted(let index, _) = progress, index == unit else {
            return
        }
        seen.withLock { $0 = true }
        stop.request(.terminating)
    }

    /// Ignored.
    func health(_ health: SyncHealth) {}

    /// Ignored.
    func freshness(_ freshness: StreamFreshness) {}

    /// Whether the kill was requested.
    var fired: Bool {
        seen.withLock { $0 }
    }
}
