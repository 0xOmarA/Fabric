internal import FabricCore
internal import FabricStore

/// Whether a request of an intent whose bytes are frozen may have left this Mac (`intent_transmission`, work schema
/// version 3), so a cancel tells "nothing of it can have reached the server" from "it may have been delivered" by
/// committed data, never by memory or timing (backbone 4.4, attack R2-INTEGRITY-09).
///
/// | Row | Meaning | Written |
/// |-----|---------|---------|
/// | none | a request of it may have reached the server (or the intent is not frozen) | the row is deleted |
/// | `armed` (1) | every earlier attempt provably never left; the one about to go out, or going out, is unproven | in the transaction that freezes the bytes, and before a retry of a `clear` intent |
/// | `clear` (0) | every attempt so far ended before any byte of its request was written | when an attempt fails with `RemoteFailure.notSent` |
///
/// A retry finds `armed` only when the previous attempt's end was never recorded (a crash, a handover, a stop): that
/// attempt may have left, so the row goes. Any recorded end other than `notSent` (an answer, a rejection, an unknown
/// outcome, a rate limit) also deletes it. `IntentControl.cancel` removes a frozen intent only while its row is `clear`.
/// Only the transmission of an intent whose kind freezes bytes before a remote step is tracked; every other intent has
/// no row and is never read here except by a cancel.
enum IntentTransmission {
    /// The stored state.
    enum State: Int64, Sendable {
        /// Nothing left this Mac.
        case clear = 0
        /// The request about to go out, or going out, is unproven.
        case armed = 1
    }

    /// The row of `id` in a snapshot, `nil` when it has none.
    static func state(of id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> State? {
        try state(rows: snapshot.query(IntentTransmissionQuery.byID, id.bytes))
    }

    /// The row of `id`, `nil` when it has none.
    static func state(of id: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> State? {
        try state(rows: txn.query(IntentTransmissionQuery.byID, id.bytes))
    }

    /// Whether a cancel may remove the frozen intent `id`: no request of it can have reached the server.
    static func nothingLeft(_ id: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try state(of: id, in: txn) == .clear
    }

    /// Writes `state` for `id`.
    static func set(_ state: State, for id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IntentTransmissionStatement.upsert, Parameters(id.bytes, state.rawValue), effect: .bookkeeping)
    }

    /// Deletes the row of `id`: a request of it may have left, or the intent is gone.
    static func forget(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IntentTransmissionDeleteStatement.byID, id.bytes, effect: .bookkeeping)
    }

    /// Records how an attempt of `id` ended: `notSent` keeps an `armed` row as `clear`; anything else deletes the row.
    static func attemptEnded(_ id: IntentID, notSent: Bool, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch (try state(of: id, in: txn), notSent) {
        case (.armed, true):
            try set(.clear, for: id, in: &txn)
        case (.armed, false), (.clear, false):
            try forget(id, in: &txn)
        case (.clear, true), (nil, _):
            break
        }
    }

    /// The state the stored rows name; a value outside the table's check is a corrupt row.
    private static func state(rows: [Int64]) throws(StoreFailure) -> State? {
        guard let raw = rows.first else {
            return nil
        }
        guard let state = State(rawValue: raw) else {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent_transmission.state", defect: .outOfRange))
        }
        return state
    }
}

/// Reads `intent_transmission`.
enum IntentTransmissionQuery: StoreQuery {
    /// The state of one intent's row.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// The stored state.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT state FROM intent_transmission WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Writes one row of `intent_transmission`.
enum IntentTransmissionStatement: StoreStatement {
    /// Inserts or replaces one intent's row.
    case upsert

    /// The intent ID and the state.
    typealias Bindings = Parameters<[UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO intent_transmission (intent_id, state) VALUES (?, ?) ON CONFLICT (intent_id) DO UPDATE SET state = excluded.state"
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes one row of `intent_transmission`.
enum IntentTransmissionDeleteStatement: StoreStatement {
    /// Deletes one intent's row.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent_transmission WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
