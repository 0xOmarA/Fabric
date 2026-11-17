package import FabricCore
internal import FabricCrypto
package import FabricStore

/// The repository of `retired_outbound` (module version 10, the audit's A-1): a room's replaced outbound session that some
/// device is still owed, with its sealed ratchet (for its signing key) and its sealed index-0 session key, so a late
/// share can still give that device the key from its recorded index after the room moved on to a new session.
///
/// `OutboundLifecycle` keeps a session here when it replaces one whose `key_share` rows still owe the key (`pending`, or
/// `withheldRetrying` after an `m.no_olm`) or that has deferred recipients; `ShareCompletion` serves it to exactly those
/// devices and discards it once nothing is owed; a session retired more than `bound` ago is discarded with its rows the
/// next time its room replaces a session.
///
/// ```swift
/// try RetiredOutboundStore.keep(stored, room: room, retiredAt: now, in: &txn)
/// if case .found(let retired) = try RetiredOutboundStore.session(id, in: txn) { ... }
/// ```
package enum RetiredOutboundStore {
    /// How long a retired session waits for its owed devices: a week of homeserver time, the longest a session lives.
    package static let bound = Duration.seconds(7 * 24 * 3_600)

    /// Keeps `session` of `room`, replaced at `retiredAt`.
    static func keep(_ session: StoredOutboundSession, retiredAt: ServerInstant, in txn: inout WriteTransaction) throws(StoreFailure) {
        let id = session.sessionId.value
        let state = try CryptoStateCodec.seal(session.state, at: stateLocation(of: id), in: txn)
        let initialKey = try CryptoStateCodec.seal(session.initialKey, at: initialKeyLocation(of: id), in: txn)
        try txn.execute(
            RetiredInsert.insert,
            Parameters(
                id, session.room, state, initialKey, session.createdAt.milliseconds, session.messages, session.rotation.encoded,
                session.sharedHistory, retiredAt.milliseconds),
            effect: .bookkeeping)
    }

    /// The retired session `session`, as an outbound session marked `retiring`.
    static func session<Source: CryptoStateSource & ~Copyable>(
        _ session: FabricCore.MegolmSessionId, in source: borrowing Source
    ) throws(StoreFailure) -> OutboundSessionLookup {
        guard let row = try source.query(RetiredBySession.read, session.rawValue).first else {
            return .confirmedAbsent
        }
        let state = try CryptoStateCodec.open(row.state, as: MegolmOutboundState.self, at: stateLocation(of: row.sessionId), in: source)
        let initialKey = try CryptoStateCodec.open(row.initialKey, as: MegolmSessionKey.self, at: initialKeyLocation(of: row.sessionId), in: source)
        guard state.sessionId.value == row.sessionId else {
            throw stateLocation(of: row.sessionId).corrupt()
        }
        return .found(
            StoredOutboundSession(
                room: row.room, state: state, initialKey: initialKey, createdAt: row.createdAt, messages: row.messages,
                rotation: row.rotation, retirement: .retiring, sharedHistory: row.sharedHistory, rowVersion: try Self.version()))
    }

    /// The IDs of `room`'s retired sessions, each with its replacement instant, oldest first.
    static func sessions<Source: CryptoStateSource & ~Copyable>(
        of room: RoomNid, in source: borrowing Source
    ) throws(StoreFailure) -> [RetiredSession] {
        try source.query(RetiredByRoom.read, room)
    }

    /// Discards the retired session `session` with the rows still kept for it.
    static func discard(_ session: FabricCore.MegolmSessionId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try KeyShareStore.deleteSession(session, room: room, in: &txn)
        try DeferredRecipientStore.deleteSession(session, room: room, in: &txn)
        try txn.execute(RetiredDelete.one, session.rawValue, effect: .bookkeeping)
    }

    /// Where a retired session's sealed ratchet lives.
    static func stateLocation(of session: String) -> SealedLocation {
        SealedLocation(table: "retired_outbound", column: "state", rowKey: RowKey.text(session))
    }

    /// Where a retired session's sealed index-0 key lives.
    static func initialKeyLocation(of session: String) -> SealedLocation {
        SealedLocation(table: "retired_outbound", column: "initial_key", rowKey: RowKey.text(session))
    }

    /// The row version a retired session reads as: it is never written again.
    private static func version() throws(StoreFailure) -> RowVersion {
        do {
            return try RowVersion(1)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "e2ee.retired_outbound row version"))
        }
    }
}

/// A retired session of a room and when it was replaced.
struct RetiredSession: Sendable, Equatable, SQLRowDecodable {
    /// The session.
    let session: FabricCore.MegolmSessionId
    /// When it was replaced, on the homeserver's clock.
    let retiredAt: ServerInstant

    /// Decodes `session_id, retired_at`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let session = try? FabricCore.MegolmSessionId(try row.text(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.session = session
        retiredAt = ServerInstant(milliseconds: try row.int64(1))
    }
}

/// One `retired_outbound` row with its secrets still sealed.
private struct RetiredRow: SQLRowDecodable, Sendable {
    /// The session ID.
    let sessionId: String
    /// The room.
    let room: RoomNid
    /// The sealed ratchet.
    let state: SealedBlob
    /// The sealed index-0 key.
    let initialKey: SealedBlob
    /// Created at.
    let createdAt: ServerInstant
    /// Messages encrypted.
    let messages: Int64
    /// The rotation snapshot.
    let rotation: RotationSettings
    /// The shared-history flag.
    let sharedHistory: SharedHistory

    /// Decodes `session_id, room_nid, state, initial_key, created_at, messages, rotation, shared_history`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        sessionId = try row.text(0)
        room = try row.roomNid(1)
        state = try row.sealed(2)
        initialKey = try row.sealed(3)
        createdAt = ServerInstant(milliseconds: try row.int64(4))
        messages = try row.count(5)
        do {
            rotation = try RotationSettings(encoded: try row.blob(6))
        } catch {
            throw row.failure(6, .outOfRange)
        }
        sharedHistory = try row.code(SharedHistory.self, 7)
    }
}

/// Reads one retired session.
private enum RetiredBySession: StoreQuery {
    /// By session.
    case read

    /// The session ID.
    typealias Bindings = String
    /// The row.
    typealias Row = RetiredRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT session_id, room_nid, state, initial_key, created_at, messages, rotation, shared_history
        FROM retired_outbound WHERE session_id = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Lists a room's retired sessions.
private enum RetiredByRoom: StoreQuery {
    /// By room.
    case read

    /// The room.
    typealias Bindings = RoomNid
    /// One session.
    typealias Row = RetiredSession

    /// The SQL.
    var sql: StaticString { "SELECT session_id, retired_at FROM retired_outbound WHERE room_nid = ? ORDER BY retired_at, session_id" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Keeps one retired session.
private enum RetiredInsert: StoreStatement {
    /// The insert.
    case insert

    /// Session, room, sealed state, sealed initial key, created at, messages, rotation bytes, shared history, retired at.
    typealias Bindings = Parameters<String, RoomNid, SealedBlob, SealedBlob, Int64, Int64, [UInt8], SharedHistory, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO retired_outbound
          (session_id, room_nid, state, initial_key, created_at, messages, rotation, shared_history, retired_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Discards one retired session.
private enum RetiredDelete: StoreStatement {
    /// By session.
    case one

    /// The session ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM retired_outbound WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
