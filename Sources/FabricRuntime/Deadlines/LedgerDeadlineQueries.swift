package import FabricCore
internal import FabricNotify
package import FabricStore
internal import os

/// An open ring's end.
struct RingEndRow: Sendable, SQLRowDecodable {
    /// The room nid.
    let room: Int64
    /// The call.
    let callId: String
    /// The end on the homeserver's clock, absent when its basis is unknown (the ring then ends at once).
    let endsAt: ServerInstant?

    /// Decodes `room_nid, call_id, ends_at`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.int64(0)
        callId = try row.text(1)
        endsAt = try row.optionalInt64(2).map(ServerInstant.init(milliseconds:))
    }
}

/// A shown alert's expiry.
struct AlertExpiryRow: Sendable, SQLRowDecodable {
    /// The key bytes.
    let key: [UInt8]
    /// The expiry on the homeserver's clock.
    let expiresAt: ServerInstant?

    /// Decodes `alert_key, expires_at`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.blob(0)
        expiresAt = try row.optionalInt64(1).map(ServerInstant.init(milliseconds:))
    }
}

/// The open rings' ends.
enum RingEndsQuery: StoreQuery {
    /// Every ringing or waiting call.
    case open

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = RingEndRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, call_id, ends_at FROM notify_ring WHERE state IN (1, 2)" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}

/// The shown verification alerts' expiries.
enum AlertExpiriesQuery: StoreQuery {
    /// Every shown alert with an expiry.
    case shown

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = AlertExpiryRow

    /// The SQL.
    var sql: StaticString { "SELECT alert_key, expires_at FROM notify_alert WHERE state = 1 AND expires_at IS NOT NULL" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
