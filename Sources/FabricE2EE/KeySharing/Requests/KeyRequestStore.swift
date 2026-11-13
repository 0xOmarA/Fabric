package import FabricCore
package import FabricStore
internal import FabricWork

/// The repository of `key_request` (EI 1.5, 1.22): Fabric's outgoing `m.room_key_request`s, one per session.
///
/// A request is outstanding while `pending` (waiting 10 s for the key to arrive by itself) or `sent`; it ends
/// `fulfilled` when a copy of the session arrives from any source, or `cancelled` when no own device can be
/// asked. A session that needs its key again later (a copy that starts too late) reopens its row with a new
/// request ID.
///
/// ```swift
/// switch try KeyRequestStore.request(for: session, in: txn) { case .found(let request): ...; case .confirmedAbsent: ... }
/// ```
package enum KeyRequestStore {
    /// Opens a pending request for `session` of `room` with `requestID`, driven by `intent`, replacing the
    /// session's previous request; `KeyRequests.ensure` decides whether the previous one still stands.
    static func open(
        _ session: MegolmSessionId, room: RoomNid, requestID: String, intent: IntentID, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            RequestUpsert.upsert, Parameters(session.rawValue, requestID, room, intent.bytes), effect: .bookkeeping)
    }

    /// The request for `session`.
    package static func request<Source: CryptoStateSource & ~Copyable>(for session: MegolmSessionId, in source: borrowing Source)
        throws(StoreFailure) -> KeyRequestLookup
    {
        guard let row = try source.query(RequestQuery.bySession, session.rawValue).first else {
            return .confirmedAbsent
        }
        return .found(row)
    }

    /// Every request row, in request ID order (the security pane's diagnostics and tests).
    package static func all<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> [StoredKeyRequest] {
        try source.query(EveryRequestQuery.all, NoBindings())
    }

    /// Moves the request for `session` to `state`.
    static func setState(_ state: RequestState, of session: MegolmSessionId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(RequestStateUpdate.update, Parameters(state, session.rawValue), effect: .bookkeeping)
    }
}

/// `key_request.state`: where an outgoing key request stands (EI 1.5).
package enum RequestState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Waiting for the key to arrive by itself before asking.
    case pending = 1
    /// Sent to the own cross-signed devices.
    case sent = 2
    /// The key arrived.
    case fulfilled = 3
    /// Ended without an answer (no device could be asked).
    case cancelled = 4

    /// Whether the request still waits for its key.
    var isOutstanding: Bool {
        switch self {
        case .pending, .sent: true
        case .fulfilled, .cancelled: false
        }
    }
}

/// What a transaction knows about one session's key request.
package enum KeyRequestLookup: Sendable, Equatable {
    /// The request.
    case found(StoredKeyRequest)
    /// No request was ever made for the session.
    case confirmedAbsent
}

/// One outgoing key request.
package struct StoredKeyRequest: SQLRowDecodable, Sendable, Equatable {
    /// The request ID its cancellation repeats.
    package let requestID: String
    /// The room of the session.
    package let room: RoomNid
    /// Where it stands.
    package let state: RequestState
    /// The `e2ee.requestKey` intent that asks for it while it is pending or sent; none once it ended.
    package let intent: IntentID?

    /// Decodes `request_id, room_nid, state, intent_id`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        requestID = try row.text(0)
        room = try row.roomNid(1)
        state = try row.code(RequestState.self, 2)
        do {
            intent = try row.optionalBlob(3).map { bytes throws(IdentifierLengthError) in try IntentID(bytes: bytes) }
        } catch {
            throw row.failure(3, .outOfRange)
        }
    }
}

/// Reads one session's request.
private enum RequestQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The request.
    typealias Row = StoredKeyRequest

    /// The SQL.
    var sql: StaticString { "SELECT request_id, room_nid, state, intent_id FROM key_request WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Every request row.
private enum EveryRequestQuery: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// The request.
    typealias Row = StoredKeyRequest

    /// The SQL.
    var sql: StaticString { "SELECT request_id, room_nid, state, intent_id FROM key_request ORDER BY request_id" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Opens or reopens one session's request.
private enum RequestUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// Session, request ID, room and intent.
    typealias Bindings = Parameters<String, String, RoomNid, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO key_request (session_id, request_id, room_nid, state, intent_id) VALUES (?1, ?2, ?3, 1, ?4)
        ON CONFLICT (session_id) DO UPDATE SET
          request_id = excluded.request_id, room_nid = excluded.room_nid, state = 1, intent_id = excluded.intent_id
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Moves one request to a state; an ended request clears its intent.
private enum RequestStateUpdate: StoreStatement {
    /// The update.
    case update

    /// State and session.
    typealias Bindings = Parameters<RequestState, String>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE key_request SET state = ?1, intent_id = CASE WHEN ?1 IN (3, 4) THEN NULL ELSE intent_id END
        WHERE session_id = ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
