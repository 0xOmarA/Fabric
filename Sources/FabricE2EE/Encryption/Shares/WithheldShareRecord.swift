package import FabricCore
package import FabricProtocol
package import FabricStore

/// The repository of `withheld_share` (module version 7): every device an outbound session's key was withheld from,
/// kept after the session's `key_share` rows go at rotation (EI 1.19), so a message the account sent can still say which
/// people's devices cannot read it (DESIGN 3.12, the message menu's last section).
///
/// `KeyShareStore` writes it, in the transaction that writes the share: a share that becomes `withheld` or
/// `withheldRetrying` records its device and code, and a share that later becomes `encrypted` (a late share: the key is
/// encrypted to that device in a to-device request, which goes out by the outbox's own retries) removes it, since that
/// device can read the session after all. `pending` leaves the record as it is: the device cannot read anything yet, and
/// every share starts there, so it costs no statement. (`sent` is written in bulk by the outbox, from `encrypted`.)
/// Rotation leaves the rows: they describe messages already sent.
///
/// ```swift
/// let refused = try WithheldShareRecord.devices(of: session, in: snapshot)
/// ```
package enum WithheldShareRecord {
    /// Every device `session`'s key was withheld from and that has not received it since, in user and device order.
    package static func devices<Source: CryptoStateSource & ~Copyable>(
        of session: MegolmSessionId, in source: borrowing Source
    ) throws(StoreFailure) -> [WithheldShare] {
        try source.query(WithheldShareQuery.ofSession, session.rawValue)
    }

    /// Follows one share's new progress: a withheld share is recorded with its code, an encrypted one removes the record. The
    /// record is read only when a message's menu opens, so it marks no input (the share's own write marks `outgoing`).
    static func follow(
        _ row: KeyShareRow, session: MegolmSessionId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        switch row.progress {
        case .withheld(let code, _):
            try txn.execute(WithheldShareWrite.upsert, Parameters(session.rawValue, row.user, row.device.rawValue, code.wireValue), effect: .bookkeeping)
        case .withheldRetrying:
            try txn.execute(WithheldShareWrite.upsert, Parameters(session.rawValue, row.user, row.device.rawValue, WithheldCode.noOlm.wireValue), effect: .bookkeeping)
        case .encrypted, .sent:
            try txn.execute(WithheldShareDelete.one, Parameters(session.rawValue, row.user, row.device.rawValue), effect: .bookkeeping)
        case .pending:
            break
        }
    }
}

/// One device a session's key was withheld from, with the code its notice carried.
package struct WithheldShare: Sendable, Equatable, SQLRowDecodable {
    /// The owner.
    package let user: UserNid
    /// The device.
    package let device: DeviceId
    /// Why.
    package let code: WithheldCode

    /// A record from its parts.
    package init(user: UserNid, device: DeviceId, code: WithheldCode) {
        self.user = user
        self.device = device
        self.code = code
    }

    /// Decodes `user_nid, device_id, withheld_code`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        do {
            device = try DeviceId(try row.text(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        code = WithheldCode(wireValue: try row.text(2))
    }
}

/// Reads one session's records.
private enum WithheldShareQuery: StoreQuery {
    /// By session.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// One record.
    typealias Row = WithheldShare

    /// The SQL; the primary key's prefix serves it.
    var sql: StaticString {
        "SELECT user_nid, device_id, withheld_code FROM withheld_share WHERE session_id = ? ORDER BY user_nid, device_id"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records one withheld device.
private enum WithheldShareWrite: StoreStatement {
    /// Insert or replace the code.
    case upsert

    /// Session, user, device and code.
    typealias Bindings = Parameters<String, UserNid, String, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO withheld_share (session_id, user_nid, device_id, withheld_code) VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT (session_id, user_nid, device_id) DO UPDATE SET withheld_code = excluded.withheld_code
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one record.
private enum WithheldShareDelete: StoreStatement {
    /// One device of one session.
    case one

    /// Session, user and device.
    typealias Bindings = Parameters<String, UserNid, String>

    /// The SQL.
    var sql: StaticString { "DELETE FROM withheld_share WHERE session_id = ? AND user_nid = ? AND device_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
