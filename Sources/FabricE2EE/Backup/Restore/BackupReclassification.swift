package import FabricCore
package import FabricStore
internal import FabricWork
internal import os

/// Keeps the reasons of undecryptable events true when the backup's answer for their session is known (EI 1.20,
/// 1.27): a copy that the backup holds but that cannot be used shows as `backupCopyUnusable` on every event
/// waiting for it, and events that waited for a fetch or restore that has now finished without their session
/// are classified again, so they show why they are undecryptable and get a key request where one helps.
///
/// Re-classification goes through the decryption service's own path, so the reason comes from the same facts
/// as any other classification; each call handles a bounded number of events, keeping the transaction short. When a
/// room or a session has more events awaiting the backup than one call takes, the call leaves a follow-up: a durable
/// mark of the restore job (`job_mark`, DC 5.1) naming the room or the session, its priority the last event taken, and
/// each restore chunk that finds one classifies the next events after it (`continueFollowUp`), until a call takes
/// fewer than its bound (the audit's B-5: before, the rest kept saying "Restoring from backup" for good). The cursor
/// goes forward only, so an event that is classified as awaiting the backup again, because the call started an
/// on-demand fetch of its session, is not taken twice by one follow-up; the fetch's answer classifies it again.
///
/// ```swift
/// try BackupReclassification.copyUnusable(session, failure: .decryptionFailed, in: &txn)
/// try BackupReclassification.backupSettled(room: nid, decryption: service, in: &txn)
/// _ = try BackupReclassification.continueFollowUp(decryption: service, in: &txn)   // the restore job's chunk
/// ```
package enum BackupReclassification {
    /// Waiting events classified again per call.
    package static let eventsPerCall = 100
    /// The job whose marks hold the follow-ups and whose chunks drain them.
    static var job: JobName { BackupRestoreJob.name }

    /// Records that the backup's copy of `session` cannot be used, on every event waiting for it.
    package static func copyUnusable(_ session: MegolmSessionId, failure: BackupImportFailure, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for waiting in try txn.query(WaitingBySession.read, session.rawValue) {
            try UndecryptableStore.reclassify(waiting.event, as: .backupCopyUnusable(failure), scope: .room(waiting.room), in: &txn)
        }
    }

    /// Classifies again the events of `room` still recorded as awaiting the backup, once its restore finished; more
    /// than one call takes are left to a follow-up.
    package static func backupSettled(room: RoomNid, decryption: DecryptionService, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try settle(.room(room), after: 0, decryption: decryption, in: &txn)
    }

    /// Classifies again the events of `session` still recorded as awaiting the backup, once its fetch answered
    /// without a copy; more than one call takes are left to a follow-up.
    package static func backupSettled(session: MegolmSessionId, decryption: DecryptionService, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        _ = try settle(.session(session), after: 0, decryption: decryption, in: &txn)
    }

    /// Whether a follow-up is left.
    static func hasFollowUp(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        try !JobMarks.next(job: job, limit: 1, in: snapshot).isEmpty
    }

    /// Classifies again the next events of one follow-up, after its last event taken, and leaves a follow-up again
    /// when more may remain. Returns how many events it took.
    static func continueFollowUp(decryption: DecryptionService, in txn: inout WriteTransaction) throws(StoreFailure) -> Int {
        guard let mark = try JobMarks.next(job: job, limit: 1, in: txn).first else {
            return 0
        }
        try JobMarks.remove(job: job, item: mark.item, in: &txn)
        guard let scope = SettleScope(item: mark.item) else {
            Log.backup.error("a reclassification follow-up names neither a room nor a session; dropped")
            return 0
        }
        return try settle(scope, after: mark.priority.value, decryption: decryption, in: &txn)
    }

    /// Classifies again up to `eventsPerCall` events of `scope` awaiting the backup, those after event `cursor` in
    /// event order, and leaves a follow-up after the last one when the call was full.
    private static func settle(_ scope: SettleScope, after cursor: Int64, decryption: DecryptionService, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Int
    {
        let limit = Int64(Self.eventsPerCall)
        let events: [EventNid] =
            switch scope {
            case .room(let room): try txn.query(AwaitingInRoom.read, Parameters(room, cursor, limit))
            case .session(let session): try txn.query(AwaitingForSession.read, Parameters(session.rawValue, cursor, limit))
            }
        try classifyAgain(events, decryption: decryption, in: &txn)
        if events.count == Self.eventsPerCall, let last = events.last {
            try JobMarks.add(job: job, item: scope.item, priority: MarkPriority(last.value), in: &txn)
        }
        return events.count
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

/// What a follow-up classifies again: a room's events or a session's.
private enum SettleScope: Sendable, Equatable {
    /// The events of a room whose restore finished.
    case room(RoomNid)
    /// The events of a session whose fetch answered without a copy.
    case session(MegolmSessionId)

    /// The mark item: 1 and the room's integer (8 bytes, big-endian), or 2 and the session ID's UTF-8.
    var item: [UInt8] {
        switch self {
        case .room(let room): [1] + (0..<8).reversed().map { UInt8(truncatingIfNeeded: room.value >> ($0 * 8)) }
        case .session(let session): [2] + Array(session.rawValue.utf8)
        }
    }

    /// The scope of a mark item; nil for an item no build wrote.
    init?(item: [UInt8]) {
        guard let kind = item.first else {
            return nil
        }
        let rest = item.dropFirst()
        switch kind {
        case 1:
            guard rest.count == 8, let room = try? RoomNid(rest.reduce(Int64(0)) { $0 << 8 | Int64($1) }) else {
                return nil
            }
            self = .room(room)
        case 2:
            guard let session = try? MegolmSessionId(String(decoding: rest, as: UTF8.self)) else {
                return nil
            }
            self = .session(session)
        default:
            return nil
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

    /// The room, the last event taken and the limit.
    typealias Bindings = Parameters<RoomNid, Int64, Int64>
    /// One event.
    typealias Row = EventNid

    /// The SQL: in event order from the cursor (the key's own order), so a follow-up never takes an event twice.
    var sql: StaticString {
        "SELECT event_nid FROM undecryptable WHERE room_nid = ?1 AND reason = 5 AND event_nid > ?2 ORDER BY event_nid LIMIT ?3"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The events of a session recorded as awaiting the backup.
private enum AwaitingForSession: StoreQuery {
    /// The read.
    case read

    /// The session, the last event taken and the limit.
    typealias Bindings = Parameters<String, Int64, Int64>
    /// One event.
    typealias Row = EventNid

    /// The SQL: in event order from the cursor, so a follow-up never takes an event twice.
    var sql: StaticString {
        "SELECT event_nid FROM undecryptable WHERE session_id = ?1 AND reason = 5 AND event_nid > ?2 ORDER BY event_nid LIMIT ?3"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
