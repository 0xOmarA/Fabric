internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// The backup's copies of sessions whose owner the restore could not name (`backup_held_copy`): held until the first
/// message that asks for the session names its sender, when `DecryptionService` binds the copy to that sender and
/// decrypts the message, offline too.
///
/// A backup copy names the device that created its session, never the device's owner, and a session is stored only with
/// an owner, the user its messages must come from (`SenderVerdict`). The restore names the owner from a held copy of the
/// same session, a stored device with the copy's keys, or a message already waiting for the session
/// (`SessionAttribution`). A copy none of these names is no longer dropped: it is held here, still encrypted to the
/// backup key as the server answered it, so the order in which the restore and the message arrive never loses a key.
///
/// ```swift
/// try HeldBackupCopies.hold(session, version: v, room: nid, data: data, in: &txn)
/// if let held = try HeldBackupCopies.copy(of: session, in: txn) { ... }
/// ```
enum HeldBackupCopies {
    /// Holds the backup's `data` for `session`, filed under `room` in `version`, replacing an earlier copy of the same
    /// version.
    static func hold(
        _ session: MegolmSessionId, version: BackupVersion, room: RoomNid, data: KeyBackupData, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            HeldCopyWrite.upsert, Parameters(session.rawValue, version.rawValue, room, data.jsonValue().encoded()), effect: .bookkeeping)
    }

    /// The copy held for `session`, of any version, if one is.
    static func copy(of session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> HeldBackupCopy? {
        guard let row = try txn.query(HeldCopyQuery.bySession, session.rawValue).first else {
            return nil
        }
        guard let document = try? JSONDocument.parse(row.data), let data = try? KeyBackupData(json: document.root),
            let version = try? BackupVersion(row.version)
        else {
            throw .corruptRow(RowLocation(module: .e2ee, column: "backup_held_copy.data", defect: .outOfRange))
        }
        return HeldBackupCopy(version: version, room: row.room, data: data)
    }

    /// Drops every copy held for `session`.
    static func drop(_ session: MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(HeldCopyDelete.bySession, session.rawValue, effect: .bookkeeping)
    }

    /// Drops the copies, and the record of fetches asked, of every version but `version` (all of them when nil): called
    /// when the store records a new current version or that none exists. A copy opens only with the key of its own
    /// version and binds only while that version is current, so a copy of another version would never be read again.
    /// The held copies are therefore at most one per session of the current backup version.
    static func keepOnly(_ version: BackupVersion?, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(HeldCopyPrune.otherVersions, Parameters(version?.rawValue), effect: .bookkeeping)
        try txn.execute(AskedPrune.otherVersions, Parameters(version?.rawValue), effect: .bookkeeping)
    }

    /// How many copies are held (tests and diagnostics).
    static func count<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> Int64 {
        try source.query(HeldCopyCount.all, NoBindings()).first ?? 0
    }
}

/// One held copy.
struct HeldBackupCopy: Sendable {
    /// The backup version it came from.
    let version: BackupVersion
    /// The room it is filed under.
    let room: RoomNid
    /// The backup's copy, encrypted to the backup key.
    let data: KeyBackupData
}

/// One stored row.
private struct HeldCopyRow: SQLRowDecodable {
    /// The version.
    let version: String
    /// The room.
    let room: RoomNid
    /// The encoded copy.
    let data: [UInt8]

    /// Decodes `version, room_nid, data`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        version = try row.text(0)
        room = try row.roomNid(1)
        data = try row.blob(2)
    }
}

/// Holds one copy.
private enum HeldCopyWrite: StoreStatement {
    /// Insert or replace.
    case upsert

    /// The session, version, room and copy.
    typealias Bindings = Parameters<String, String, RoomNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO backup_held_copy (session_id, version, room_nid, data) VALUES (?, ?, ?, ?) ON CONFLICT (session_id, version) DO UPDATE SET room_nid = excluded.room_nid, data = excluded.data"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads the newest copy of one session.
private enum HeldCopyQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The row.
    typealias Row = HeldCopyRow

    /// The SQL.
    var sql: StaticString { "SELECT version, room_nid, data FROM backup_held_copy WHERE session_id = ? LIMIT 1" }

    /// Runs for every message whose session this Mac does not hold.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Drops the copies of one session.
private enum HeldCopyDelete: StoreStatement {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM backup_held_copy WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Counts the held copies.
private enum HeldCopyCount: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM backup_held_copy" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Drops the copies of every version but one.
private enum HeldCopyPrune: StoreStatement {
    /// Every version but the bound one, or all when it is NULL.
    case otherVersions

    /// The version kept, if any.
    typealias Bindings = Parameters<String?>

    /// The SQL.
    var sql: StaticString { "DELETE FROM backup_held_copy WHERE ?1 IS NULL OR version <> ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Drops the fetches asked of every version but one.
private enum AskedPrune: StoreStatement {
    /// Every version but the bound one, or all when it is NULL.
    case otherVersions

    /// The version kept, if any.
    typealias Bindings = Parameters<String?>

    /// The SQL.
    var sql: StaticString { "DELETE FROM backup_fetch_asked WHERE ?1 IS NULL OR version <> ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
