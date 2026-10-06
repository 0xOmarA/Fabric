package import FabricCore
package import FabricStore

/// Keeps the reasons of undecryptable events true when the backup's answer for their session is known (EI 1.20,
/// 1.27): a copy that the backup holds but that cannot be used shows as `backupCopyUnusable` on every event
/// waiting for it, and events that waited for a fetch or restore that has now finished without their session
/// are classified again, so they show why they are undecryptable and get a key request where one helps.
///
/// Re-classification goes through the decryption service's own path, so the reason comes from the same facts
/// as any other classification; each call handles a bounded number of events, keeping the transaction short.
///
/// ```swift
/// try BackupReclassification.copyUnusable(session, failure: .decryptionFailed, in: &txn)
/// try BackupReclassification.backupSettled(room: nid, decryption: service, in: &txn)
/// ```
package enum BackupReclassification {
    /// Waiting events classified again per call.
    package static let eventsPerCall = 100

    /// Records that the backup's copy of `session` cannot be used, on every event waiting for it.
    package static func copyUnusable(_ session: MegolmSessionId, failure: BackupImportFailure, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for waiting in try txn.query(WaitingBySession.read, session.rawValue) {
            try UndecryptableStore.reclassify(waiting.event, as: .backupCopyUnusable(failure), scope: .room(waiting.room), in: &txn)
        }
    }

    /// Classifies again the events of `room` still recorded as awaiting the backup, once its restore finished.
    package static func backupSettled(room: RoomNid, decryption: DecryptionService, in txn: inout WriteTransaction) throws(StoreFailure) {
        let events = try txn.query(AwaitingInRoom.read, Parameters(room, Int64(Self.eventsPerCall)))
        try classifyAgain(events, decryption: decryption, in: &txn)
    }

    /// Classifies again the events of `session` still recorded as awaiting the backup, once its fetch answered
    /// without a copy.
    package static func backupSettled(session: MegolmSessionId, decryption: DecryptionService, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let events = try txn.query(AwaitingForSession.read, Parameters(session.rawValue, Int64(Self.eventsPerCall)))
        try classifyAgain(events, decryption: decryption, in: &txn)
    }

    /// Decrypts `events` again; with no copy held, the decryption service records their reason anew.
    private static func classifyAgain(_ events: [EventNid], decryption: DecryptionService, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard !events.isEmpty else {
            return
        }
        for stored in try decryption.sources.events.encryptedEvents(events, in: txn) {
            _ = try decryption.decrypt(stored.event, in: stored.room, prepared: nil, txn: &txn)
        }
    }
}

/// One waiting event of a session with its room.
private struct WaitingRow: Sendable, SQLRowDecodable {
    /// The event.
    let event: EventNid
    /// Its room.
    let room: RoomId

    /// Decodes `event_nid, room_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let event = try? EventNid(try row.int64(0)) else {
            throw row.failure(0, .outOfRange)
        }
        guard let room = try? RoomId(try row.text(1)) else {
            throw row.failure(1, .outOfRange)
        }
        self.event = event
        self.room = room
    }
}

/// The events waiting for a session (any reason that waits for a key or the backup).
private enum WaitingBySession: StoreQuery {
    /// The read.
    case read

    /// The session.
    typealias Bindings = String
    /// One event.
    typealias Row = WaitingRow

    /// The SQL: reasons 1 (key not yet received), 2 (sent before this device), 5 (awaiting backup), 6 (backup
    /// copy unusable) and 12 (unknown) are the ones a backup copy can change.
    var sql: StaticString {
        """
        SELECT u.event_nid, r.room_id FROM undecryptable AS u JOIN room_ref AS r ON r.room_nid = u.room_nid
        WHERE u.session_id = ? AND u.reason IN (1, 2, 5, 6, 12)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The events of a room recorded as awaiting the backup.
private enum AwaitingInRoom: StoreQuery {
    /// The read.
    case read

    /// The room and the limit.
    typealias Bindings = Parameters<RoomNid, Int64>
    /// One event.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM undecryptable WHERE room_nid = ?1 AND reason = 5 ORDER BY first_seq LIMIT ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The events of a session recorded as awaiting the backup.
private enum AwaitingForSession: StoreQuery {
    /// The read.
    case read

    /// The session and the limit.
    typealias Bindings = Parameters<String, Int64>
    /// One event.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString { "SELECT event_nid FROM undecryptable WHERE session_id = ?1 AND reason = 5 ORDER BY first_seq LIMIT ?2" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
