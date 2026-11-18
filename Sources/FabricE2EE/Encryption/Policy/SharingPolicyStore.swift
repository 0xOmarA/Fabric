package import FabricCore
package import FabricStore

/// The repository of the sharing-policy setting (EI 1.5, 1.18): `sharing_policy_account` (the account's choice, one row
/// at most) and `sharing_policy_room` (one override per room).
///
/// A stored code this build does not know is `corruptRow` at its column: the setting never silently falls back to a
/// looser policy. Every write marks `trust`, at account scope for the account's choice and at the room's scope for an
/// override, so the settings views follow it in the commit that changes it.
///
/// ```swift
/// try SharingPolicyStore.setAccount(.crossSignedOrIdentityless, in: &txn)
/// try SharingPolicyStore.setOverride(.verifiedUsersOnly, room: room, in: &txn)
/// let policy = try SharingPolicyStore.settings(of: room, in: snapshot).effective    // what a send of `room` applies
/// ```
package enum SharingPolicyStore {
    /// The account's choice and `room`'s override, as stored.
    package static func settings<Source: CryptoStateSource & ~Copyable>(of room: RoomId, in source: borrowing Source) throws(StoreFailure)
        -> SharingPolicySettings
    {
        let roomOverride: RoomSharingPolicy
        if case .interned(let nid) = try source.lookup(room), let stored = try source.query(RoomPolicyQuery.byRoom, nid).first {
            roomOverride = .overrides(stored)
        } else {
            roomOverride = .inheritsAccount
        }
        return SharingPolicySettings(account: try account(in: source), room: roomOverride)
    }

    /// The account's choice, as stored.
    package static func account<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> AccountSharingPolicy {
        guard let stored = try source.query(AccountPolicyQuery.row, NoBindings()).first else {
            return .notChosen
        }
        return .chosen(stored)
    }

    /// Records `policy` as the account's choice, and marks every user with a refused device for the catch-up, which gives
    /// a device the wider choice now lets in the sessions it was refused (EI 1.18).
    package static func setAccount(_ policy: SharingPolicy, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(AccountPolicyWrite.upsert, policy, effect: .changes([.trust: [.account]]))
        try ShareCatchUp.markRefused(in: nil, in: &txn)
    }

    /// Records `policy` as `room`'s override, marking the room's refused devices' users for the catch-up.
    package static func setOverride(_ policy: SharingPolicy, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let nid = try txn.intern(room)
        try txn.execute(RoomPolicyWrite.upsert, Parameters(nid, policy), effect: .changes([.trust: [.room(room)]]))
        try ShareCatchUp.markRefused(in: nid, in: &txn)
    }

    /// Removes `room`'s override, so the room follows the account's choice again.
    package static func clearOverride(room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        try txn.execute(RoomPolicyDelete.byRoom, nid, effect: .changes([.trust: [.room(room)]]))
        try ShareCatchUp.markRefused(in: nid, in: &txn)
    }
}

/// The account's stored choice (EI 1.18).
package enum AccountSharingPolicy: Sendable, Hashable {
    /// The account never chose: `SharingPolicy.accountDefault` applies.
    case notChosen
    /// The account chose this policy.
    case chosen(SharingPolicy)

    /// The policy that applies account-wide.
    package var effective: SharingPolicy {
        switch self {
        case .notChosen: SharingPolicy.accountDefault
        case .chosen(let policy): policy
        }
    }
}

/// A room's stored override (EI 1.18).
package enum RoomSharingPolicy: Sendable, Hashable {
    /// The room follows the account's choice.
    case inheritsAccount
    /// The room uses this policy whatever the account chose.
    case overrides(SharingPolicy)
}

/// The account's choice with one room's override: what the settings views show and what a send of the room applies.
package struct SharingPolicySettings: Sendable, Hashable {
    /// The account's choice.
    package let account: AccountSharingPolicy
    /// The room's override.
    package let room: RoomSharingPolicy

    /// Settings from their parts.
    package init(account: AccountSharingPolicy, room: RoomSharingPolicy) {
        self.account = account
        self.room = room
    }

    /// The policy a send of the room applies: the override, else the account's choice, else the default.
    package var effective: SharingPolicy {
        switch room {
        case .overrides(let policy): policy
        case .inheritsAccount: account.effective
        }
    }
}

/// The policy source of the account runtime (EI 1.18): the room's override, else the account's choice, else
/// `SharingPolicy.accountDefault`, read in the transaction that plans the share, so a send never applies a policy the
/// user already replaced.
///
/// A policy change needs no further work: the next `prepareShares` of each room plans its active session under the
/// new policy, and `ShareReconciler` rotates a session one of whose devices may hold the key and no longer qualifies
/// (`recipientNoLongerQualifies`), and gives a device withheld `m.unverified` that now qualifies a pending share from
/// the first index it was refused; `ShareCatchUp` does the same for the room's other held sessions.
///
/// ```swift
/// let context = EncryptionContext(device: own, facts: facts, policy: StoredSharingPolicy(), homeserverClock: clock, time: time)
/// ```
package struct StoredSharingPolicy: SharingPolicySource {
    /// The production source.
    package init() {}

    /// The stored policy of `room`.
    package func policy(for room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> SharingPolicy {
        try SharingPolicyStore.settings(of: room, in: txn).effective
    }
}

/// Reads the account's row.
private enum AccountPolicyQuery: StoreQuery {
    /// The one row.
    case row

    /// None.
    typealias Bindings = NoBindings
    /// The policy.
    typealias Row = SharingPolicy

    /// The SQL.
    var sql: StaticString { "SELECT policy FROM sharing_policy_account WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one room's override.
private enum RoomPolicyQuery: StoreQuery {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = RoomNid
    /// The policy.
    typealias Row = SharingPolicy

    /// The SQL.
    var sql: StaticString { "SELECT policy FROM sharing_policy_room WHERE room_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes the account's row.
private enum AccountPolicyWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// The policy.
    typealias Bindings = SharingPolicy

    /// The SQL.
    var sql: StaticString { "INSERT INTO sharing_policy_account (id, policy) VALUES (1, ?1) ON CONFLICT (id) DO UPDATE SET policy = ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes one room's override.
private enum RoomPolicyWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// The room and the policy.
    typealias Bindings = Parameters<RoomNid, SharingPolicy>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO sharing_policy_room (room_nid, policy) VALUES (?1, ?2) ON CONFLICT (room_nid) DO UPDATE SET policy = ?2"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one room's override.
private enum RoomPolicyDelete: StoreStatement {
    /// By room.
    case byRoom

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM sharing_policy_room WHERE room_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// A policy code is a row of its own.
extension SharingPolicy: SQLRowDecodable {
    /// Decodes column 0; an unknown code is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        self = try row.code(SharingPolicy.self, 0)
    }
}
