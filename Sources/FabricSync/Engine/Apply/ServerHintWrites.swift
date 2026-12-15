internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// Stores a room's server-computed values as hints, never as truth (DC 6.4 step 5f, 3.2 `server_hint`; Law 17).
///
/// The server sends each summary field only when it changed, so a field absent from a batch keeps the value an
/// earlier batch sent. A summary change affects membership. Notification counts affect only the unread
/// projection. Check both groups independently so repeating the same summary beside a new count does
/// not refresh every displayed sender label in the room.
enum ServerHintWrites {
    /// Upserts the hints of `room` that `hints` reports.
    static func write(_ hints: ServerRoomHints, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let heroes: [UInt8]? = hints.summary.heroes.value.map { users in JSONValue.array(users.map { .string($0.rawValue) }).encoded() }
        let values = HintValues(
            heroes: heroes, joined: hints.summary.joinedMemberCount.value, invited: hints.summary.invitedMemberCount.value,
            notifications: hints.unread.notificationCount.value, highlights: hints.unread.highlightCount.value)
        guard values.reportsAnything else {
            return
        }
        let nid = try txn.intern(room)
        if values.hasSummary {
            try txn.execute(
                ServerHintUpsert.room, Parameters(nid, values.heroes, values.joined, values.invited, nil, nil),
                effectIfMatched: .changes([.membership: [.room(room)]]))
        }
        if values.hasCounts {
            try txn.execute(
                ServerHintUpsert.room, Parameters(nid, nil, nil, nil, values.notifications, values.highlights),
                effectIfMatched: .changes([.unreadHints: [.room(room)]]))
        }
    }
}

/// The hint columns one batch reports.
private struct HintValues {
    /// `m.heroes` as a JSON array.
    let heroes: [UInt8]?
    /// `m.joined_member_count`.
    let joined: Int64?
    /// `m.invited_member_count`.
    let invited: Int64?
    /// `notification_count`.
    let notifications: Int64?
    /// `highlight_count`.
    let highlights: Int64?

    /// Whether any name or membership input was reported.
    var hasSummary: Bool { heroes != nil || joined != nil || invited != nil }
    /// Whether the server sent a notification or highlight count.
    var hasCounts: Bool { notifications != nil || highlights != nil }
    /// Whether to look up the room at all.
    var reportsAnything: Bool { hasSummary || hasCounts }
}

/// Upserts one room's hints, keeping columns the batch did not report.
private enum ServerHintUpsert: StoreStatement {
    /// One room.
    case room

    /// Room, heroes, joined, invited, notifications, highlights.
    typealias Bindings = Parameters<RoomNid, [UInt8]?, Int64?, Int64?, Int64?, Int64?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO server_hint (room_nid, heroes, joined_count, invited_count, notification_count, highlight_count, updated_commit)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (room_nid) DO UPDATE SET
          heroes = COALESCE(excluded.heroes, server_hint.heroes),
          joined_count = COALESCE(excluded.joined_count, server_hint.joined_count),
          invited_count = COALESCE(excluded.invited_count, server_hint.invited_count),
          notification_count = COALESCE(excluded.notification_count, server_hint.notification_count),
          highlight_count = COALESCE(excluded.highlight_count, server_hint.highlight_count),
          updated_commit = excluded.updated_commit
        WHERE (excluded.heroes IS NOT NULL AND excluded.heroes IS NOT server_hint.heroes)
           OR (excluded.joined_count IS NOT NULL AND excluded.joined_count IS NOT server_hint.joined_count)
           OR (excluded.invited_count IS NOT NULL AND excluded.invited_count IS NOT server_hint.invited_count)
           OR (excluded.notification_count IS NOT NULL AND excluded.notification_count IS NOT server_hint.notification_count)
           OR (excluded.highlight_count IS NOT NULL AND excluded.highlight_count IS NOT server_hint.highlight_count)
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Once per room of a batch.
    var heat: StatementHeat { .hot }
}
