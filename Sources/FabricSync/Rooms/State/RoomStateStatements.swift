internal import FabricCore
internal import FabricStore

// The statements over `room_state`, `room_member` and `event` that the state writer and the room facts run
// (DC 3.2, 3.3, 6.6). Every per-event statement is hot and reaches its row through a primary key, so a
// 2,000-event state part costs point lookups only (lint L11).

/// The commit the running write transaction will commit as.
enum PendingCommitQuery: StoreQuery {
    /// `commit_seq + 1`.
    case next

    /// No parameters.
    typealias Bindings = NoBindings
    /// The commit.
    typealias Row = CommitRow

    /// The SQL; the writer advances `commit_seq` by one when this transaction commits.
    var sql: StaticString { "SELECT commit_seq + 1 FROM store_meta WHERE id = 1" }
    /// The sync module, which reads the core counter.
    var module: SchemaModuleID { .sync }
    /// Once per room application.
    var heat: StatementHeat { .hot }
}

/// Reads the bookkeeping of one state key.
enum StateRowQuery: StoreQuery {
    /// By room, type and state key.
    case byKey

    /// Room, type and state key.
    typealias Bindings = Parameters<RoomNid, String, String>
    /// The row.
    typealias Row = StateRowRecord

    /// The SQL.
    var sql: StaticString {
        "SELECT source, written_commit, event_nid, validity FROM room_state WHERE room_nid = ? AND type = ? AND state_key = ?"
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per state event.
    var heat: StatementHeat { .hot }
}

/// Reads one state key with the bytes of the event in effect.
enum StateContentQuery: StoreQuery {
    /// By room, type and state key.
    case byKey

    /// Room, type and state key.
    typealias Bindings = Parameters<RoomNid, String, String>
    /// The row.
    typealias Row = StateContentRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT s.validity, s.event_nid, e.raw FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid
        WHERE s.room_nid = ? AND s.type = ? AND s.state_key = ?
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Per send and per room application.
    var heat: StatementHeat { .hot }
}

/// Writes one state key.
enum StateUpsert: StoreStatement {
    /// Inserts the key or replaces the event in effect.
    case upsert

    /// Room, type, state key, event, validity, source and the writing commit.
    typealias Bindings = Parameters<RoomNid, String, String, EventNid, StateContentValidity, StateSource, CommitSeq>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_state (room_nid, type, state_key, event_nid, validity, source, written_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT (room_nid, type, state_key) DO UPDATE SET event_nid = excluded.event_nid,
          validity = excluded.validity, source = excluded.source, written_commit = excluded.written_commit
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per state event.
    var heat: StatementHeat { .hot }
}

/// Re-states the validity of one key after the room version became known.
enum StateValidityUpdate: StoreStatement {
    /// By room, type and state key.
    case byKey

    /// Validity, room, type and state key.
    typealias Bindings = Parameters<StateContentValidity, RoomNid, String, String>

    /// The SQL.
    var sql: StaticString { "UPDATE room_state SET validity = ? WHERE room_nid = ? AND type = ? AND state_key = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// At most once per room application.
    var heat: StatementHeat { .hot }
}

/// Deletes the keys a complete snapshot of every type did not write, member keys and the create event aside.
enum AbsentStateDelete: StoreStatement {
    /// Keys written before the snapshot's first commit.
    case everyType

    /// Room and the snapshot's first commit.
    typealias Bindings = Parameters<RoomNid, CommitSeq>

    /// The SQL.
    var sql: StaticString {
        "DELETE FROM room_state WHERE room_nid = ?1 AND type NOT IN ('m.room.member', 'm.room.create') AND written_commit < ?2"
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per complete snapshot.
    var heat: StatementHeat { .hot }
}

/// Deletes the keys a complete snapshot of every type did not write, member keys and the create event aside, except
/// stream values newer than the snapshot's request (DC 6.5 "Stream wins per key").
enum ProtectedAbsentStateDelete: StoreStatement {
    /// Keys written before the snapshot's first commit and not by the stream after its request.
    case everyType

    /// Room, the snapshot's first commit and the commit at which its request was issued.
    typealias Bindings = Parameters<RoomNid, CommitSeq, CommitSeq>

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM room_state WHERE room_nid = ?1 AND type NOT IN ('m.room.member', 'm.room.create') AND written_commit < ?2
          AND NOT (source = 1 AND written_commit > ?3)
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per complete snapshot.
    var heat: StatementHeat { .hot }
}

/// Deletes the keys of one listed type a complete snapshot did not write.
enum AbsentTypedStateDelete: StoreStatement {
    /// Keys of the type written before the snapshot's first commit.
    case listedType

    /// Room, the snapshot's first commit and the type.
    typealias Bindings = Parameters<RoomNid, CommitSeq, String>

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_state WHERE room_nid = ?1 AND written_commit < ?2 AND type = ?3" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per listed type of a complete snapshot.
    var heat: StatementHeat { .hot }
}

/// Deletes the keys of one listed type a complete snapshot did not write, except newer stream values.
enum ProtectedAbsentTypedStateDelete: StoreStatement {
    /// Keys of the type written before the snapshot's first commit and not by the stream after its request.
    case listedType

    /// Room, the snapshot's first commit, the type and the commit at which the request was issued.
    typealias Bindings = Parameters<RoomNid, CommitSeq, String, CommitSeq>

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM room_state WHERE room_nid = ?1 AND written_commit < ?2 AND type = ?3
          AND NOT (source = 1 AND written_commit > ?4)
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per listed type of a complete snapshot.
    var heat: StatementHeat { .hot }
}

/// Reads one member's indexed membership.
enum MemberRowQuery: StoreQuery {
    /// By room and user.
    case byUser

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The membership.
    typealias Row = MembershipRow

    /// The SQL.
    var sql: StaticString { "SELECT membership FROM room_member WHERE room_nid = ? AND user_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per member event.
    var heat: StatementHeat { .hot }
}

/// Writes one member's decoded index row.
enum MemberUpsert: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Room, user, user ID, membership, display name, avatar and folded name.
    typealias Bindings = Parameters<RoomNid, UserNid, String, Membership, String?, String?, String?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_member (room_nid, user_nid, user_id, membership, display_name, avatar_mxc, name_fold)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET membership = excluded.membership,
          display_name = excluded.display_name, avatar_mxc = excluded.avatar_mxc, name_fold = excluded.name_fold
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per member event.
    var heat: StatementHeat { .hot }
}

/// Removes one member's index row when its event reads as absent.
enum MemberDelete: StoreStatement {
    /// By room and user.
    case byUser

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_member WHERE room_nid = ? AND user_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per invalid member event.
    var heat: StatementHeat { .hot }
}

/// Records a state event in `event` unless it is already known (events delivered twice are upserts by event
/// ID, DC 6.10; the first arrival is kept). A state block does not enter the timeline, so a new row is
/// `TimelineEntry.stateOnly` and a known one keeps its entry.
enum StateEventInsert: StoreStatement {
    /// The insert.
    case insertIfAbsent

    /// Event, room, sender, type, state key, timestamp, decode outcome, raw bytes, their size, arrival code and
    /// the writing commit.
    typealias Bindings = Parameters<EventNid, RoomNid, UserNid, String, String, Int64, DecodeOutcome, [UInt8], Int64, Int64, CommitSeq>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 1, NULL, ?8, ?9, ?10, ?11, 1)
        ON CONFLICT (event_nid) DO NOTHING
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per state event.
    var heat: StatementHeat { .hot }
}

/// Moves a room's joined plus invited count by one member (`room_member_count`, DC 10.2).
enum MemberCountMove: StoreStatement {
    /// One more member: creates the room's row at one, or adds one.
    case increment
    /// One member fewer: the room's row exists, because the member was counted when it joined or was invited.
    case decrement

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .increment:
            """
            INSERT INTO room_member_count (room_nid, present) VALUES (?1, 1)
            ON CONFLICT (room_nid) DO UPDATE SET present = present + 1
            """
        case .decrement:
            "UPDATE room_member_count SET present = present - 1 WHERE room_nid = ?1"
        }
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per member event that changes the count.
    var heat: StatementHeat { .hot }
}

/// Reads a room's member index with the members' IDs.
enum RoomMembersQuery: StoreQuery {
    /// Every row of the room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// One member.
    typealias Row = MemberRecord

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.user_id, m.membership FROM room_member AS m JOIN user_ref AS r ON r.user_nid = m.user_nid
        WHERE m.room_nid = ? ORDER BY m.user_nid
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}

/// The joined and invited members a room's member index holds.
struct MemberCounts: Sendable, Equatable, SQLRowDecodable {
    /// Members with membership `join`.
    let joined: Int64
    /// Members with membership `invite`.
    let invited: Int64

    /// Counts from their parts.
    init(joined: Int64, invited: Int64) {
        self.joined = joined
        self.invited = invited
    }

    /// Decodes `joined, invited`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        joined = try row.int64(0)
        invited = try row.int64(1)
    }
}

/// Counts a room's joined and invited members (the `room_member_by_membership` index).
enum MemberCountsQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The counts.
    typealias Row = MemberCounts

    /// The SQL.
    var sql: StaticString {
        """
        SELECT
          (SELECT count(*) FROM room_member WHERE room_nid = ?1 AND membership = 1),
          (SELECT count(*) FROM room_member WHERE room_nid = ?1 AND membership = 2)
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
}
