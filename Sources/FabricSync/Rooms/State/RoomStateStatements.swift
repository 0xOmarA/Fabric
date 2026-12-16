internal import FabricCore
internal import FabricStore

// The statements over `room_state`, `room_member` and `event` that the state writer and the room facts run
// (DC 3.2, 3.3, 6.6). Every per-event statement is hot and reaches its row through a primary key, so a
// 2,000-event state part costs point lookups only (lint L11).

/// Current room state, state events and membership.
enum RoomStateSQL {
    /// The commit the running write transaction will commit as.
    /// The sync module, which reads the core counter.
    /// Once per room application.
    /// `commit_seq + 1`.
    /// The writer advances `commit_seq` by one when this transaction commits.
    static let nextPendingCommit: some HotQuery<NoBindings, CommitRow> = SyncModule.hotQuery("SELECT commit_seq + 1 FROM store_meta WHERE id = 1")

    /// Reads the bookkeeping of one state key.
    /// Once per state event.
    /// Room, type and state key.
    static let rowByKey: some HotQuery<Parameters<RoomNid, String, String>, StateRowRecord> = SyncModule.hotQuery(
        "SELECT source, written_commit, event_nid, validity FROM room_state WHERE room_nid = ? AND type = ? AND state_key = ?"
    )

    /// Reads one state key with the bytes of the event in effect.
    /// Per send and per room application.
    /// Room, type and state key.
    static let contentByKey: some HotQuery<Parameters<RoomNid, String, String>, StateContentRow> = SyncModule.hotQuery(
        """
        SELECT s.validity, s.event_nid, e.raw FROM room_state AS s JOIN event AS e ON e.event_nid = s.event_nid
        WHERE s.room_nid = ? AND s.type = ? AND s.state_key = ?
        """
    )

    /// Writes one state key.
    /// Once per state event.
    /// Inserts the key or replaces the event in effect.
    /// Room, type, state key, event, validity, source and the writing commit.
    static let upsert: some HotStatement<
        Parameters<RoomNid, String, String, EventNid, StateContentValidity, StateSource, CommitSeq>
    > = SyncModule.hotStatement(
        """
        INSERT INTO room_state (room_nid, type, state_key, event_nid, validity, source, written_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT (room_nid, type, state_key) DO UPDATE SET event_nid = excluded.event_nid,
          validity = excluded.validity, source = excluded.source, written_commit = excluded.written_commit
        """
    )

    /// Re-states the validity of one key after the room version became known.
    /// At most once per room application.
    /// By room, type and state key.
    /// Validity, room, type and state key.
    static let updateValidity: some HotStatement<Parameters<StateContentValidity, RoomNid, String, String>> = SyncModule.hotStatement(
        "UPDATE room_state SET validity = ? WHERE room_nid = ? AND type = ? AND state_key = ?"
    )

    /// Deletes the keys a complete snapshot of every type did not write, member keys and the create event aside.
    /// Once per complete snapshot.
    /// Keys written before the snapshot's first commit.
    /// Room and the snapshot's first commit.
    static let deleteAbsent: some HotStatement<Parameters<RoomNid, CommitSeq>> = SyncModule.hotStatement(
        "DELETE FROM room_state WHERE room_nid = ?1 AND type NOT IN ('m.room.member', 'm.room.create') AND written_commit < ?2"
    )

    /// Deletes the keys a complete snapshot of every type did not write, member keys and the create event aside, except
    /// stream values newer than the snapshot's request (DC 6.5 "Stream wins per key").
    /// Once per complete snapshot.
    /// Keys written before the snapshot's first commit and not by the stream after its request.
    /// Room, the snapshot's first commit and the commit at which its request was issued.
    static let deleteProtectedAbsent: some HotStatement<Parameters<RoomNid, CommitSeq, CommitSeq>> = SyncModule.hotStatement(
        """
        DELETE FROM room_state WHERE room_nid = ?1 AND type NOT IN ('m.room.member', 'm.room.create') AND written_commit < ?2
          AND NOT (source = 1 AND written_commit > ?3)
        """
    )

    /// Deletes the keys of one listed type a complete snapshot did not write.
    /// Once per listed type of a complete snapshot.
    /// Keys of the type written before the snapshot's first commit.
    /// Room, the snapshot's first commit and the type.
    static let deleteAbsentByType: some HotStatement<Parameters<RoomNid, CommitSeq, String>> = SyncModule.hotStatement(
        "DELETE FROM room_state WHERE room_nid = ?1 AND written_commit < ?2 AND type = ?3"
    )

    /// Deletes the keys of one listed type a complete snapshot did not write, except newer stream values.
    /// Once per listed type of a complete snapshot.
    /// Keys of the type written before the snapshot's first commit and not by the stream after its request.
    /// Room, the snapshot's first commit, the type and the commit at which the request was issued.
    static let deleteProtectedAbsentByType: some HotStatement<Parameters<RoomNid, CommitSeq, String, CommitSeq>> = SyncModule.hotStatement(
        """
        DELETE FROM room_state WHERE room_nid = ?1 AND written_commit < ?2 AND type = ?3
          AND NOT (source = 1 AND written_commit > ?4)
        """
    )

    /// Reads one member's indexed membership.
    /// Once per member event.
    /// Room and user.
    static let memberByUser: some HotQuery<Parameters<RoomNid, UserNid>, MembershipRow> = SyncModule.hotQuery(
        "SELECT membership FROM room_member WHERE room_nid = ? AND user_nid = ?"
    )

    /// Writes one member's decoded index row.
    /// Once per member event.
    /// Inserts or replaces the row.
    /// Room, user, user ID, membership, display name, avatar and folded name.
    static let upsertMember: some HotStatement<
        Parameters<RoomNid, UserNid, String, Membership, String?, String?, String?>
    > = SyncModule.hotStatement(
        """
        INSERT INTO room_member (room_nid, user_nid, user_id, membership, display_name, avatar_mxc, name_fold)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
        ON CONFLICT (room_nid, user_nid) DO UPDATE SET membership = excluded.membership,
          display_name = excluded.display_name, avatar_mxc = excluded.avatar_mxc, name_fold = excluded.name_fold
        """
    )

    /// Removes one member's index row when its event reads as absent.
    /// Once per invalid member event.
    /// Room and user.
    static let deleteMember: some HotStatement<Parameters<RoomNid, UserNid>> = SyncModule.hotStatement(
        "DELETE FROM room_member WHERE room_nid = ? AND user_nid = ?"
    )

    /// Records a state event in `event` unless it is already known (events delivered twice are upserts by event
    /// ID, DC 6.10; the first arrival is kept). A state block does not enter the timeline, so a new row is
    /// `TimelineEntry.stateOnly` and a known one keeps its entry.
    /// Once per state event.
    /// Event, room, sender, type, state key, timestamp, decode outcome, raw bytes, their size, arrival code and
    /// the writing commit.
    static let insertEventIfAbsent: some HotStatement<Parameters<
        EventNid, RoomNid, UserNid, String, String, Int64, DecodeOutcome, [UInt8], Int64, Int64, CommitSeq
    >> = SyncModule.hotStatement(
        """
        INSERT INTO event (event_nid, room_nid, sender_nid, type, state_key, origin_ts, decode, redaction, redacted_by,
                           raw, raw_size, first_arrival, first_commit, timeline_entry)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 1, NULL, ?8, ?9, ?10, ?11, 1)
        ON CONFLICT (event_nid) DO NOTHING
        """
    )

    /// Reads a room's member index with the members' IDs.
    /// Binds the room.
    static let roomMembers: some StoreQuery<Parameters<RoomNid>, MemberRecord> = SyncModule.query(
        """
        SELECT r.user_id, m.membership FROM room_member AS m JOIN user_ref AS r ON r.user_nid = m.user_nid
        WHERE m.room_nid = ? ORDER BY m.user_nid
        """
    )

    /// Counts a room's joined and invited members (the `room_member_by_membership` index).
    /// Binds the room.
    static let memberCounts: some StoreQuery<Parameters<RoomNid>, MemberCounts> = SyncModule.query(
        """
        SELECT
          (SELECT count(*) FROM room_member WHERE room_nid = ?1 AND membership = 1),
          (SELECT count(*) FROM room_member WHERE room_nid = ?1 AND membership = 2)
        """
    )
}

/// Moves a room's joined plus invited count by one member (`room_member_count`, DC 10.2).
/// Once per member event that changes the count.
enum MemberCountMove: SyncStatement, HotStatement {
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
