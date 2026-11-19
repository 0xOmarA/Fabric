import FabricCore
import FabricNotify
import FabricStore
import FabricSync

/// Room facts beyond membership: partial member lists, server hints, sender lookups and display names, written as
/// DC's state writer and sender lookups write them.
extension LedgerFixture {
    /// Makes the room's member list partial (lazy-loaded) with the server's joined count `joined`.
    func partialMembers(_ room: RoomId, joined: Int64) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(TestFactsWrite.partialMembers, nid, effect: .changes([.membership: [.room(room)]]))
            try txn.execute(TestHintWrite.joined, Parameters(nid, joined), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Makes the room's member list partial with no joined-count hint, so its joined member count is unknown and a
    /// condition on it leaves an evaluation undetermined (PN 1.7.6).
    func unknownMemberCount(_ room: RoomId) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            try txn.execute(TestFactsWrite.partialMembers, nid, effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Records a pending sender lookup of `user` in `room` (DC 9.3).
    func pendingLookup(_ room: RoomId, of user: UserId) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            let userNid = try txn.intern(user)
            try txn.execute(TestLookupWrite.pending, Parameters(nid, userNid), effect: .bookkeeping)
        }
    }

    /// Resolves the lookup of `user` with the display name `name`: the lookup's state apply marks `membership` for the
    /// room (DC 9.3).
    func resolveLookup(_ room: RoomId, of user: UserId, name: String) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            let nid = try txn.intern(room)
            let userNid = try txn.intern(user)
            try txn.execute(TestLookupWrite.resolved, Parameters(nid, userNid), effect: .bookkeeping)
            try txn.execute(TestDisplayWrite.name, Parameters(nid, userNid, name), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Sets the account's notification privacy.
    func setPrivacy(_ privacy: NotificationPrivacy) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            try LedgerPreferences.setPrivacy(privacy, account: LedgerFixture.me, in: &txn)
        }
    }

    /// Records the reconciler's add of every pending row at its revision.
    func recordAllAdded() async throws {
        let pending = try await presented().filter { $0.row.state == .pending }
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            for row in pending {
                _ = try ledger.recordAdded(row.row.identifier, revision: row.row.revision, build: [1], in: &txn)
            }
        }
    }

    /// Records dismissals of `identifiers`.
    func dismiss(_ identifiers: [NotificationIdentifier]) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            try ledger.recordDismissals(identifiers, in: &txn)
        }
    }
}

/// Makes a member list partial.
enum TestFactsWrite: StoreStatement {
    /// Partial, not yet loaded.
    case partialMembers

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "UPDATE room_meta SET member_coverage = 1, member_partial_reason = 1 WHERE room_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes the server's joined-count hint.
enum TestHintWrite: StoreStatement {
    /// The joined count.
    case joined

    /// Room and count.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO server_hint (room_nid, heroes, joined_count, invited_count, notification_count, highlight_count, updated_commit)
        VALUES (?1, NULL, ?2, NULL, NULL, NULL, 0)
        ON CONFLICT (room_nid) DO UPDATE SET joined_count = excluded.joined_count
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes sender lookups.
enum TestLookupWrite: StoreStatement {
    /// A pending lookup.
    case pending
    /// A resolved lookup.
    case resolved

    /// Room and user.
    typealias Bindings = Parameters<RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .pending:
            "INSERT OR REPLACE INTO sender_lookup (room_nid, user_nid, outcome, attempts, queued_commit) VALUES (?1, ?2, 1, 0, 0)"
        case .resolved:
            "UPDATE sender_lookup SET outcome = 2 WHERE room_nid = ?1 AND user_nid = ?2"
        }
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Writes a member's disambiguated display name.
enum TestDisplayWrite: StoreStatement {
    /// The name.
    case name

    /// Room, user, name.
    typealias Bindings = Parameters<RoomNid, UserNid, String>

    /// The SQL.
    var sql: StaticString { "INSERT OR REPLACE INTO member_display (room_nid, user_nid, name) VALUES (?1, ?2, ?3)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
