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

/// Deadline inputs for open rings and visible alerts.
enum LedgerDeadlineSQL {
    /// The open rings' ends.
    /// Every ringing or waiting call.
    static let openRingEnds: some StoreQuery<NoBindings, RingEndRow> = NotifyModule.query(
        "SELECT room_nid, call_id, ends_at FROM notify_ring WHERE state IN (1, 2)"
    )

    /// The shown verification alerts' expiries.
    /// Every shown alert with an expiry.
    static let shownAlertExpiries: some StoreQuery<NoBindings, AlertExpiryRow> = NotifyModule.query(
        "SELECT alert_key, expires_at FROM notify_alert WHERE state = 1 AND expires_at IS NOT NULL"
    )
}
