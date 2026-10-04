package import FabricCore
package import FabricStore

/// The repository of `incoming_request` (EI 1.5, 1.16, 1.22): room-key and secret requests from this account's
/// other devices, recorded inside the batch and answered later by the key-sharing job.
///
/// Recording is all the batch does, so a backlog of thousands of requests costs one keyed upsert each and
/// never delays the room keys of the same batch; a cancellation closes the matching open request before any
/// answer is built, so a request and its cancellation collapse to nothing (element-desktop#1571). A request
/// re-delivered after its cancellation stays cancelled.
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
        ON CONFLICT (requester, request_id) DO NOTHING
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
        ON CONFLICT (requester, request_id) DO UPDATE SET state = 4 WHERE state = 1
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
