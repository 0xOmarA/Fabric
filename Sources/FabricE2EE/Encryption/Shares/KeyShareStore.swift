package import FabricCore
package import FabricProtocol
package import FabricStore
internal import FabricWork

/// The repository of `key_share` (EI 1.5, 1.18): per (outbound session, recipient device), how far the room
/// key got.
///
/// ```
/// pending ──Olm encrypt, ciphertext committed in a sendToDevice intent──▶ encrypted(batch)
/// encrypted ──PUT succeeded (the intent's recording transaction)──▶ sent
/// pending ──policy excludes / no Olm session possible──▶ withheld(code) ──notice intent──▶ (state stays withheld)
/// pending ──bounded wait expired──▶ withheldRetrying(m.no_olm notice) ──session claimed or list arrived──▶ pending
/// ```
///
/// The `CHECK`s of the table tie `batch_id` to the encrypted and sent states (and allow it on the withheld ones,
/// where it names the notice) and `withheld_code` to the two withheld states; `ShareProgress` makes the same
/// combinations the only ones Swift can write. Every write marks `outgoing` at the room, because the send's
/// visible state ("encrypting for 3 devices, retrying") reads these rows.
///
/// ```swift
/// let rows = try KeyShareStore.rows(of: session, in: txn)
/// try KeyShareStore.insert(KeyShareRow(user: bob, device: phone, progress: .pending, fromIndex: 0), session: session, room: room, in: &txn)
/// ```
package enum KeyShareStore {
    /// Every share of `session`, in user and device order.
    package static func rows(of session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [KeyShareRow] {
        try txn.query(ShareRowsQuery.ofSession, session.rawValue)
    }

    /// Inserts one share of `session`.
    package static func insert(
        _ row: KeyShareRow, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let columns = row.progress.columns
        try txn.execute(
            ShareWrite.insert,
            Parameters(session.rawValue, row.user, row.device.rawValue, columns.state, Int64(row.fromIndex), columns.batch, columns.code),
            effect: .changes([.outgoing: [.room(room)]]))
    }

    /// Replaces the progress and first index of one share of `session`.
    package static func update(
        _ row: KeyShareRow, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let columns = row.progress.columns
        try txn.execute(
            ShareWrite.update,
            Parameters(session.rawValue, row.user, row.device.rawValue, columns.state, Int64(row.fromIndex), columns.batch, columns.code),
            effect: .changes([.outgoing: [.room(room)]]))
    }

    /// Removes one share of `session` (a device that never received the key and no longer qualifies).
    package static func delete(
        user: UserNid, device: DeviceId, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            ShareDelete.one, Parameters(session.rawValue, user, device.rawValue), effect: .changes([.outgoing: [.room(room)]]))
    }

    /// Removes every share and deferred recipient of a discarded session.
    package static func deleteSession(_ session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SessionRowsDelete.shares, session.rawValue, effect: .changes([.outgoing: [.room(room)]]))
        try txn.execute(SessionRowsDelete.deferred, session.rawValue, effect: .changes([.outgoing: [.room(room)]]))
    }

    /// The users of `session` whose device list had not arrived when the bounded wait expired (EI 1.17).
    package static func deferred(of session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> [DeferredRecipient]
    {
        try txn.query(DeferredQuery.ofSession, session.rawValue)
    }

    /// Records a deferred recipient of `session`, entitled to the key from `fromIndex`.
    package static func insertDeferred(
        _ recipient: DeferredRecipient, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(
            DeferredInsert.insert, Parameters(session.rawValue, recipient.user, Int64(recipient.fromIndex)),
            effect: .changes([.outgoing: [.room(room)]]))
    }

    /// Removes a deferred recipient once its devices have shares, or once it is no longer a recipient.
    package static func deleteDeferred(
        user: UserNid, session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(DeferredDelete.one, Parameters(session.rawValue, user), effect: .changes([.outgoing: [.room(room)]]))
    }
}

/// One share of an outbound session.
package struct KeyShareRow: Sendable, Equatable {
    /// The recipient's owner.
    package let user: UserNid
    /// The recipient device.
    package let device: DeviceId
    /// How far the key got.
    package let progress: ShareProgress
    /// The first message index the device is entitled to.
    package let fromIndex: UInt32

    /// A share from its parts.
    package init(user: UserNid, device: DeviceId, progress: ShareProgress, fromIndex: UInt32) {
        self.user = user
        self.device = device
        self.progress = progress
        self.fromIndex = fromIndex
    }

    /// The same share with other progress.
    func with(_ progress: ShareProgress) -> KeyShareRow {
        KeyShareRow(user: user, device: device, progress: progress, fromIndex: fromIndex)
    }
}

/// How far one share got (`key_share.state` with its batch and code).
package enum ShareProgress: Sendable, Equatable {
    /// Not yet in a request.
    case pending
    /// Olm-encrypted inside this `e2ee.sendToDevice` intent, not yet accepted by the server.
    case encrypted(batch: IntentID)
    /// Accepted by the server inside this intent.
    case sent(batch: IntentID)
    /// Withheld for good with this code; the notice went out in the named intent.
    case withheld(WithheldCode, notice: NoticeBatch)
    /// No Olm session was possible within the bound: an `m.no_olm` notice went out and the key follows once a
    /// session exists.
    case withheldRetrying(notice: NoticeBatch)

    /// Whether the device may already hold the key (or will once its request goes out): a device in this state
    /// that stops qualifying forces rotation (EI 1.19).
    var mayHoldKey: Bool {
        switch self {
        case .pending, .encrypted, .sent: true
        case .withheld, .withheldRetrying: false
        }
    }

    /// The persisted columns.
    fileprivate var columns: ShareColumns {
        switch self {
        case .pending: ShareColumns(state: .pending, batch: nil, code: nil)
        case .encrypted(let batch): ShareColumns(state: .encrypted, batch: batch.bytes, code: nil)
        case .sent(let batch): ShareColumns(state: .sent, batch: batch.bytes, code: nil)
        case .withheld(let code, let notice): ShareColumns(state: .withheld, batch: notice.bytes, code: code.wireValue)
        case .withheldRetrying(let notice): ShareColumns(state: .withheldRetrying, batch: notice.bytes, code: WithheldCode.noOlm.wireValue)
        }
    }
}

/// The `e2ee.sendToDevice` intent that carried a withheld notice, if one was queued.
package enum NoticeBatch: Sendable, Equatable {
    /// No notice was queued (the device was excluded before any notice was due).
    case notQueued
    /// The notice went out in this intent.
    case queued(IntentID)

    /// The `batch_id` column value.
    fileprivate var bytes: [UInt8]? {
        switch self {
        case .notQueued: nil
        case .queued(let id): id.bytes
        }
    }
}

/// A user of a session with no device list when the bounded wait expired.
package struct DeferredRecipient: Sendable, Equatable, SQLRowDecodable {
    /// The user.
    package let user: UserNid
    /// The first message index the user is entitled to.
    package let fromIndex: UInt32

    /// A deferred recipient from its parts.
    package init(user: UserNid, fromIndex: UInt32) {
        self.user = user
        self.fromIndex = fromIndex
    }

    /// Decodes `user_nid, from_index`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        fromIndex = try ShareIndex.decode(row, 1)
    }
}

/// `key_share.state` (EI 1.5).
package enum ShareState: Int64, PersistedCode, CaseIterable, Sendable {
    /// In no request yet.
    case pending = 1
    /// Encrypted in a to-device intent.
    case encrypted = 2
    /// Accepted by the server.
    case sent = 3
    /// Withheld for good.
    case withheld = 4
    /// `m.no_olm` sent; shared once a session exists.
    case withheldRetrying = 5
}

/// The persisted columns of one share's progress.
private struct ShareColumns {
    /// `state`.
    let state: ShareState
    /// `batch_id`.
    let batch: [UInt8]?
    /// `withheld_code`.
    let code: String?
}

/// Message indices stored as integers.
private enum ShareIndex {
    /// The index in column `index`; a value outside `UInt32` is `corruptRow`.
    static func decode(_ row: borrowing RowCursor, _ index: Int32) throws(StoreFailure) -> UInt32 {
        guard let value = UInt32(exactly: try row.int64(index)) else {
            throw row.failure(index, .outOfRange)
        }
        return value
    }
}

/// Decoding of one `key_share` row.
extension KeyShareRow: SQLRowDecodable {
    /// Decodes `user_nid, device_id, state, from_index, batch_id, withheld_code`; a combination the table's
    /// `CHECK`s exclude, or an undecodable value, is `corruptRow`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        user = try row.userNid(0)
        do {
            device = try DeviceId(try row.text(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        let state = try row.code(ShareState.self, 2)
        fromIndex = try ShareIndex.decode(row, 3)
        let batch: IntentID?
        do {
            batch = try row.optionalBlob(4).map { bytes throws(IdentifierLengthError) in try IntentID(bytes: bytes) }
        } catch {
            throw row.failure(4, .outOfRange)
        }
        let code = try row.optionalText(5).map(WithheldCode.init(wireValue:))
        let notice: NoticeBatch = batch.map(NoticeBatch.queued) ?? .notQueued
        switch (state, batch, code) {
        case (.pending, .none, .none): progress = .pending
        case (.encrypted, .some(let id), .none): progress = .encrypted(batch: id)
        case (.sent, .some(let id), .none): progress = .sent(batch: id)
        case (.withheld, _, .some(let withheld)): progress = .withheld(withheld, notice: notice)
        case (.withheldRetrying, _, .some): progress = .withheldRetrying(notice: notice)
        default: throw row.failure(2, .outOfRange)
        }
    }
}

/// Reads one session's shares.
private enum ShareRowsQuery: StoreQuery {
    /// By session.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// One share.
    typealias Row = KeyShareRow

    /// The SQL; the primary key's prefix serves it.
    var sql: StaticString {
        """
        SELECT user_nid, device_id, state, from_index, batch_id, withheld_code
        FROM key_share WHERE session_id = ? ORDER BY user_nid, device_id
        """
    }

    /// Runs per encrypted send.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes one share.
private enum ShareWrite: StoreStatement {
    /// A new share.
    case insert
    /// New progress for an existing share.
    case update

    /// Session, user, device, state, first index, batch and code, in this order for both cases.
    typealias Bindings = Parameters<String, UserNid, String, ShareState, Int64, [UInt8]?, String?>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .insert:
            """
            INSERT INTO key_share (session_id, user_nid, device_id, state, from_index, batch_id, withheld_code)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            """
        case .update:
            """
            UPDATE key_share SET state = ?4, from_index = ?5, batch_id = ?6, withheld_code = ?7
            WHERE session_id = ?1 AND user_nid = ?2 AND device_id = ?3
            """
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one share.
private enum ShareDelete: StoreStatement {
    /// One share.
    case one

    /// Session, user and device.
    typealias Bindings = Parameters<String, UserNid, String>

    /// The SQL.
    var sql: StaticString { "DELETE FROM key_share WHERE session_id = ? AND user_nid = ? AND device_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes every share or deferred recipient of a session.
private enum SessionRowsDelete: StoreStatement {
    /// The shares.
    case shares
    /// The deferred recipients.
    case deferred

    /// The session ID.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .shares: "DELETE FROM key_share WHERE session_id = ?"
        case .deferred: "DELETE FROM deferred_recipient WHERE session_id = ?"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one session's deferred recipients.
private enum DeferredQuery: StoreQuery {
    /// By session.
    case ofSession

    /// The session ID.
    typealias Bindings = String
    /// One deferred recipient.
    typealias Row = DeferredRecipient

    /// The SQL.
    var sql: StaticString { "SELECT user_nid, from_index FROM deferred_recipient WHERE session_id = ? ORDER BY user_nid" }

    /// Runs per encrypted send.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts a deferred recipient.
private enum DeferredInsert: StoreStatement {
    /// The insert.
    case insert

    /// Session, user and first index.
    typealias Bindings = Parameters<String, UserNid, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO deferred_recipient (session_id, user_nid, from_index) VALUES (?, ?, ?)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes one deferred recipient.
private enum DeferredDelete: StoreStatement {
    /// One user of a session.
    case one

    /// Session and user.
    typealias Bindings = Parameters<String, UserNid>

    /// The SQL.
    var sql: StaticString { "DELETE FROM deferred_recipient WHERE session_id = ? AND user_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
