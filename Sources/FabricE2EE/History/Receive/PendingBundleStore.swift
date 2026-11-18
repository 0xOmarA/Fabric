package import FabricCore
package import FabricStore
internal import FabricCrypto

/// The repository of `pending_bundle` (EI 1.5, 1.30): history bundles received from inviters, one per room and
/// inviter, waiting for the invite-and-join that makes importing them safe (the spec's DoS rule).
///
/// A row is `stored` when it arrives, becomes `importing` once a join to its room from an invite by its sender
/// falls within 24 hours of it, then `imported`, or `expired` when its media can no longer be downloaded or
/// used. A newer bundle from the same inviter for the same room replaces the older one. Writes are bookkeeping
/// except the import's, which the merged sessions mark themselves.
///
/// The bundle's `EncryptedFile` carries the key that opens a file of room keys, so it is sealed like every other secret
/// the store keeps (`CryptoStateCodec` under the store's sealing key, bound to this table, column and row, A4), opened
/// only into a `PendingBundle` read for its import, and discarded (`file_form` 3, an empty blob) in the transaction that
/// marks the bundle imported or expired. A row written before version 14 holds it clear (`file_form` 1) until the owner's
/// first transaction seals it (`sealClearFiles`).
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
        let sealed = try CryptoStateCodec.seal(BundleFileSecret(file), at: fileLocation(room: room, inviter: inviter), in: txn)
        try txn.execute(BundleUpsert.upsert, Parameters(room, inviter, sealed, receivedAt.milliseconds), effect: .bookkeeping)
    }

    /// Seals the files a store written before version 14 holds clear (`file_form` 1), each bound to its row; runs in the
    /// owner's first transaction, so no clear key outlives the first ownership after the upgrade. Returns how many.
    @discardableResult
    package static func sealClearFiles(in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        let clear = try txn.query(ClearFileQuery.all, NoBindings())
        for row in clear {
            let sealed = try CryptoStateCodec.seal(BundleFileSecret(row.file), at: fileLocation(room: row.room, inviter: row.inviter), in: txn)
            try txn.execute(FileSeal.seal, Parameters(sealed, row.room, row.inviter), effect: .bookkeeping)
        }
        return clear.count
    }

    /// Where the sealed file of `inviter`'s bundle for `room` lives.
    static func fileLocation(room: RoomNid, inviter: UserNid) -> SealedLocation {
        SealedLocation(table: "pending_bundle", column: "file", rowKey: RowKey.integer(room.value) + RowKey.integer(inviter.value))
    }

    /// The bundle of a stored row, its file opened when the row holds one.
    private static func opened<Source: CryptoStateSource & ~Copyable>(_ row: StoredBundleRow, in source: borrowing Source)
        throws(StoreFailure) -> PendingBundle
    {
        let file: BundleFile
        switch row.form {
        case .clear:
            file = .held(row.file)
        case .sealed:
            let secret = try CryptoStateCodec.open(
                SealedBlob(bytes: row.file), as: BundleFileSecret.self, at: fileLocation(room: row.room, inviter: row.inviter), in: source)
            file = .held(secret.bytes)
        case .discarded:
            file = .discarded
        }
        return PendingBundle(
            room: row.room, roomId: row.roomId, inviter: row.inviter, inviterId: row.inviterId, file: file, receivedAt: row.receivedAt,
            state: row.state)
    }

    /// The bundle of `inviter` for `room`, if one is held.
    package static func bundle<Source: CryptoStateSource & ~Copyable>(room: RoomNid, inviter: UserNid, in source: borrowing Source)
        throws(StoreFailure) -> PendingBundle?
    {
        guard let row = try source.query(BundleQuery.one, Parameters(room, inviter)).first else {
            return nil
        }
        return try opened(row, in: source)
    }

    /// Every bundle accepted for import, oldest first: a handful at most, since a bundle is importing only between a
    /// qualifying join and the end of its import.
    package static func importing<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> [PendingBundle]
    {
        var bundles: [PendingBundle] = []
        for row in try source.query(ImportingQuery.all, NoBindings()) {
            bundles.append(try opened(row, in: source))
        }
        return bundles
    }

    /// Sets the state of the bundle of `inviter` for `room`; a bundle imported or expired has its file, and so its key,
    /// discarded in the same statement.
    package static func setState(_ state: BundleState, room: RoomNid, inviter: UserNid, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch state {
        case .stored, .importing:
            try txn.execute(StateUpdate.update, Parameters(state, room, inviter), effect: .bookkeeping)
        case .imported, .expired:
            try txn.execute(StateUpdate.settle, Parameters(state, room, inviter), effect: .bookkeeping)
        }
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

/// One received bundle, its file opened.
package struct PendingBundle: Sendable, Hashable {
    /// The room it is for.
    package let room: RoomNid
    /// Its room's ID.
    package let roomId: RoomId
    /// The inviter who sent it.
    package let inviter: UserNid
    /// The inviter's ID.
    package let inviterId: UserId
    /// Its `EncryptedFile` JSON, or that it was discarded.
    package let file: BundleFile
    /// When it arrived, by the homeserver's clock.
    package let receivedAt: ServerInstant
    /// Its state.
    package let state: BundleState
}

/// A bundle's `EncryptedFile` as the store holds it.
package enum BundleFile: Sendable, Hashable {
    /// The JSON, held until the bundle is imported or expired.
    case held([UInt8])
    /// Discarded with its key once the bundle was imported or expired.
    case discarded
}

/// `pending_bundle.file_form`: what a row's `file` holds.
enum BundleFileForm: Int64, PersistedCode, CaseIterable, Sendable {
    /// The JSON in clear, as a store before version 14 wrote it.
    case clear = 1
    /// The JSON sealed for its row.
    case sealed = 2
    /// Nothing: the bundle was imported or expired.
    case discarded = 3
}

/// The bundle file's bytes as sealed crypto state.
struct BundleFileSecret: CryptoStateValue {
    /// The `EncryptedFile` JSON.
    let bytes: [UInt8]

    /// A secret of `bytes`.
    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The bytes as they are.
    var cryptoState: SecretBytes { SecretBytes(bytes) }

    /// Restores the bytes; an empty file is a defect.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        let bytes = cryptoState.withSecretBytes { Array($0) }
        guard !bytes.isEmpty else {
            throw CryptoStateDecodingError.truncated
        }
        self.bytes = bytes
    }
}

/// One `pending_bundle` row with its file as stored.
private struct StoredBundleRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// Its ID.
    let roomId: RoomId
    /// The inviter.
    let inviter: UserNid
    /// Its ID.
    let inviterId: UserId
    /// The file column as stored.
    let file: [UInt8]
    /// When it arrived.
    let receivedAt: ServerInstant
    /// Its state.
    let state: BundleState
    /// What `file` holds.
    let form: BundleFileForm

    /// Decodes `room_nid, room_id, inviter_nid, user_id, file, received_at, state, file_form`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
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
        form = try row.code(BundleFileForm.self, 7)
    }
}

/// One row whose file is still clear.
private struct ClearFileRow: Sendable, SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The inviter.
    let inviter: UserNid
    /// The clear file.
    let file: [UInt8]

    /// Decodes `room_nid, inviter_nid, file`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        inviter = try row.userNid(1)
        file = try row.blob(2)
    }
}

/// The rows a store before version 14 left clear.
private enum ClearFileQuery: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = ClearFileRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, inviter_nid, file FROM pending_bundle WHERE file_form = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Seals one clear file.
private enum FileSeal: StoreStatement {
    /// The update.
    case seal

    /// The sealed file, room and inviter.
    typealias Bindings = Parameters<SealedBlob, RoomNid, UserNid>

    /// The SQL.
    var sql: StaticString { "UPDATE pending_bundle SET file = ?1, file_form = 2 WHERE room_nid = ?2 AND inviter_nid = ?3 AND file_form = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Stores or replaces a bundle.
private enum BundleUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Room, inviter, sealed file, received at.
    typealias Bindings = Parameters<RoomNid, UserNid, SealedBlob, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO pending_bundle (room_nid, inviter_nid, file, received_at, state, file_form) VALUES (?1, ?2, ?3, ?4, 1, 2)
        ON CONFLICT (room_nid, inviter_nid) DO UPDATE SET file = excluded.file, received_at = excluded.received_at, state = 1, file_form = 2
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
    typealias Row = StoredBundleRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT b.room_nid, r.room_id, b.inviter_nid, u.user_id, b.file, b.received_at, b.state, b.file_form FROM pending_bundle AS b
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
    typealias Row = StoredBundleRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT b.room_nid, r.room_id, b.inviter_nid, u.user_id, b.file, b.received_at, b.state, b.file_form FROM pending_bundle AS b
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

    /// The bundle imported or expired: its file discarded with the state.
    case settle

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .update: "UPDATE pending_bundle SET state = ?1 WHERE room_nid = ?2 AND inviter_nid = ?3"
        case .settle: "UPDATE pending_bundle SET state = ?1, file = x'', file_form = 3 WHERE room_nid = ?2 AND inviter_nid = ?3"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
