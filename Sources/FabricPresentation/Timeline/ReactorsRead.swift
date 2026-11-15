package import FabricCore
internal import FabricStore
internal import FabricSync

/// Reads who reacted to a row's event (DESIGN.md C49, Slack's who-reacted tooltip): for each reaction key, the first
/// people other than the account who reacted with it, the earliest first, named as `names` names the row's sender. It
/// reads only the store, in the snapshot of the row, so a name change or a reaction added or removed reaches the pill
/// with the page's next read, and showing the names asks the server for nothing.
nonisolated enum ReactorsRead {
    /// The first reactors of each key of the event `target` (its event integer) in `room`, by grouping key, leaving out
    /// `account` and ignored senders, at most `ReactorNames.shownLimit` per key.
    static func reactors(of target: Int64, except account: UserId, in room: RoomId, names: inout SenderNames, snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> [String: [SenderLabel]]
    {
        let rows = try snapshot.query(ReactorsQuery.ofTarget, Parameters(target, account.rawValue, Int64(ReactorNames.shownLimit)))
        var reactors: [String: [SenderLabel]] = [:]
        for row in rows {
            let label: SenderLabel =
                switch try names.name(of: row.sender, in: room, snapshot: snapshot) {
                case .named(let name): .named(name)
                case .notNamed: .userId(row.sender)
                }
            reactors[row.key, default: []].append(label)
        }
        return reactors
    }
}

/// The first senders of each key of a target's counted annotations: the rows the reaction count folds (valid, in the
/// target's home, the subquery `ThreadRepliersQuery` uses), without the account and without ignored senders, each
/// sender once at its earliest annotation, at most `?3` per key, the earliest first.
nonisolated enum ReactorsQuery: StoreQuery {
    /// The reactors of one target.
    case ofTarget

    /// The target's event integer, the account's user ID, how many reactors to read per key.
    typealias Bindings = Parameters<Int64, String, Int64>
    /// One reactor of one key.
    typealias Row = ReactorRow

    /// The SQL; seeks `event_relation_target`.
    var sql: StaticString {
        """
        SELECT key_norm, user_id FROM (
          SELECT r.key_norm AS key_norm, ur.user_id AS user_id,
            ROW_NUMBER() OVER (PARTITION BY r.key_norm ORDER BY MIN(r.relating_nid)) AS place
          FROM event_relation AS r
          JOIN user_ref AS ur ON ur.user_nid = r.sender_nid
          WHERE r.target_nid = ?1 AND r.rel_type = 2 AND r.validity = 1
            AND r.room_nid = (
              SELECT coalesce(he.room_nid, hf.room_nid) FROM event_ref AS hf LEFT JOIN event AS he ON he.event_nid = hf.event_nid
              WHERE hf.event_nid = ?1)
            AND ur.user_id <> ?2
            AND NOT EXISTS (SELECT 1 FROM ignored_user AS iu WHERE iu.user_nid = r.sender_nid)
          GROUP BY r.key_norm, r.sender_nid)
        WHERE place <= ?3
        ORDER BY key_norm, place
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per event with reactions of a timeline read.
    var heat: StatementHeat { .hot }
}

/// One reactor of one key.
nonisolated struct ReactorRow: SQLRowDecodable, Sendable {
    /// The grouping key.
    let key: String
    /// The reactor.
    let sender: UserId

    /// Decodes `key_norm, user_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.text(0)
        guard let sender = try? UserId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.sender = sender
    }
}
