package import FabricCore
package import FabricStore
internal import FabricWork

/// The repository of `incoming_request` (EI 1.5, 1.16, 1.22): room-key and secret requests from this account's
/// other devices, recorded inside the batch and answered later by the key-sharing job.
///
/// Recording is all the batch does, so a backlog of thousands of requests costs one keyed upsert each and
/// never delays the room keys of the same batch; a cancellation closes the matching open request before any
/// answer is built, so a request and its cancellation collapse to nothing (element-desktop#1571). A request
/// re-delivered after its cancellation stays cancelled.
///
/// An answer sent over Olm counts as given only once it left (the audit's S-5): the answering job records the request
/// `answering` with the to-device intent that carries the answer (`answering`), the intent's send marks it `answered`
/// (`delivered`), and one that ended without sending it (no Olm session to the requester, the requester no longer
/// trusted when it was to leave, the intent failed) leaves it `undelivered` (`sweepUndelivered`), which the same request
/// delivered again opens again. A cancellation that arrives while the request is answering closes it, and the send then
/// carries nothing (`isCancelledAnswer`).
///
/// ```swift
/// try IncomingRequestStore.open(requester: device, requestID: id, kind: .roomKey, subject: sessionBytes, in: &txn)
/// try IncomingRequestStore.cancel(requester: device, requestID: id, kind: .roomKey, in: &txn)
/// ```
package enum IncomingRequestStore {
    /// Records an open request; a request already recorded (open or not) is left as it is.
    package static func open(
        requester: DeviceId, requestID: String, kind: IncomingRequestKind, subject: [UInt8], in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            RequestInsert.insert, Parameters(requester.rawValue, requestID, kind, subject), effect: .bookkeeping)
    }

    /// Cancels the open request `requestID` of `requester`; a closed request changes nothing, and a request
    /// not seen yet is recorded as cancelled so its late arrival never opens it.
    package static func cancel(
        requester: DeviceId, requestID: String, kind: IncomingRequestKind, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(RequestCancel.cancel, Parameters(requester.rawValue, requestID, kind), effect: .bookkeeping)
    }

    /// Records that `batch`, a to-device intent created in this transaction, carries the answer to the open request
    /// `requestID` of `requester`.
    static func answering(requester: DeviceId, requestID: String, batch: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RequestAnswering.mark, Parameters(batch.bytes, requester.rawValue, requestID), effect: .bookkeeping)
    }

    /// The answer `batch` carries left: its request is answered.
    static func delivered(batch: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RequestDelivered.mark, batch.bytes, effect: .bookkeeping)
    }

    /// Whether `batch` carries the answer to a request cancelled since it was queued: the send then carries nothing.
    static func isCancelledAnswer<Source: CryptoStateSource & ~Copyable>(batch: IntentID, in source: borrowing Source) throws(StoreFailure) -> Bool {
        try source.query(CancelledAnswer.probe, batch.bytes).first ?? 0 > 0
    }

    /// Whether a request is still answering though its intent ended without the answer leaving.
    static func hasUndelivered(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        for row in try snapshot.query(AnsweringRows.all, NoBindings()) {
            if try snapshot.query(LiveIntentProbe.probe, row.batch).first ?? 0 == 0 {
                return true
            }
        }
        return false
    }

    /// Marks every request whose answering intent ended without the answer leaving `undelivered`; returns how many.
    @discardableResult
    static func sweepUndelivered(in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        var swept = 0
        for row in try txn.query(AnsweringRows.all, NoBindings()) {
            if try txn.query(LiveIntentProbe.probe, row.batch).first ?? 0 == 0 {
                try txn.execute(UndeliveredMark.mark, Parameters(row.requester, row.requestID), effect: .bookkeeping)
                swept += 1
            }
        }
        return swept
    }

    /// How many requests are in `state`.
    package static func count<Source: CryptoStateSource & ~Copyable>(
        in state: IncomingState, in source: borrowing Source
    ) throws(StoreFailure) -> Int64 {
        try source.query(RequestCount.byState, state).first ?? 0
    }
}

/// `incoming_request.kind`: what an incoming request asks for.
package enum IncomingRequestKind: Int64, PersistedCode, CaseIterable, Sendable {
    /// A Megolm session's key (`m.room_key_request`); the subject is the session ID.
    case roomKey = 1
    /// A secret (`m.secret.request`); the subject is the secret's name.
    case secret = 2
}

/// `incoming_request.state`: where an incoming request stands.
package enum IncomingState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Waiting for an answer.
    case open = 1
    /// Answered.
    case answered = 2
    /// Refused by the sharing rules.
    case refused = 3
    /// Cancelled by the requester before an answer.
    case cancelled = 4
    /// An answer is on its way (`incoming_request.answer_batch`) and has not left yet.
    case answering = 5
    /// The answer's intent ended without it leaving; the request delivered again opens again.
    case undelivered = 6
}

/// Records a request.
private enum RequestInsert: StoreStatement {
    /// The insert.
    case insert

    /// Requester, request ID, kind and subject.
    typealias Bindings = Parameters<String, String, IncomingRequestKind, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO incoming_request (requester, request_id, kind, subject, state) VALUES (?, ?, ?, ?, 1)
        ON CONFLICT (requester, request_id) DO UPDATE SET state = 1, answer_batch = NULL WHERE state = 6
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Cancels a request.
private enum RequestCancel: StoreStatement {
    /// The update.
    case cancel

    /// Requester, request ID and kind.
    typealias Bindings = Parameters<String, String, IncomingRequestKind>

    /// The SQL; a cancellation that arrives first records the request as cancelled with an empty subject, so
    /// the request itself never opens.
    var sql: StaticString {
        """
        INSERT INTO incoming_request (requester, request_id, kind, subject, state) VALUES (?1, ?2, ?3, x'', 4)
        ON CONFLICT (requester, request_id) DO UPDATE SET state = 4 WHERE state IN (1, 5)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Counts requests by state.
private enum RequestCount: StoreQuery {
    /// The count.
    case byState

    /// The state.
    typealias Bindings = IncomingState
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM incoming_request WHERE state = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records an answer on its way.
private enum RequestAnswering: StoreStatement {
    /// The update.
    case mark

    /// The intent, requester and request ID.
    typealias Bindings = Parameters<[UInt8], String, String>

    /// The SQL.
    var sql: StaticString {
        "UPDATE incoming_request SET state = 5, answer_batch = ?1 WHERE requester = ?2 AND request_id = ?3 AND state = 1"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks an answer delivered.
private enum RequestDelivered: StoreStatement {
    /// The update.
    case mark

    /// The intent.
    typealias Bindings = [UInt8]

    /// The SQL; a request cancelled meanwhile stays cancelled.
    var sql: StaticString { "UPDATE incoming_request SET state = 2, answer_batch = NULL WHERE answer_batch = ?1 AND state = 5" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether an intent's answer was cancelled.
private enum CancelledAnswer: StoreQuery {
    /// The probe.
    case probe

    /// The intent.
    typealias Bindings = [UInt8]
    /// 1 when cancelled.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM incoming_request WHERE answer_batch = ?1 AND state = 4" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// One answering request with the intent carrying its answer.
private struct AnsweringRow: Sendable, SQLRowDecodable {
    /// The requesting device.
    let requester: String
    /// The request ID.
    let requestID: String
    /// The intent's ID bytes.
    let batch: [UInt8]

    /// Decodes `requester, request_id, answer_batch`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        requester = try row.text(0)
        requestID = try row.text(1)
        batch = try row.blob(2)
    }
}

/// The answering requests.
private enum AnsweringRows: StoreQuery {
    /// All of them.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One request.
    typealias Row = AnsweringRow

    /// The SQL.
    var sql: StaticString { "SELECT requester, request_id, answer_batch FROM incoming_request WHERE state = 5 AND answer_batch IS NOT NULL" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Whether an intent is live: pending, running or parked.
private enum LiveIntentProbe: StoreQuery {
    /// The probe.
    case probe

    /// The intent's ID bytes.
    typealias Bindings = [UInt8]
    /// 1 when live.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE intent_id = ?1 AND state IN (1, 2, 3)" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Marks one answering request undelivered.
private enum UndeliveredMark: StoreStatement {
    /// The update.
    case mark

    /// Requester and request ID.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString { "UPDATE incoming_request SET state = 6, answer_batch = NULL WHERE requester = ?1 AND request_id = ?2 AND state = 5" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
