import FabricCore
import FabricE2EE
import FabricJSON
import FabricStore
import FabricSync

/// Reads of Alice's store that the engine tests assert on.
enum EngineProbes {
    /// The stored token, when the stream has one.
    static func token(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SyncToken? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token
    }

    /// The stored continuity epoch, when a row exists.
    static func epoch(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        guard case .stored(let record) = try snapshot.streamPosition() else {
            return nil
        }
        return record.continuityEpoch
    }

    /// Whether the store is initialized and streaming.
    static func streaming(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        let initialized = try snapshot.storeMeta().lifecycle == .initialized
        let token = try token(snapshot)
        return initialized && token != nil
    }

    /// Whether `event` is placed in `room`'s main sequence.
    static func placed(_ event: EventId, in room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try snapshot.query(PlacedEventProbe.inMain, Parameters(event.rawValue, room.rawValue)).first != nil
    }

    /// The decrypted body of `event`, when EI stored a decryption of it.
    static func decryptedBody(_ event: EventId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .interned(let reference) = try snapshot.lookup(event),
            case .decrypted(let decrypted) = try DecryptedPayloadReader().read(reference.nid, in: snapshot),
            let contents = try? decrypted.payload.contents()
        else {
            return nil
        }
        return try? contents.content.document().root.decode(String.self, at: "body")
    }

    /// The room's member coverage and state coverage codes, `member|state`.
    static func coverage(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        try snapshot.query(CoverageProbe.ofRoom, room.rawValue).first
    }

    /// The room's own membership code.
    static func ownMembership(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(OwnMembershipProbe.ofRoom, room.rawValue).first
    }

    /// The number of `room_member` rows of a room with membership `join`.
    static func joinedMembers(of room: RoomId, _ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        try snapshot.query(JoinedMemberProbe.ofRoom, room.rawValue).first ?? 0
    }

    /// The users EI tracks.
    static func trackedUsers(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64 {
        try snapshot.query(TrackedUsersProbe.count, NoBindings()).first ?? 0
    }

    /// The bootstrap plan rows by state code.
    static func planStates(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [Int64] {
        try snapshot.query(PlanStateProbe.all, NoBindings())
    }
}

/// Whether an event is in a room's main sequence.
private enum PlacedEventProbe: StoreQuery {
    /// By event ID and room ID.
    case inMain

    /// The event ID and the room ID.
    typealias Bindings = Parameters<String, String>
    /// A match.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT ti.event_nid FROM timeline_item AS ti
        JOIN timeline_sequence AS ts ON ts.sequence_id = ti.sequence_id AND ts.role = 1
        JOIN event_ref AS er ON er.event_nid = ti.event_nid
        JOIN room_ref AS r ON r.room_nid = ts.room_nid
        WHERE er.event_id = ?1 AND r.room_id = ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's coverage codes.
private enum CoverageProbe: StoreQuery {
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

/// A room's own membership code.
private enum OwnMembershipProbe: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A room's joined members.
private enum JoinedMemberProbe: StoreQuery {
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

/// EI's tracked users.
private enum TrackedUsersProbe: StoreQuery {
    /// Every row.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT COUNT(*) FROM tracked_user" }
    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The bootstrap plan's states.
private enum PlanStateProbe: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One state code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM bootstrap_plan ORDER BY priority" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
