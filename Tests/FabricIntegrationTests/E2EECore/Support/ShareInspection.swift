import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore

/// Writes and reads of the key-share outbox and Olm sessions that the channel-repair tests set up and check,
/// standing in for the encryption service of a later package.
enum ShareInspection {
    /// Creates an active outbound Megolm session for `room` and records its key as sent to `device` of `user`
    /// from message index `fromIndex`, as a completed share leaves it.
    static func recordSentShare(room: RoomId, to user: UserId, device: DeviceId, fromIndex: Int64, in store: E2EEStore) async throws {
        let session = try Megolm.newOutbound()
        let key = try Megolm.sessionKey(session)
        let rotation = try RotationSettings(periodMilliseconds: 604_800_000, messageLimit: 100)
        try await store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let userNid = try txn.intern(user)
            _ = try OutboundMegolmStore.create(
                NewOutboundSession(
                    room: roomNid, state: session, initialKey: key, createdAt: ServerInstant(milliseconds: 1),
                    rotation: rotation, sharedHistory: .notShared),
                in: &txn)
            try txn.execute(
                ShareInsert.sent, Parameters(session.sessionId.value, userNid, device.rawValue, fromIndex, IntentID.random().bytes),
                effect: .bookkeeping)
        }
    }

    /// The state and first index of every share to `device` of `user`.
    static func shares(to user: UserId, device: DeviceId, in store: E2EEStore) async throws -> [ShareRow] {
        try await store.read { txn throws(StoreFailure) in
            guard case .interned(let nid) = try txn.lookup(user) else {
                return []
            }
            return try txn.query(ShareQuery.byDevice, Parameters(nid, device.rawValue))
        }
    }

    /// Deletes every Olm session, as a lost or corrupted session table leaves the store.
    static func deleteOlmSessions(in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in try txn.execute(SessionWipe.all, NoBindings(), effect: .bookkeeping) }
    }

    /// The Olm sessions with the device whose identity key is `peer`.
    static func sessions(with peer: Curve25519PublicKey, in store: E2EEStore) async throws -> [OlmOrigin] {
        try await store.read { txn throws(StoreFailure) in try OlmSessionStore.sessions(with: peer, in: txn).map(\.origin) }
    }
}

/// One share's state and first index.
struct ShareRow: Sendable, Equatable, SQLRowDecodable {
    /// `key_share.state`: 1 pending, 2 encrypted, 3 sent.
    let state: Int64
    /// `key_share.from_index`.
    let fromIndex: Int64

    /// A row from its values.
    init(state: Int64, fromIndex: Int64) {
        self.state = state
        self.fromIndex = fromIndex
    }

    /// Decodes `state, from_index`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.int64(0)
        fromIndex = try row.int64(1)
    }
}

/// Inserts a sent share.
private enum ShareInsert: StoreStatement {
    /// State `sent`.
    case sent

    /// Session, user, device, first index and the carrying batch.
    typealias Bindings = Parameters<String, UserNid, String, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO key_share (session_id, user_nid, device_id, state, from_index, batch_id, withheld_code) VALUES (?, ?, ?, 3, ?, ?, NULL)"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one device's shares.
private enum ShareQuery: StoreQuery {
    /// By user and device.
    case byDevice

    /// User and device.
    typealias Bindings = Parameters<UserNid, String>
    /// The rows.
    typealias Row = ShareRow

    /// The SQL.
    var sql: StaticString { "SELECT state, from_index FROM key_share WHERE user_nid = ? AND device_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Deletes every Olm session.
private enum SessionWipe: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM olm_session" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
