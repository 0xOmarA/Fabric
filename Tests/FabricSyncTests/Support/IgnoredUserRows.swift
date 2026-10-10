import FabricCore
import FabricStore

/// The `ignored_user` rows the sync write of `m.ignored_user_list` keeps (DC 4.2, 9.9), written directly by the
/// tests of the read paths that leave an ignored sender's events out: those reads depend only on the rows, never on
/// how they were written.
enum IgnoredUserRows {
    /// Adds `user` to the ignored users, marking `accountData` at the account as the sync write does.
    static func ignore(_ user: UserId, writer: FencedWriter) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.execute(IgnoredUserTestWrite.insert, try txn.intern(user), effect: .changes([.accountData: [.account]]))
        }
    }

    /// Removes `user` from the ignored users, marking `accountData` at the account as the sync write does.
    static func unignore(_ user: UserId, writer: FencedWriter) async throws {
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try txn.execute(IgnoredUserTestWrite.delete, try txn.intern(user), effect: .changes([.accountData: [.account]]))
        }
    }
}

/// Adds or removes one `ignored_user` row.
private enum IgnoredUserTestWrite: StoreStatement {
    /// Adds the user.
    case insert
    /// Removes the user.
    case delete

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert: "INSERT OR IGNORE INTO ignored_user (user_nid, since_commit) VALUES (?1, 1)"
        case .delete: "DELETE FROM ignored_user WHERE user_nid = ?1"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
