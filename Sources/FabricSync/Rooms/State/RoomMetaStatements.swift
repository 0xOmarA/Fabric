internal import FabricCore
internal import FabricStore

// The statements over `room_meta`, `room_encryption`, `room_invite` and `invite_dismissal` (DC 3.2, 9.1,
// 9.2, 9.4). The membership machine updates only the columns it owns; `bootstrap` and `live_gap_seq` belong
// to the bootstrap job and the timeline merge and are written here only when a row is first created.

/// Reads a room's metadata.
enum RoomMetaQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The row.
    typealias Row = RoomMetaRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage, state_stale_reason,
               state_coverage_commit, member_coverage, member_coverage_commit, member_partial_reason
        FROM room_meta WHERE room_nid = ?
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per room application and per fact read.
    var heat: StatementHeat { .hot }
}

/// Creates a room's metadata row with a sealed live end, no bootstrap and no live-end gaps yet.
enum RoomMetaInsert: StoreStatement {
    /// The insert.
    case insert

    /// Room, own membership, both epochs, the state coverage triple, the member coverage triple and the stream
    /// commit.
    typealias Bindings = Parameters<
        RoomNid, OwnMembership, Int64, Int64, StateCoverage, StaleReason?, CommitSeq, MemberCoverage, CommitSeq, Int64?, CommitSeq
    >

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_meta (room_nid, own_membership, membership_epoch, room_epoch, live_state, live_epoch, state_coverage,
                               state_stale_reason, state_coverage_commit, member_coverage, member_coverage_commit,
                               member_partial_reason, bootstrap, last_stream_commit, live_gap_seq)
        VALUES (?1, ?2, ?3, ?4, 1, NULL, ?5, ?6, ?7, ?8, ?9, ?10, 1, ?11, 0)
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per room seen for the first time.
    var heat: StatementHeat { .hot }
}

/// Writes a room's own membership and epochs.
enum RoomMembershipUpdate: StoreStatement {
    /// By room.
    case byRoom

    /// Own membership, both epochs and the room.
    typealias Bindings = Parameters<OwnMembership, Int64, Int64, RoomNid>

    /// The SQL.
    var sql: StaticString {
        "UPDATE room_meta SET own_membership = ?, membership_epoch = ?, room_epoch = ? WHERE room_nid = ?"
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per membership transition.
    var heat: StatementHeat { .hot }
}

/// Seals a room's live end, so the next batch is appended after a gap (DC 6.8, 9.1).
enum RoomSealUpdate: StoreStatement {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>

    /// The SQL.
    var sql: StaticString { "UPDATE room_meta SET live_state = 1, live_epoch = NULL WHERE room_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per join or leave.
    var heat: StatementHeat { .hot }
}

/// Writes a room's state coverage.
enum StateCoverageUpdate: StoreStatement {
    /// By room.
    case byRoom

    /// Coverage, stale reason, establishing commit and the room.
    typealias Bindings = Parameters<StateCoverage, StaleReason?, CommitSeq, RoomNid>

    /// The SQL.
    var sql: StaticString {
        "UPDATE room_meta SET state_coverage = ?, state_stale_reason = ?, state_coverage_commit = ? WHERE room_nid = ?"
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per coverage change.
    var heat: StatementHeat { .hot }
}

/// Writes a room's member coverage.
enum MemberCoverageUpdate: StoreStatement {
    /// By room.
    case byRoom

    /// Coverage, establishing commit, partial reason code and the room.
    typealias Bindings = Parameters<MemberCoverage, CommitSeq, Int64?, RoomNid>

    /// The SQL.
    var sql: StaticString {
        "UPDATE room_meta SET member_coverage = ?, member_coverage_commit = ?, member_partial_reason = ? WHERE room_nid = ?"
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per coverage change.
    var heat: StatementHeat { .hot }
}

/// Records that the sync stream touched a room (the starvation check of DC 3.2).
enum StreamTouchUpdate: StoreStatement {
    /// By room.
    case byRoom

    /// The commit and the room.
    typealias Bindings = Parameters<CommitSeq, RoomNid>

    /// The SQL.
    var sql: StaticString { "UPDATE room_meta SET last_stream_commit = ? WHERE room_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per room of a sync segment.
    var heat: StatementHeat { .hot }
}

/// Reads a room's encryption row.
enum EncryptionRowQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The row.
    typealias Row = EncryptionRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT state, confirmed_by, confirmed_commit, algorithm, settings_event_nid, downgrade, rotation_period_ms,
          rotation_period_msgs
        FROM room_encryption WHERE room_nid = ?
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Per send and per encryption observation.
    var heat: StatementHeat { .hot }
}

/// Writes a room's encryption row.
enum EncryptionUpsert: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Room, state, evidence, commit, algorithm, settings event, downgrade and the two declared rotation limits.
    typealias Bindings = Parameters<
        RoomNid, RoomEncryptionState, EncryptionEvidence, CommitSeq, String?, EventNid?, DowngradeObservation, Int64?, Int64?
    >

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_encryption (room_nid, state, confirmed_by, confirmed_commit, algorithm, settings_event_nid, downgrade,
          rotation_period_ms, rotation_period_msgs)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9)
        ON CONFLICT (room_nid) DO UPDATE SET state = excluded.state, confirmed_by = excluded.confirmed_by,
          confirmed_commit = excluded.confirmed_commit, algorithm = excluded.algorithm,
          settings_event_nid = excluded.settings_event_nid, downgrade = excluded.downgrade,
          rotation_period_ms = excluded.rotation_period_ms, rotation_period_msgs = excluded.rotation_period_msgs
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per encryption change.
    var heat: StatementHeat { .hot }
}

/// Removes a room's encryption row: the room is `unknown` again.
enum EncryptionDelete: StoreStatement {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_encryption WHERE room_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per change to unknown.
    var heat: StatementHeat { .hot }
}

/// Replaces a room's invite or knock stripped state.
enum InviteUpsert: StoreStatement {
    /// Inserts or replaces the row.
    case upsert

    /// Room, kind, stripped JSON array, inviter, digest and the receiving commit.
    typealias Bindings = Parameters<RoomNid, StrippedKind, [UInt8], UserNid?, [UInt8], CommitSeq>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO room_invite (room_nid, kind, stripped, inviter_nid, digest, received_commit) VALUES (?1, ?2, ?3, ?4, ?5, ?6)
        ON CONFLICT (room_nid) DO UPDATE SET kind = excluded.kind, stripped = excluded.stripped,
          inviter_nid = excluded.inviter_nid, digest = excluded.digest, received_commit = excluded.received_commit
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per invited or knocked room of a batch.
    var heat: StatementHeat { .hot }
}

/// Removes a room's stripped state once the invite or knock is over.
enum InviteDelete: StoreStatement {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_invite WHERE room_nid = ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per transition out of invited or knocked.
    var heat: StatementHeat { .hot }
}

/// Reads the inviter of a pending invitation. A successful join retains the
/// stripped state for the room's name until sync supplies its full state.
enum InviterQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = Parameters<RoomNid>
    /// The inviter, when the stripped state named one.
    typealias Row = InviterRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.user_id FROM room_invite AS i
        JOIN room_meta AS m ON m.room_nid = i.room_nid AND m.own_membership = 2
        LEFT JOIN user_ref AS r ON r.user_nid = i.inviter_nid
        WHERE i.room_nid = ?
        """
    }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Per fact read.
    var heat: StatementHeat { .hot }
}

/// Forgets a local dismissal when a different invite arrives (DC 9.2).
enum StaleDismissalDelete: StoreStatement {
    /// A dismissal of another digest.
    case otherDigest

    /// Room and the new invite's digest.
    typealias Bindings = Parameters<RoomNid, [UInt8]>

    /// The SQL.
    var sql: StaticString { "DELETE FROM invite_dismissal WHERE room_nid = ? AND digest <> ?" }
    /// The sync module.
    var module: SchemaModuleID { .sync }
    /// Once per invite of a batch.
    var heat: StatementHeat { .hot }
}
