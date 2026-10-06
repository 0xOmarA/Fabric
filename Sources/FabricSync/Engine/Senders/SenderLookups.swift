internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork

/// Queues and records the on-demand resolution of unknown senders (DC 9.3 "Unknown senders are resolved", attack
/// R2-PERFORMANCE-02).
///
/// In a room whose member list was never complete, an incremental response never re-sends an unchanged member event
/// (D22), so a sender who joined before the skeleton would stay a raw ID forever. The transaction that places an
/// event whose sender has neither a `room_member` nor a `member_profile_seen` row inserts `sender_lookup(room,
/// user, pending)` once per pair and ensures one `sync.resolveSenders(room)` intent, idempotency key
/// `senders:<room>`. The lookup is O(new unknown senders) and never repeated for a pair.
struct SenderLookups {
    /// Creates the resolution intent.
    let creator: IntentCreator

    /// Queues the unknown senders among `senders` of `room`, when its member coverage is partial.
    func queue(senders: [UserId], room: RoomId, trace: TraceID, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !senders.isEmpty, case .interned(let nid) = try txn.lookup(room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: txn),
            case .partial = meta.memberCoverage
        else {
            return
        }
        for sender in Set(senders) {
            try txn.execute(SenderLookupStatement.queue, Parameters(nid, try txn.intern(sender)), effect: .bookkeeping)
        }
        guard try txn.query(PendingSenderProbe.anyOfRoom, nid).first != nil else {
            return
        }
        _ = try ResolveSendersKind.enqueue(room, creator: creator, trace: trace, in: &txn)
    }

    /// The pending senders of `room`, at most `limit`, in queue order.
    static func pending(of room: RoomNid, limit: Int, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [UserId] {
        try txn.query(PendingSenderList.ofRoom, Parameters(room, Int64(limit))).compactMap { try? UserId($0) }
    }

    /// Records `outcome` for `user`'s lookup in `room`.
    static func record(_ outcome: SenderLookupOutcome, user: UserId, room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SenderLookupRecord.outcome, Parameters(outcome, room, try txn.intern(user)), effect: .bookkeeping)
    }

    /// Records every pending lookup of `room` after a complete member list landed: resolved when the member is now
    /// indexed, not a member otherwise.
    static func settleAll(room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SenderLookupSettle.afterMembers, room, effect: .bookkeeping)
    }
}

/// Writes `sender_lookup`.
private enum SenderLookupStatement: StoreStatement {
    /// Inserts a pending lookup for a sender the store knows nothing about.
    case queue

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO sender_lookup (room_nid, user_nid, outcome, attempts, queued_commit)
        SELECT ?1, ?2, 1, 0, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        WHERE NOT EXISTS (SELECT 1 FROM room_member WHERE room_nid = ?1 AND user_nid = ?2)
          AND NOT EXISTS (SELECT 1 FROM member_profile_seen WHERE room_nid = ?1 AND user_nid = ?2)
        ON CONFLICT (room_nid, user_nid) DO NOTHING
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per sender of a batch.
    var heat: StatementHeat { .hot }
}

/// Records a lookup's outcome.
private enum SenderLookupRecord: StoreStatement {
    /// The outcome of one pair.
    case outcome

    /// Outcome, room and user.
    typealias Bindings = Parameters<SenderLookupOutcome, RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "UPDATE sender_lookup SET outcome = ?1, attempts = attempts + 1 WHERE room_nid = ?2 AND user_nid = ?3" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Records every pending lookup of a room after a complete member list.
private enum SenderLookupSettle: StoreStatement {
    /// After `GET /members`.
    case afterMembers

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE sender_lookup SET attempts = attempts + 1,
          outcome = CASE WHEN EXISTS (SELECT 1 FROM room_member AS m WHERE m.room_nid = sender_lookup.room_nid
                                      AND m.user_nid = sender_lookup.user_nid) THEN 2 ELSE 3 END
        WHERE room_nid = ?1 AND outcome = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Whether a room has a pending lookup.
private enum PendingSenderProbe: StoreQuery {
    /// One room.
    case anyOfRoom

    /// The room.
    typealias Bindings = RoomNid
    /// A user.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT user_nid FROM sender_lookup WHERE room_nid = ?1 AND outcome = 1 LIMIT 1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The pending senders of a room.
private enum PendingSenderList: StoreQuery {
    /// In queue order.
    case ofRoom

    /// The room and the limit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// A user ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT u.user_id FROM sender_lookup AS s JOIN user_ref AS u ON u.user_nid = s.user_nid
        WHERE s.room_nid = ?1 AND s.outcome = 1 ORDER BY s.queued_commit, s.user_nid LIMIT ?2
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
