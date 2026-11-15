internal import FabricCore
internal import FabricCrypto
internal import FabricStore

/// The sessions of an imported key file whose owner the import could not name (`import_held_copy`): held, sealed like a
/// stored session, until the first message that asks for the session names its sender, when `DecryptionService` binds
/// the copy to that sender and decrypts the message, offline too.
///
/// A key file names the device that created each session, never its owner, and a session is stored only with an owner
/// (`SenderVerdict`). The import names the owner from a stored device with the copy's keys, or a message already
/// waiting for the session (`SessionAttribution`); a copy neither names is held here instead of being dropped. A copy
/// that names no signing key is never held: nothing could bind it, and the import refuses it.
///
/// ```swift
/// switch try HeldImportCopies.hold(copy, room: nid, in: &txn) { case .held: ...; case .alreadyHeld: ... }
/// if let held = try HeldImportCopies.copy(of: session, in: txn) { ... }
/// ```
enum HeldImportCopies {
    /// Holds `copy`, filed under `room`, unless a copy of the same session that starts no later is held already, which
    /// it then keeps: importing a file twice, or an older file after a newer one, never replaces a better copy.
    static func hold(_ copy: SessionKeyCopy, claimed: Ed25519PublicKey, room: RoomNid, in txn: inout WriteTransaction)
        throws(StoreFailure) -> ImportHoldOutcome
    {
        let firstIndex = Int64(copy.state.firstKnownIndex.value)
        if let held = try txn.query(HeldImportFirstIndex.bySession, copy.session.rawValue).first, held <= firstIndex {
            return .alreadyHeld
        }
        let ratchet = try CryptoStateCodec.seal(copy.state, at: location(of: copy.session), in: txn)
        try txn.execute(
            HeldImportWrite.upsert,
            Parameters(copy.session.rawValue, room, copy.senderKey.bytes, claimed.bytes, firstIndex, copy.sharedHistory, ratchet),
            effect: .bookkeeping)
        return .held
    }

    /// The copy held for `session`, if one is.
    static func copy(of session: FabricCore.MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> HeldImportCopy? {
        guard let row = try txn.query(HeldImportQuery.bySession, session.rawValue).first else {
            return nil
        }
        let state = try CryptoStateCodec.open(row.ratchet, as: MegolmInboundState.self, at: location(of: session), in: txn)
        return HeldImportCopy(room: row.room, senderKey: row.senderKey, claimed: row.claimed, sharedHistory: row.sharedHistory, state: state)
    }

    /// Drops the copy held for `session`.
    static func drop(_ session: FabricCore.MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(HeldImportDelete.bySession, session.rawValue, effect: .bookkeeping)
    }

    /// Where the ratchet of `session`'s held copy is sealed.
    private static func location(of session: FabricCore.MegolmSessionId) -> SealedLocation {
        SealedLocation(table: "import_held_copy", column: "ratchet", rowKey: RowKey.text(session.rawValue))
    }
}

/// What holding one imported copy did.
enum ImportHoldOutcome: Sendable, Equatable {
    /// The copy is held, new or starting earlier than the one held before.
    case held
    /// A copy starting no later was held already and stays.
    case alreadyHeld
}

/// One held copy. Unloggable: it holds the ratchet.
struct HeldImportCopy: Sendable, CustomReflectable {
    /// The room it is filed under.
    let room: RoomNid
    /// The creating device's identity key, as the file names it.
    let senderKey: Curve25519PublicKey
    /// The creating device's signing key, as the file names it.
    let claimed: Ed25519PublicKey
    /// Whether the keys may be shared with later joiners.
    let sharedHistory: SharedHistory
    /// The ratchet.
    let state: MegolmInboundState

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    var customMirror: Mirror { Mirror(self, children: []) }
}

/// One stored row.
private struct HeldImportRow: SQLRowDecodable {
    /// The room.
    let room: RoomNid
    /// The creating device's identity key.
    let senderKey: Curve25519PublicKey
    /// The creating device's signing key.
    let claimed: Ed25519PublicKey
    /// The shared-history flag.
    let sharedHistory: SharedHistory
    /// The sealed ratchet.
    let ratchet: SealedBlob

    /// Decodes `room_nid, sender_curve, claimed_ed25519, shared_history, ratchet`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        senderKey = try row.curve25519(1)
        claimed = try row.ed25519(2)
        sharedHistory = try row.code(SharedHistory.self, 3)
        ratchet = try row.sealed(4)
    }
}

/// Holds one copy.
private enum HeldImportWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// The session, room, keys, first index, shared-history flag and sealed ratchet.
    typealias Bindings = Parameters<String, RoomNid, [UInt8], [UInt8], Int64, SharedHistory, SealedBlob>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO import_held_copy (session_id, room_nid, sender_curve, claimed_ed25519, first_index, shared_history, ratchet) VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT (session_id) DO UPDATE SET room_nid = excluded.room_nid, sender_curve = excluded.sender_curve, claimed_ed25519 = excluded.claimed_ed25519, first_index = excluded.first_index, shared_history = excluded.shared_history, ratchet = excluded.ratchet"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one session's held copy.
private enum HeldImportQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The row.
    typealias Row = HeldImportRow

    /// The SQL.
    var sql: StaticString {
        "SELECT room_nid, sender_curve, claimed_ed25519, shared_history, ratchet FROM import_held_copy WHERE session_id = ?"
    }

    /// Runs for every message whose session this Mac does not hold.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads the first index of one session's held copy.
private enum HeldImportFirstIndex: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The first index.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT first_index FROM import_held_copy WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Drops one session's held copy.
private enum HeldImportDelete: StoreStatement {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM import_held_copy WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
