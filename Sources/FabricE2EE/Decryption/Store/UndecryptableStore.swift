package import FabricCore
internal import FabricCrypto
internal import FabricProtocol
package import FabricStore

/// The repository of `undecryptable` (EI 1.5, 1.20): the undecryptable index, one row per encrypted event that
/// cannot be read now, with its reason, the session it waits for and its re-decryption priority.
///
/// It is session-indexed (`undecryptable_by_session`), so every delivery of a session finds its waiting events
/// without a scan (C74). A row's first commit is kept when its reason changes. Writes mark `decryption` at the
/// event's scope.
///
/// ```swift
/// try UndecryptableStore.record(row, scope: .event(room, eventId), in: &txn)
/// let waiting = try UndecryptableStore.waiting(for: session, heldFrom: firstIndex, limit: 200, in: txn)
/// ```
package enum UndecryptableStore {
    /// Records or updates the reason of one event; the more urgent priority of the old and new row is kept.
    static func record(_ row: NewUndecryptable, scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        let stored = StoredReason(row.reason)
        try txn.execute(
            UndecryptableUpsert.upsert,
            Parameters(row.event, row.room, row.session?.rawValue, row.sender, stored.code, stored.detail, row.priority),
            effect: .changes([.decryption: [scope]]))
    }

    /// The reason `event` shows: the recorded one, or `withheld` with the code of the notice its own sender sent about its
    /// session (`WithheldNoticeStore`'s order) while it waits for a key. The notice only names the reason: the recorded
    /// one keeps deciding what is asked for, and a held copy that starts too late, or a message that is itself at fault,
    /// keeps its own reason.
    package static func reason<Source: CryptoStateSource & ~Copyable>(of event: EventNid, in source: borrowing Source)
        throws(StoreFailure) -> UndecryptableLookup
    {
        guard let row = try source.query(UndecryptableByEvent.read, event).first else {
            return .confirmedAbsent
        }
        let recorded = try row.reason()
        guard let code = row.notice, recorded.namedByWithheldNotice else {
            return .found(recorded)
        }
        return .found(.withheld(WithheldCode(wireValue: code)))
    }

    /// Whether `session` has a row of an event another user than `user` sent.
    static func hasRows<Source: CryptoStateSource & ~Copyable>(
        of session: FabricCore.MegolmSessionId, fromOtherThan user: UserNid, in source: borrowing Source
    ) throws(StoreFailure) -> Bool {
        try !source.query(OtherSenderQuery.bySession, Parameters(session.rawValue, user)).isEmpty
    }

    /// Deletes the row of `event`; `effect` states what the deletion changes.
    static func delete(_ event: EventNid, effect: StatementEffect, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(UndecryptableDelete.one, event, effect: effect)
    }

    /// Makes every undecryptable event of `session` wait for its key again, whatever its reason: the session's held copy
    /// was replaced by one whose ratchet does not meet it (EI 1.21), so what the old copy made of them says nothing.
    static func awaitKeyAgain(_ session: FabricCore.MegolmSessionId, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(AwaitAgain.bySession, session.rawValue, effect: .bookkeeping)
    }

    /// The events of `session` a copy starting at `heldFrom` can change, most urgent first, at most `limit`:
    /// every row whose reason waits for a key, and `ratchetedPastIndex` rows whose recorded first index is
    /// later than `heldFrom`.
    static func waiting<Source: CryptoStateSource & ~Copyable>(
        for session: FabricCore.MegolmSessionId, heldFrom: MessageIndex, limit: Int, in source: borrowing Source
    ) throws(StoreFailure) -> [WaitingEvent] {
        try source.query(
            WaitingQuery.bySession,
            Parameters(session.rawValue, StoredReason.indexBytes(heldFrom), StoredReason.ratchetedPastIndexCode, Int64(limit)))
    }

    /// The events of `sender` of `session` still waiting for its key (any reason that waits), whose rows a withheld notice
    /// of that sender relabels.
    static func awaitingKey<Source: CryptoStateSource & ~Copyable>(
        for session: FabricCore.MegolmSessionId, sentBy sender: UserNid, in source: borrowing Source
    ) throws(StoreFailure) -> [WaitingEvent] {
        try source.query(AwaitingKeyQuery.bySessionAndSender, Parameters(session.rawValue, sender))
    }

    /// Replaces the reason of `event`, keeping its session, priority and first commit (EI 1.20).
    static func reclassify(_ event: EventNid, as reason: UndecryptableReason, scope: DirtyScope, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let stored = StoredReason(reason)
        try txn.execute(
            ReasonUpdate.update, Parameters(stored.code, stored.detail, event), effect: .changes([.decryption: [scope]]))
    }

    /// How many rows wait on `session`, whatever their reason.
    package static func count<Source: CryptoStateSource & ~Copyable>(of session: FabricCore.MegolmSessionId, in source: borrowing Source)
        throws(StoreFailure) -> Int64
    {
        try source.query(CountQuery.bySession, session.rawValue).first ?? 0
    }
}

/// What a transaction knows about one event's undecryptable row.
package enum UndecryptableLookup: Sendable, Equatable {
    /// The event is undecryptable for this reason.
    case found(UndecryptableReason)
    /// No row: the event is decrypted, not encrypted, or not processed.
    case confirmedAbsent
}

/// An undecryptable row to write.
struct NewUndecryptable: Sendable {
    /// The event.
    let event: EventNid
    /// Its container room.
    let room: RoomNid
    /// The session it names; absent only when it names none.
    let session: FabricCore.MegolmSessionId?
    /// The sender.
    let sender: UserNid
    /// The reason.
    let reason: UndecryptableReason
    /// The re-decryption priority.
    let priority: RedecryptPriority
}

/// One waiting event of a session.
struct WaitingEvent: SQLRowDecodable, Sendable, Hashable {
    /// The event.
    let event: EventNid
    /// Its container room.
    let room: RoomNid
    /// Its priority.
    let priority: RedecryptPriority
    /// The commit that first recorded it.
    let firstSeq: Int64

    /// Decodes `event_nid, room_nid, priority, first_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            event = try EventNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        room = try row.roomNid(1)
        priority = try row.code(RedecryptPriority.self, 2)
        firstSeq = try row.int64(3)
    }
}

/// Replaces one row's reason.
private enum ReasonUpdate {
    /// Reason, detail and event.
    static let update: some StoreStatement<Parameters<Int64, [UInt8]?, EventNid>> = E2EEModule.statement(
        "UPDATE undecryptable SET reason = ?1, reason_detail = ?2 WHERE event_nid = ?3"
    )
}

/// One row's reason columns, with the code of its sender's withheld notice about its session.
private struct ReasonRow: SQLRowDecodable, Sendable {
    /// `reason`.
    let code: Int64
    /// `reason_detail`.
    let detail: [UInt8]?
    /// The code of the sender's notice, if one arrived.
    let notice: String?

    /// Decodes `reason, reason_detail, notice code`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        code = try row.int64(0)
        detail = try row.optionalBlob(1)
        notice = try row.optionalText(2)
    }

    /// The decoded reason.
    func reason() throws(StoreFailure) -> UndecryptableReason {
        try StoredReason(code: code, detail: detail).reason()
    }
}

/// Inserts or updates one row.
private enum UndecryptableUpsert {
    /// The upsert at this commit.
    /// Event, room, session, sender, reason, detail and priority.
    static let upsert: some StoreStatement<
        Parameters<EventNid, RoomNid, String?, UserNid, Int64, [UInt8]?, RedecryptPriority>
    > = E2EEModule.statement(
        """
        INSERT INTO undecryptable (event_nid, room_nid, session_id, sender_nid, reason, reason_detail, priority, first_seq)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (event_nid) DO UPDATE SET
          room_nid = excluded.room_nid, session_id = excluded.session_id, sender_nid = excluded.sender_nid,
          reason = excluded.reason, reason_detail = excluded.reason_detail, priority = min(priority, excluded.priority)
        """
    )
}

/// Reads one event's reason.
/// Read for every rendered undecryptable event.
private enum UndecryptableByEvent {
    /// Binds the event.
    /// The notice is the one `WithheldNoticeStore` reads for the row's session and sender. Both are seeks: the event
    /// by its row id, the notice by its primary key's first two columns, at most one row per channel.
    static let read: some HotQuery<EventNid, ReasonRow> = E2EEModule.hotQuery(
        """
        SELECT u.reason, u.reason_detail,
          (SELECT w.code FROM withheld_notice AS w WHERE w.session_id = u.session_id AND w.sender_nid = u.sender_nid
           ORDER BY w.via DESC LIMIT 1)
        FROM undecryptable AS u WHERE u.event_nid = ?
        """
    )
}

/// Sets every row of one session back to waiting for its key.
private enum AwaitAgain {
    /// Binds the session.
    /// 1 is `keyNotYetReceived`.
    static let bySession: some StoreStatement<String> = E2EEModule.statement(
        "UPDATE undecryptable SET reason = 1, reason_detail = NULL WHERE session_id = ?"
    )
}

/// Deletes one row.
private enum UndecryptableDelete {
    /// Binds the event.
    static let one: some StoreStatement<EventNid> = E2EEModule.statement("DELETE FROM undecryptable WHERE event_nid = ?")
}

/// The waiting events of one session a copy can change.
/// Runs on every delivery of a session key.
private enum WaitingQuery {
    /// Session, the copy's first index as four big-endian bytes, the `ratchetedPastIndex` code and the limit.
    /// `reason_detail` of `ratchetedPastIndex` is the recorded first index, big-endian, so blob order
    /// is index order.
    static let bySession: some HotQuery<Parameters<String, [UInt8], Int64, Int64>, WaitingEvent> = E2EEModule.hotQuery(
        """
        SELECT event_nid, room_nid, priority, first_seq FROM undecryptable
        WHERE session_id = ?1
          AND (reason IN (1, 2, 3, 4, 5, 6, 8, 12) OR (reason = ?3 AND reason_detail > ?2))
        ORDER BY priority, first_seq, event_nid LIMIT ?4
        """
    )
}

/// The events of one session from one sender waiting for its key.
private enum AwaitingKeyQuery {
    /// Binds the session and the sender's integer.
    static let bySessionAndSender: some StoreQuery<Parameters<String, UserNid>, WaitingEvent> = E2EEModule.query(
        """
        SELECT event_nid, room_nid, priority, first_seq FROM undecryptable
        WHERE session_id = ?1 AND sender_nid = ?2 AND reason IN (1, 2, 3, 4, 5, 6, 8, 12)
        ORDER BY priority, first_seq, event_nid
        """
    )
}

/// Counts one session's rows.
private enum CountQuery {
    /// Binds the session.
    static let bySession: some StoreQuery<String, Int64> = E2EEModule.query("SELECT count(*) FROM undecryptable WHERE session_id = ?")
}

/// Whether another sender has a row of one session.
private enum OtherSenderQuery {
    /// By session and the sender to leave out.
    /// Binds the session and the sender.
    static let bySession: some StoreQuery<Parameters<String, UserNid>, Int64> = E2EEModule.query(
        "SELECT 1 FROM undecryptable WHERE session_id = ?1 AND sender_nid <> ?2 LIMIT 1"
    )
}
