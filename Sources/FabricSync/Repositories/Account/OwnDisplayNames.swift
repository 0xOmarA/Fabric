package import FabricCore
package import FabricStore
internal import FabricE2EE

/// The account's own display name as its stored member events show it (agent access 15.13): whether every joined
/// room's own `m.room.member` already carries a name. A server applies a profile change to the member event of every
/// joined room, so when each one shows the name the change already holds; a room without the name, or no joined room
/// at all, says it may not, and the change is sent for the server to settle. It reveals nothing about any room.
///
/// ```swift
/// if try await account.read(OwnDisplayNames.self).everyJoinedRoomShows(name) { return .alreadyDone(...) }
/// ```
package struct OwnDisplayNames: AgentReadable {
    /// The account's readers.
    private let readers: ReaderPool

    /// The names over `scope`'s readers.
    package init(scope: AccountReadScope) {
        readers = scope.readers
    }

    /// Whether the account has joined at least one room and the own member event of each shows `name`, byte for byte.
    package func everyJoinedRoomShows(_ name: UserText) async throws(StoreFailure) -> Bool {
        try await readers.read { snapshot throws(StoreFailure) -> Bool in
            guard case .bound(let own) = try IdentityBindingStore.user(in: snapshot), case .interned(let nid) = try snapshot.lookup(own) else {
                return false
            }
            let names = try snapshot.query(OwnJoinedNameQuery.ofUser, nid)
            return !names.isEmpty && names.allSatisfy { UserText($0) == name }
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
    typealias Row = String

    /// The SQL; `own_membership` 1 and `membership` 1 are joined.
    var sql: StaticString {
        """
        SELECT COALESCE(m.display_name, '') FROM room_member AS m JOIN room_meta AS r ON r.room_nid = m.room_nid
        WHERE m.user_nid = ?1 AND m.membership = 1 AND r.own_membership = 1
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
