import FabricCore
import FabricE2EE
import FabricStore
import FabricWork

/// Reads and writes of the encryption tests that stand in for other subsystems or for time: identity pins the
/// trust graph (W7.3) will write, a device list's validation moved back in time, a corrupted session row, and the
/// shares and intents a test inspects.
enum EncryptionInspection {
    /// Pins `user`'s stored master key as verified, as a completed verification leaves it (EI 1.23).
    static func pinVerified(_ user: UserId, in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(PinWrite.verifyStored, try txn.intern(user), effect: .changes([.trust: [.user(user)]]))
        }
    }

    /// Records that `user`'s verified identity changed to the stored master key, as the trust graph does when a
    /// query brings a new master key (EI 1.23).
    static func pinVerifiedThenChanged(_ user: UserId, in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(PinWrite.changeToStored, try txn.intern(user), effect: .changes([.trust: [.user(user)]]))
        }
    }

    /// Moves `user`'s list validation `days` days back, as that much homeserver time passing without a query
    /// does.
    static func ageListValidation(of user: UserId, byDays days: Int64, in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                ValidationAge.back, Parameters(days * 86_400_000, try txn.intern(user)), effect: .changes([.trust: [.user(user)]]))
        }
    }

    /// Marks `user`'s list dirty, as `device_lists.changed` does, so the query loop asks again.
    static func markDirty(_ user: UserId, device: EncryptionDevice) async throws {
        let tracker = DeviceTracker(creator: IntentCreator(kinds: device.kinds))
        try await device.store.write { txn throws(StoreFailure) in _ = try tracker.markDirty([user], in: &txn) }
    }

    /// Overwrites the sealed ratchet of `room`'s outbound session with bytes that do not authenticate.
    static func corruptOutboundSession(of room: RoomId, in store: E2EEStore) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(CorruptOutbound.state, try txn.intern(room), effect: .bookkeeping)
        }
    }

    /// The share states of `session` by device ID.
    static func shares(of session: OutboundSessionRef, in store: E2EEStore) async throws -> [String: Int64] {
        try await store.read { txn throws(StoreFailure) in
            Dictionary(uniqueKeysWithValues: try txn.query(ShareStates.ofSession, session.sessionId.rawValue).map { ($0.device, $0.state) })
        }
    }

    /// The batch carrying the share of `session` to `device`, when it is encrypted or sent.
    static func batch(of session: OutboundSessionRef, device: String, in store: E2EEStore) async throws -> IntentID? {
        try await store.read { txn throws(StoreFailure) in
            try txn.query(ShareBatch.ofDevice, Parameters(session.sessionId.rawValue, device)).first?.batch
        }
    }

    /// The frozen request of the to-device intent `batch`, if it froze one.
    static func frozen(_ batch: IntentID, in store: E2EEStore) async throws -> FrozenToDevice? {
        try await store.read { snapshot throws(StoreFailure) in
            guard case .found(let payload) = try IntentRecords.payload(of: batch, as: SendToDeviceKind.self, in: snapshot),
                case .frozen(let frozen) = payload.stage
            else {
                return nil
            }
            return frozen
        }
    }
}

/// Writes of identity pins.
private enum PinWrite: StoreStatement {
    /// Inserts or replaces a verified pin of the stored master key.
    case verifyStored
    /// Moves a verified pin to `verifiedThenChanged` with the stored master key as the new one.
    case changeToStored

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .verifyStored:
            """
            INSERT OR REPLACE INTO identity_pin (user_nid, master_key, state, previous_key)
            SELECT user_nid, public_key, 2, NULL FROM cross_signing_key WHERE user_nid = ?1 AND usage = 1
            """
        case .changeToStored:
            """
            UPDATE identity_pin SET state = 4, previous_key = master_key,
              master_key = (SELECT public_key FROM cross_signing_key WHERE user_nid = ?1 AND usage = 1)
            WHERE user_nid = ?1
            """
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Moves a list validation back.
private enum ValidationAge: StoreStatement {
    /// The update.
    case back

    /// Milliseconds and user.
    typealias Bindings = Parameters<Int64, UserNid>

    /// The SQL.
    var sql: StaticString { "UPDATE tracked_user SET validated_at = validated_at - ? WHERE user_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Corrupts an outbound session's sealed ratchet.
private enum CorruptOutbound: StoreStatement {
    /// The update.
    case state

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "UPDATE outbound_megolm SET state = zeroblob(64) WHERE room_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One share's device and state.
struct ShareStateRow: Sendable, SQLRowDecodable {
    /// The device ID.
    let device: String
    /// The state code.
    let state: Int64

    /// Decodes `device_id, state`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        device = try row.text(0)
        state = try row.int64(1)
    }
}

/// Reads one session's share states.
private enum ShareStates: StoreQuery {
    /// By session.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// One share.
    typealias Row = ShareStateRow

    /// The SQL.
    var sql: StaticString { "SELECT device_id, state FROM key_share WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One share's batch.
struct ShareBatchRow: Sendable, SQLRowDecodable {
    /// The intent.
    let batch: IntentID

    /// Decodes `batch_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            batch = try IntentID(bytes: try row.blob(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
    }
}

/// Reads one share's batch.
private enum ShareBatch: StoreQuery {
    /// By session and device.
    case ofDevice

    /// Session and device.
    typealias Bindings = Parameters<String, String>
    /// The batch.
    typealias Row = ShareBatchRow

    /// The SQL.
    var sql: StaticString { "SELECT batch_id FROM key_share WHERE session_id = ? AND device_id = ? AND batch_id IS NOT NULL" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
