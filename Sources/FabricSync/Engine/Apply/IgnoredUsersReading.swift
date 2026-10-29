package import FabricCore
package import FabricStore

/// The account's ignored users as the store holds them from sync's `m.ignored_user_list` (`ignore_users.md`,
/// DC 9.9 "Ignored users"), for the Blocked People list and a person's Block or Unblock state (DESIGN 3.13, 3.24).
///
/// The list is what the server last sent, not what the user just asked for: a block recorded through the ignore
/// backend shows here once sync echoes the document. Every change of the list marks `accountData` at the account
/// (`IgnoredUserList.replace`), so a model reads again on the feed's account scope.
///
/// ```swift
/// let blocked = try IgnoredUsersReading.list(in: snapshot)              // sorted by user ID
/// let isBlocked = try IgnoredUsersReading.contains(alice, in: snapshot)
/// ```
package enum IgnoredUsersReading {
    /// Every ignored user, sorted by user ID (byte order, which is code-point order).
    package static func list(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UserId] {
        try snapshot.query(IgnoredUserIDsQuery.sorted, NoBindings()).compactMap { try? UserId($0) }
    }

    /// Whether the account ignores `user`.
    package static func contains(_ user: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let nid) = try snapshot.lookup(user) else {
            return false
        }
        return try !snapshot.query(IgnoredSenderQuery.ofUser, nid).isEmpty
    }
}

/// The ignored users' IDs, sorted.
private enum IgnoredUserIDsQuery: StoreQuery {
    /// Sorted by user ID.
    case sorted

    /// No parameters.
    typealias Bindings = NoBindings
    /// A user ID.
    typealias Row = String

    /// The SQL; the table holds one row per ignored user.
    var sql: StaticString {
        "SELECT u.user_id FROM ignored_user AS i JOIN user_ref AS u ON u.user_nid = i.user_nid ORDER BY u.user_id"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
