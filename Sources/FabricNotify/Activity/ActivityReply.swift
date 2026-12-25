internal import FabricCore
internal import FabricJSON
package import FabricStore
package import FabricSync
package import FabricWork

/// Imports the ordinary reply and updates the account's inbox in the same fenced transaction.
package struct ActivityReplyHandler: CommandHandler {
    /// The existing send importer, including echo and queue identity.
    private let sends: SendRoomEventHandler

    /// Adds the local Activity write without replacing the normal send path.
    package init(sends: SendRoomEventHandler) { self.sends = sends }

    /// Only visible occurrences of the response's own room can be affected.
    package func handle(_ command: ImportedCommand<ActivityReplyCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = command.payload
        let send = payload.send
        try sends.handle(ImportedCommand(context: command.context, payload: send), in: &txn)
        guard command.context.origin == .ui, send.kind == .message, !payload.ids.isEmpty,
            case .found(let outgoing) = try OutgoingRows.record(of: send.transaction, in: txn), outgoing.room == send.room
        else { return }
        let wanted = ActivityReply.encoded(payload.ids)
        let ids = Set(try txn.query(activityReplyEligible, Parameters(outgoing.roomNid, wanted)))
        guard !ids.isEmpty else { return }
        try txn.execute(activityReplyRecord, Parameters(send.transaction.rawValue, outgoing.roomNid, ActivityReply.encoded(ids)),
                        effect: .changes([.activityInbox: [.room(send.room)]]))
        try ActivityAttentionHandler.apply(ActivityAttentionCommand(.read, ids: ids), in: &txn)
    }
}

/// Records queue failures and server acceptance monotonically for the response’s lifetime.
enum ActivityReply {
    /// Only rooms whose outbox actually changed need their pending responses reconciled.
    static func update(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let rooms = Set(dirty.scopes(of: .outgoing).compactMap { scope in
            if case .inside(let room) = scope.room { return room }
            return nil as RoomId?
        })
        for room in rooms {
            guard case .interned(let nid) = try txn.lookup(room) else { continue }
            try txn.execute(activityReplyUpdate, Parameters(nid, OutgoingPhaseCode.sent, OutgoingPhaseCode.blocked),
                            effectIfMatched: .changes([.activityInbox: [.room(room)]]))
        }
    }

    /// The first member supplies the visible preview. A response to a previous
    /// question must not make the current one look answered. Keep failed sends out.
    static func status(newestFirst ids: [String], snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ActivityGroup.Reply {
        let ordered = String(decoding: JSONValue.array(ids.map(JSONValue.string)).encoded(), as: UTF8.self)
        guard let index = try snapshot.query(activityReplyShown, ordered).first else { return .none }
        return index == 0 ? .latest : .earlier
    }

    /// Supplies a bound array of exact IDs without interpolating them into SQL.
    static func encoded(_ ids: Set<String>) -> String {
        String(decoding: JSONValue.array(ids.sorted().map(JSONValue.string)).encoded(), as: UTF8.self)
    }
}

/// Links exact events from one accepted send, leaving a replay's current delivery state alone.
private let activityReplyRecord: some StoreStatement<Parameters<String, RoomNid, String>> = NotifyModule.statement(
    """
    INSERT OR IGNORE INTO activity_reply (occurrence_id, txn_id, room_nid)
    SELECT requested.value, ?1, ?2 FROM json_each(?3) AS requested
    """
)

/// Resolves local response state from the ordinary queue and placement map.
private let activityReplyUpdate: some StoreStatement<Parameters<RoomNid, OutgoingPhaseCode, OutgoingPhaseCode>> = NotifyModule.statement(
    """
    UPDATE activity_reply AS r SET delivery = CASE
      WHEN EXISTS (SELECT 1 FROM event_txn AS e WHERE e.txn_id = r.txn_id) THEN 2
      WHEN (SELECT o.phase FROM outgoing AS o WHERE o.txn_id = r.txn_id) = ?2 THEN 2
      WHEN coalesce((SELECT o.phase FROM outgoing AS o WHERE o.txn_id = r.txn_id), ?3) >= ?3 THEN 1
      ELSE delivery END
    WHERE room_nid = ?1 AND delivery < 2
    """
)

/// The captured IDs that still belong to an accessible source in this room.
private let activityReplyEligible: some StoreQuery<Parameters<RoomNid, String>, String> = NotifyModule.query(
    """
    SELECT a.occurrence_id FROM json_each(?2) AS requested
    JOIN activity_visible AS a ON a.occurrence_id = requested.value WHERE a.room_nid = ?1
    """
)

/// Index in the visible group of its newest message with a queued or accepted response.
private let activityReplyShown: some StoreQuery<String, Int64> = NotifyModule.query(
    """
    SELECT min(requested.key) FROM json_each(?1) AS requested
    JOIN activity_reply AS r ON r.occurrence_id = requested.value
    WHERE r.delivery <> 1 HAVING count(*) > 0
    """
)
