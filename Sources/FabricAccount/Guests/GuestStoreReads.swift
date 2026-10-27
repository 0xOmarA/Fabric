package import FabricCore
package import FabricStore

/// The reads of a guest's store that need no key (EI 1.11, 1.36): its upgrade journal and the rooms it holds as joined
/// or invited, read through a reader without the sealing key, as the custody check reads the binding, so a removal can
/// decide before the store is opened by anyone and a stopped store can still be read.
///
/// ```swift
/// let journal = await GuestStoreReads(paths: paths, profile: .app).journal(of: guest)
/// ```
package struct GuestStoreReads: Sendable {
    /// The data root.
    private let paths: FabricPaths
    /// The connection profile of the reads.
    private let profile: ConnectionProfile

    /// Reads under `paths` with `profile`.
    package init(paths: FabricPaths, profile: ConnectionProfile) {
        self.paths = paths
        self.profile = profile
    }

    /// `guest`'s upgrade journal.
    package func journal(of guest: AccountKey) async throws(StoreFailure) -> GuestUpgradeLookup {
        try await read(guest) { snapshot throws(StoreFailure) in try GuestUpgradeRecord.read(in: snapshot) }
    }

    /// The rooms `guest`'s store holds as joined or invited, whose leaves a removal with "Leave conversations" sends.
    package func joinedOrInvitedRooms(of guest: AccountKey) async throws(StoreFailure) -> [RoomId] {
        try await read(guest) { snapshot throws(StoreFailure) in
            try snapshot.query(GuestRoomsQuery.joinedOrInvited, NoBindings()).compactMap { try? RoomId($0) }
        }
    }

    /// Runs `body` on a snapshot of `guest`'s store without its key.
    private func read<Value: Sendable>(
        _ guest: AccountKey, _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        let pool = try ReaderPool(store: StoreLocation(root: paths, account: guest), connections: .forRole(.agent), profile: profile, sealing: NoSealingKey())
        return try await pool.read(body).value
    }
}

/// The rooms of a store whose own membership is joined (1) or invited (2).
private enum GuestRoomsQuery: StoreQuery {
    /// Every such room.
    case joinedOrInvited

    /// No parameters.
    typealias Bindings = NoBindings
    /// A room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        "SELECT r.room_id FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE m.own_membership IN (1, 2) ORDER BY r.room_id"
    }

    /// `sync`, whose tables these are.
    var module: SchemaModuleID { .sync }
}
