package import FabricCore
package import FabricStore
internal import FabricE2EE

/// The account's own display name as its stored member events show it (agent access 15.13): whether every joined
/// room the grant shows has the user's own `m.room.member` carry a name. A server applies a profile change to the
/// member event of every joined room, so when each one shows the name the change already holds; a room without the
/// name, or no joined room at all, says it may not, and the change is sent for the server to settle. The grant's room
/// filter applies inside the read, with the resolver's rule (4.10): a room it hides (encrypted, while the grant leaves
/// encrypted conversations out) is not read, so the answer never depends on what a hidden room shows.
///
/// ```swift
/// if try await account.read(OwnDisplayNames.self).everyJoinedRoomShows(name) { return .alreadyDone(...) }
/// ```
package struct OwnDisplayNames: AgentReadable {
    /// The account's readers.
    private let readers: ReaderPool
    /// The grant's room filter.
    private let rooms: GrantRoomFilter

    /// The names over `scope`'s readers and room filter.
    package init(scope: AccountReadScope) {
        readers = scope.readers
        rooms = scope.rooms
    }

    /// Whether the account has joined at least one room the grant shows and the own member event of each such room
    /// shows `name`, byte for byte.
    package func everyJoinedRoomShows(_ name: UserText) async throws(StoreFailure) -> Bool {
        try await readers.read { [rooms] snapshot throws(StoreFailure) -> Bool in
            guard case .bound(let own) = try IdentityBindingStore.user(in: snapshot), case .interned(let nid) = try snapshot.lookup(own) else {
                return false
            }
            let facts = RoomFacts(account: own)
            var shown = 0
            for row in try snapshot.query(OwnJoinedNameQuery.ofUser, nid) {
                if case .unencryptedOnly = rooms, case .encrypted = try facts.encryption(of: row.room, in: snapshot) {
                    continue
                }
                guard UserText(row.name) == name else {
                    return false
                }
                shown += 1
            }
            return shown > 0
        }.value
    }
}

/// The user's display name in each room they have joined, an empty text where the member event carries none.
private enum OwnJoinedNameQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// One room's name.
    typealias Row = OwnJoinedName

    /// The SQL; `own_membership` 1 and `membership` 1 are joined.
    var sql: StaticString {
        """
        SELECT r.room_id, COALESCE(m.display_name, '') FROM room_member AS m JOIN room_meta AS meta ON meta.room_nid = m.room_nid
        JOIN room_ref AS r ON r.room_nid = m.room_nid
        WHERE m.user_nid = ?1 AND m.membership = 1 AND meta.own_membership = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One joined room of the user and the name its own member event shows.
private struct OwnJoinedName: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomId
    /// The name, empty when the member event carries none.
    let name: String

    /// Decodes `room_id, display_name`; stored text that is no longer a room ID is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let text = try row.text(0)
        do {
            room = try RoomId(text)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        name = try row.text(1)
    }
}
