package import FabricCore
package import FabricStore

/// The repository of `pending_bundle` (EI 1.5, 1.30): history bundles received from inviters, one per room and
/// inviter, waiting for the invite-and-join that makes importing them safe (the spec's DoS rule).
///
/// A row is `stored` when it arrives, becomes `importing` once a join to its room from an invite by its sender
/// falls within 24 hours of it, then `imported`, or `expired` when its media can no longer be downloaded or
/// used. A newer bundle from the same inviter for the same room replaces the older one. Writes are bookkeeping
/// except the import's, which the merged sessions mark themselves.
///
/// ```swift
/// try PendingBundleStore.store(room: room, inviter: alice, file: bytes, receivedAt: now, in: &txn)
/// let importing = try PendingBundleStore.importing(in: snapshot)
/// ```
package enum PendingBundleStore {
    /// Stores (or replaces) the bundle of `inviter` for `room` as `stored`.
    package static func store(
        room: RoomNid, inviter: UserNid, file: [UInt8], receivedAt: ServerInstant, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(BundleUpsert.upsert, Parameters(room, inviter, file, receivedAt.milliseconds), effect: .bookkeeping)
    }

    /// The bundle of `inviter` for `room`, if one is held.
    package static func bundle<Source: CryptoStateSource & ~Copyable>(room: RoomNid, inviter: UserNid, in source: borrowing Source)
        throws(StoreFailure) -> PendingBundle?
    {
        try source.query(BundleQuery.one, Parameters(room, inviter)).first
    }

    /// Every bundle accepted for import, oldest first: a handful at most, since a bundle is importing only between a
    /// qualifying join and the end of its import.
    package static func importing<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> [PendingBundle]
    {
        try source.query(ImportingQuery.all, NoBindings())
    }

    /// Sets the state of the bundle of `inviter` for `room`.
    package static func setState(_ state: BundleState, room: RoomNid, inviter: UserNid, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(StateUpdate.update, Parameters(state, room, inviter), effect: .bookkeeping)
    }
}

/// `pending_bundle.state`: where a received history bundle stands (EI 1.30).
package enum BundleState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Received; no qualifying invite-and-join yet.
    case stored = 1
    /// A join from an invite by its sender happened within 24 hours of it: the import job takes it.
    case importing = 2
    /// Its sessions were imported.
    case imported = 3
    /// Its media expired or cannot be used; the affected events keep their reason.
    case expired = 4
}

/// One received bundle.
package struct PendingBundle: Sendable, Hashable, SQLRowDecodable {
    /// The room it is for.
    package let room: RoomNid
    /// Its room's ID.
    package let roomId: RoomId
    /// The inviter who sent it.
    package let inviter: UserNid
    /// The inviter's ID.
    package let inviterId: UserId
    /// The `EncryptedFile` JSON of the bundle.
    package let file: [UInt8]
    /// When it arrived, by the homeserver's clock.
    package let receivedAt: ServerInstant
    /// Its state.
    package let state: BundleState

    /// Decodes `room_nid, room_id, inviter_nid, user_id, file, received_at, state`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        guard let roomId = try? RoomId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.roomId = roomId
        inviter = try row.userNid(2)
        guard let inviterId = try? UserId(try row.text(3)) else {
            throw row.failure(3, .outOfRange)
        }
        self.inviterId = inviterId
        file = try row.blob(4)
        receivedAt = ServerInstant(milliseconds: try row.int64(5))
        state = try row.code(BundleState.self, 6)
    }
}

/// Stores or replaces a bundle.
private enum BundleUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Room, inviter, file, received at.
    typealias Bindings = Parameters<RoomNid, UserNid, [UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO pending_bundle (room_nid, inviter_nid, file, received_at, state) VALUES (?1, ?2, ?3, ?4, 1)
        ON CONFLICT (room_nid, inviter_nid) DO UPDATE SET file = excluded.file, received_at = excluded.received_at, state = 1
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one bundle.
private enum BundleQuery: StoreQuery {
    /// The read.
    case one

    /// Room and inviter.
    typealias Bindings = Parameters<RoomNid, UserNid>
    /// The bundle.
    typealias Row = PendingBundle

    /// The SQL.
    var sql: StaticString {
        """
        SELECT b.room_nid, r.room_id, b.inviter_nid, u.user_id, b.file, b.received_at, b.state FROM pending_bundle AS b
        JOIN room_ref AS r ON r.room_nid = b.room_nid JOIN user_ref AS u ON u.user_nid = b.inviter_nid
        WHERE b.room_nid = ?1 AND b.inviter_nid = ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The importing bundles, oldest first.
private enum ImportingQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The bundle.
    typealias Row = PendingBundle

    /// The SQL.
    var sql: StaticString {
        """
        SELECT b.room_nid, r.room_id, b.inviter_nid, u.user_id, b.file, b.received_at, b.state FROM pending_bundle AS b
        JOIN room_ref AS r ON r.room_nid = b.room_nid JOIN user_ref AS u ON u.user_nid = b.inviter_nid
        WHERE b.state = 2 ORDER BY b.received_at
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sets a bundle's state.
private enum StateUpdate: StoreStatement {
    /// The update.
    case update

    /// State, room, inviter.
    typealias Bindings = Parameters<BundleState, RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "UPDATE pending_bundle SET state = ?1 WHERE room_nid = ?2 AND inviter_nid = ?3" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
