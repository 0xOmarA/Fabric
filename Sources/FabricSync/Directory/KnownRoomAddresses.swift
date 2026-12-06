package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// The rooms this account's store holds whose current `m.room.canonical_alias` publishes an alias, as its `alias` or
/// among its `alt_aliases` (agent access 4.10, audit A9): the answer to "which room is `#x:other.example`" that asks no
/// server. A connected program approved to read resolves an alias on another server only this way, so naming an alias
/// never makes the homeserver ask the server the alias names.
///
/// The state is what the room's members with the power to publish addresses wrote, and a room can claim an alias it
/// does not hold; the caller takes an answer only when exactly one room claims the alias, and the room is then one the
/// account already has, so the claim leads nowhere new.
///
/// ```swift
/// let rooms = try KnownRoomAddresses.rooms(publishing: alias, in: snapshot)
/// ```
package enum KnownRoomAddresses {
    /// The rooms the store holds whose current canonical-alias state publishes `alias`, in room order.
    package static func rooms(publishing alias: RoomAlias, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId] {
        try rooms(publishingAny: [alias], in: snapshot)[alias] ?? []
    }

    /// The rooms the store holds whose current canonical-alias state publishes each of `aliases`, in room order, in one
    /// read; an alias no room publishes is left out.
    package static func rooms(publishingAny aliases: Set<RoomAlias>, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomAlias: [RoomId]] {
        guard !aliases.isEmpty else {
            return [:]
        }
        var rooms: [RoomAlias: [RoomId]] = [:]
        for row in try snapshot.query(CanonicalAliasStateQuery.everyRoom, NoBindings()) {
            guard let content = row.content else {
                continue
            }
            let published = Set([content.alias].compactMap { $0 } + (content.altAliases ?? [])).intersection(aliases)
            guard !published.isEmpty, case .interned(let room) = try snapshot.identifier(of: row.room) else {
                continue
            }
            for alias in published {
                rooms[alias, default: []].append(room)
            }
        }
        return rooms
    }
}

/// Every room's current `m.room.canonical_alias` with the bytes of the event in effect.
private enum CanonicalAliasStateQuery: StoreQuery {
    /// Every room the store knows.
    case everyRoom

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room and its event.
    typealias Row = CanonicalAliasRow

    /// The SQL: `room_meta` holds one row per room, a small table, and each room's state row is reached by its primary
    /// key.
    var sql: StaticString {
        """
        SELECT m.room_nid, e.raw FROM room_meta AS m
        JOIN room_state AS s ON s.room_nid = m.room_nid AND s.type = 'm.room.canonical_alias' AND s.state_key = ''
        JOIN event AS e ON e.event_nid = s.event_nid
        ORDER BY m.room_nid
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One room's canonical-alias event.
private struct CanonicalAliasRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The content, `nil` when the stored event has none this type reads.
    let content: CanonicalAliasContent?

    /// Decodes `room_nid, raw`; content that does not read as a canonical alias is none, never a failure.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RoomNid(row: row)
        let raw = try row.blob(1)
        guard let view = try? RawJSON(bytes: raw).document().root["content"] else {
            content = nil
            return
        }
        content = try? CanonicalAliasContent(json: view)
    }
}
