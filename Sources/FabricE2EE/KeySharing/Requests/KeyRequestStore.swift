package import FabricCore
package import FabricStore
internal import FabricWork

/// The repository of `key_request` (EI 1.5, 1.22): Fabric's outgoing `m.room_key_request`s, one per session.
///
/// A request is outstanding while `pending` (waiting 10 s for the key to arrive by itself) or `sent`; it ends
/// `fulfilled` when a copy of the session arrives from any source, or `cancelled` when no own device can be
/// asked. A session that needs its key again later (a copy that starts too late) reopens its row with a new
/// request ID. A sent request stays outstanding after its intent stops waiting for the answer
/// (`RequestKeyKind.answerWait`): a device that answers later is still heard, but the window no longer says the key
/// is being asked for (`asking`), so every write here re-reads the session's waiting events. Only the first request is
/// shown as asking: the timer's later asks of the same session go on without the window saying so.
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
            RequestUpsert.upsert, Parameters(session.rawValue, requestID, room, intent.bytes),
            effect: try waitingRows(of: session, in: txn))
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
        try txn.execute(RequestStateUpdate.update, Parameters(state, session.rawValue), effect: try waitingRows(of: session, in: txn))
    }

    /// Ends the asking of the sent request `requestID` for `session` without ending the request: its intent let go of
    /// it, so the window shows the events' own reason again while a late answer is still accepted.
    static func stopAsking(_ session: MegolmSessionId, requestID: String, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            AskingEnd.end, Parameters(session.rawValue, requestID), effect: try waitingRows(of: session, in: txn))
    }

    /// Whether a message waiting on `session` is in a conversation on screen (its `undecryptable.priority` is focused,
    /// `RedecryptPriority.focused`): its request goes out at once, without the wait for the key to arrive by itself.
    static func shown(_ session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try txn.query(ShownProbe.probe, session.rawValue).first != nil
    }

    /// Whether `event`'s key is being asked for now (the snapshot's view): its session's first request is under way, or
    /// its session waits its turn in the bounded queue of fetched history (`HistoryKeyRequests`).
    package static func asking(for event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard let request = try snapshot.query(AskingQuery.byEvent, event).first, let intent = request.intent else {
            return try HistoryKeyRequests.queued(event, in: snapshot)
        }
        guard case .found(let header) = try IntentRecords.header(of: intent, in: snapshot) else {
            return false
        }
        return request.asks(while: header.state)
    }

    /// Whether `event`'s key is being asked for now (a projection's view inside a write transaction), as the snapshot's
    /// view says.
    package static func asking(for event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard let request = try txn.query(AskingQuery.byEvent, event).first, let intent = request.intent else {
            return try HistoryKeyRequests.queued(event, in: txn)
        }
        guard case .found(let header) = try IntentRecords.header(of: intent, in: txn) else {
            return false
        }
        return request.asks(while: header.state)
    }

    /// The decryption change of every event waiting on `session`, each at its own event, so the rows that show whether
    /// its key is being asked for are read again and no room is recounted whole.
    private static func waitingRows(of session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> StatementEffect
    {
        try waitingRows(of: [session.rawValue], in: txn)
    }

    /// The decryption change of every event waiting on one of `sessions` (their raw IDs), each at its own event.
    static func waitingRows(of sessions: [String], in txn: borrowing WriteTransaction) throws(StoreFailure) -> StatementEffect {
        var scopes = Set<DirtyScope>()
        for session in sessions {
            for row in try txn.query(WaitingRowsQuery.bySession, session) {
                guard case .interned(let room) = try txn.identifier(of: row.room), case .interned(let event) = try txn.identifier(of: row.event)
                else {
                    continue
                }
                scopes.insert(.event(room, event))
            }
        }
        return scopes.isEmpty ? .bookkeeping : .changes([.decryption: scopes])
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
    /// The key arrived after the request went out; its cancellation is owed to the other own devices
    /// (`KeyCancellations`), and becomes `fulfilled` once sent.
    case cancelling = 5

    /// Whether the request still waits for its key.
    package var isOutstanding: Bool {
        switch self {
        case .pending, .sent: true
        case .fulfilled, .cancelled, .cancelling: false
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

/// The request of an event's session and its intent, while it is outstanding.
private struct AskingRequest: SQLRowDecodable, Sendable {
    /// Where it stands.
    let state: RequestState
    /// The intent that asks for it, if one still does.
    let intent: IntentID?
    /// How many times the timer asked the session again (`KeyRequestRetries`).
    let asksAgain: Int64

    /// Decodes `state, intent_id, asks`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(RequestState.self, 0)
        do {
            intent = try row.optionalBlob(1).map { bytes throws(IdentifierLengthError) in try IntentID(bytes: bytes) }
        } catch {
            throw row.failure(1, .outOfRange)
        }
        asksAgain = try row.int64(2)
    }

    /// Whether the request is being asked for while its intent is in `state`: the session's first request, pending
    /// (waiting for the key to arrive by itself, about to ask) or sent and still awaiting the answer. An intent that ended,
    /// failed or was cancelled asks nothing, whatever the row still says; and the timer's later asks (1, 6 and 24 hours on)
    /// go on silently, so a message waits only through its first request and answer window and then says why it cannot be
    /// read (the lead's decision of 2026-11-17 on the owner's report: waiting ends), whatever brings its key later.
    func asks(while intent: IntentState) -> Bool {
        guard state.isOutstanding, asksAgain == 0 else {
            return false
        }
        switch intent {
        case .pending, .awaitingObservation, .parked: return true
        case .succeeded, .failed, .cancelled: return false
        }
    }
}

/// Reads the request of an event's session.
private enum AskingQuery: StoreQuery {
    /// By the waiting event.
    case byEvent

    /// The event.
    typealias Bindings = EventNid
    /// The request.
    typealias Row = AskingRequest

    /// The SQL: the session index of `key_request` from the event's `undecryptable` row.
    var sql: StaticString {
        """
        SELECT k.state, k.intent_id, k.asks FROM undecryptable AS u JOIN key_request AS k ON k.session_id = u.session_id
        WHERE u.event_nid = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One event waiting on a session.
private struct WaitingRow: SQLRowDecodable, Sendable {
    /// Its room.
    let room: RoomNid
    /// The event.
    let event: EventNid

    /// Decodes `room_nid, event_nid`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        do {
            event = try EventNid(try row.int64(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}

/// The events waiting on a session.
private enum WaitingRowsQuery: StoreQuery {
    /// By session.
    case bySession

    /// The session.
    typealias Bindings = String
    /// The event and its room.
    typealias Row = WaitingRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, event_nid FROM undecryptable WHERE session_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Ends the asking of a sent request.
private enum AskingEnd: StoreStatement {
    /// Clears the intent of the sent request with this session and request ID.
    case end

    /// The session and the request ID.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString { "UPDATE key_request SET intent_id = NULL WHERE session_id = ?1 AND request_id = ?2 AND state = 2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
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
        UPDATE key_request SET state = ?1, intent_id = CASE WHEN ?1 IN (3, 4, 5) THEN NULL ELSE intent_id END
        WHERE session_id = ?2
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether a message waiting on a session is in a conversation on screen.
private enum ShownProbe: StoreQuery {
    /// The probe.
    case probe

    /// The session.
    typealias Bindings = String
    /// One when one is.
    typealias Row = Int64

    /// The SQL: priority 1 is `RedecryptPriority.focused`.
    var sql: StaticString { "SELECT 1 FROM undecryptable WHERE session_id = ? AND priority = 1 LIMIT 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
