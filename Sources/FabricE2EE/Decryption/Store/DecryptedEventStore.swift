package import FabricCore
package import FabricCrypto
internal import FabricJSON
package import FabricStore

/// The repository of `decrypted_event` (EI 1.5, 1.20): one row per decrypted room event with its sealed
/// payload, the session and index it used, and the sender as recorded at decryption.
///
/// Persisted payloads are why a cold start performs zero Megolm decryptions for events already decrypted
/// (C74, element-web#13266). Every write marks `decryption` at the event's scope, so every consumer that
/// shows decrypted content updates in the same transaction (backbone 2.3, C87).
///
/// ```swift
/// try DecryptedEventStore.record(row, scope: .event(room, eventId), in: &txn)
/// switch try DecryptedEventStore.event(nid, in: snapshot) { case .found(let stored): ...; case .confirmedAbsent: ... }
/// ```
package enum DecryptedEventStore {
    /// Stores the decryption of one event, replacing any earlier row of the event.
    static func record(_ row: NewDecryptedEvent, scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        let sealed = try CryptoStateCodec.seal(row.payload, at: payloadLocation(of: row.event), in: txn)
        try txn.execute(
            DecryptedInsert.upsert,
            Parameters(
                row.event, row.room, row.session.rawValue, Int64(row.index.value), sealed, row.sender.jsonValue().encoded()),
            effect: .changes([.decryption: [scope]]))
    }

    /// The decryption of `event`.
    package static func event<Source: CryptoStateSource & ~Copyable>(_ event: EventNid, in source: borrowing Source)
        throws(StoreFailure) -> DecryptedEventLookup
    {
        guard let row = try source.query(DecryptedByEvent.read, event).first else {
            return .confirmedAbsent
        }
        let payload = try CryptoStateCodec.open(
            row.sealed, as: DecryptedPayload.self, at: payloadLocation(of: event), in: source)
        return .found(
            StoredDecryptedEvent(
                event: event, room: row.room, session: row.session, index: row.index, payload: payload, sender: row.sender,
                decryptedAt: row.decryptedAt))
    }

    /// Whether `event` has a decryption row, without opening its payload.
    static func presence<Source: CryptoStateSource & ~Copyable>(of event: EventNid, in source: borrowing Source)
        throws(StoreFailure) -> RowPresence
    {
        try source.query(DecryptedExists.read, event).isEmpty ? .absent : .present
    }

    /// The session and index `event` used, without opening its payload.
    static func indexUse<Source: CryptoStateSource & ~Copyable>(of event: EventNid, in source: borrowing Source)
        throws(StoreFailure) -> [SessionIndex]
    {
        try source.query(DecryptedIndexUse.read, event)
    }

    /// Deletes the decryption of `event`; `effect` states what the deletion changes.
    static func delete(_ event: EventNid, effect: StatementEffect, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(DecryptedDelete.one, event, effect: effect)
    }

    /// The recorded senders of the session's rows, by event.
    static func senders<Source: CryptoStateSource & ~Copyable>(of session: FabricCore.MegolmSessionId, in source: borrowing Source)
        throws(StoreFailure) -> [EventSender]
    {
        try source.query(SendersQuery.bySession, session.rawValue)
    }

    /// Rewrites the recorded sender of `event` (EI 1.16 step 4: a pending evidence is upgraded when the device
    /// list arrives); `owner` is the user whose list arrived, whose trust scope the row's authenticity reads.
    static func setSender(_ sender: RecordedSender, of event: EventNid, owner: UserId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            SenderUpdate.update, Parameters(sender.jsonValue().encoded(), event), effect: .changes([.trust: [.user(owner)]]))
    }

    /// Where the sealed payload of `event` lives.
    static func payloadLocation(of event: EventNid) -> SealedLocation {
        SealedLocation(table: "decrypted_event", column: "payload", rowKey: RowKey.integer(event.value))
    }
}

/// What a transaction knows about one event's decryption.
package enum DecryptedEventLookup: Sendable {
    /// The event is decrypted.
    case found(StoredDecryptedEvent)
    /// The store holds no decryption of the event.
    case confirmedAbsent
}

/// Whether a row exists.
enum RowPresence: Sendable, Equatable {
    /// It exists.
    case present
    /// It does not.
    case absent
}

/// One decrypted event as stored. Unloggable: it holds the payload.
package struct StoredDecryptedEvent: Sendable, CustomReflectable {
    /// The event.
    package let event: EventNid
    /// Its container room.
    package let room: RoomNid
    /// The session it used.
    package let session: FabricCore.MegolmSessionId
    /// The message index it used.
    package let index: MessageIndex
    /// The payload.
    package let payload: DecryptedPayload
    /// The sender as recorded at decryption.
    package let sender: RecordedSender
    /// The commit that decrypted it; changes whenever the stored result changes.
    package let decryptedAt: CommitSeq

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A decryption to store.
struct NewDecryptedEvent: Sendable {
    /// The event.
    let event: EventNid
    /// Its container room.
    let room: RoomNid
    /// The session.
    let session: FabricCore.MegolmSessionId
    /// The index.
    let index: MessageIndex
    /// The payload.
    let payload: DecryptedPayload
    /// The sender as established now.
    let sender: RecordedSender
}

/// One decrypted event's recorded sender.
struct EventSender: SQLRowDecodable, Sendable {
    /// The event.
    let event: EventNid
    /// Its recorded sender.
    let sender: RecordedSender

    /// Decodes `event_nid, sender_evidence`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            event = try EventNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        do {
            sender = try RecordedSender(json: try JSONDocument.parse(try row.blob(1)).root)
        } catch {
            throw row.failure(1, .outOfRange)
        }
    }
}

/// The session and index one decrypted event used (the replay guard's key).
struct SessionIndex: SQLRowDecodable, Sendable, Hashable {
    /// The session ID text.
    let session: String
    /// The index.
    let index: Int64

    /// Decodes `session_id, message_index`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        session = try row.text(0)
        index = try row.int64(1)
    }
}

/// One `decrypted_event` row with the payload still sealed.
private struct DecryptedRow: SQLRowDecodable, Sendable {
    /// `room_nid`.
    let room: RoomNid
    /// `session_id`.
    let session: FabricCore.MegolmSessionId
    /// `message_index`.
    let index: MessageIndex
    /// `payload`.
    let sealed: SealedBlob
    /// `sender_evidence`.
    let sender: RecordedSender
    /// `decrypted_seq`.
    let decryptedAt: CommitSeq

    /// Decodes the columns of `DecryptedByEvent`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.roomNid(0)
        do {
            session = try FabricCore.MegolmSessionId(try row.text(1))
        } catch {
            throw row.failure(1, .outOfRange)
        }
        guard let index = UInt32(exactly: try row.int64(2)) else {
            throw row.failure(2, .outOfRange)
        }
        self.index = MessageIndex(index)
        sealed = try row.sealed(3)
        do {
            sender = try RecordedSender(json: try JSONDocument.parse(try row.blob(4)).root)
        } catch {
            throw row.failure(4, .outOfRange)
        }
        decryptedAt = try row.commitSeq(5)
    }
}

/// Reads one event's decryption.
/// Read for every rendered encrypted event.
private enum DecryptedByEvent {
    /// Binds the event.
    static let read: some HotQuery<EventNid, DecryptedRow> = E2EEModule.hotQuery(
        """
        SELECT room_nid, session_id, message_index, payload, sender_evidence, decrypted_seq
        FROM decrypted_event WHERE event_nid = ?
        """
    )
}

/// Whether one event has a row.
/// Read for every encrypted event of a batch.
private enum DecryptedExists {
    /// Binds the event.
    static let read: some HotQuery<EventNid, Int64> = E2EEModule.hotQuery("SELECT 1 FROM decrypted_event WHERE event_nid = ?")
}

/// The session and index of one event.
private enum DecryptedIndexUse {
    /// Binds the event.
    static let read: some StoreQuery<EventNid, SessionIndex> = E2EEModule.query(
        "SELECT session_id, message_index FROM decrypted_event WHERE event_nid = ?"
    )
}

/// Stores one decryption at this commit.
private enum DecryptedInsert {
    /// Insert or replace by event.
    /// Event, room, session, index, sealed payload and recorded sender.
    static let upsert: some StoreStatement<Parameters<EventNid, RoomNid, String, Int64, SealedBlob, [UInt8]>> = E2EEModule.statement(
        """
        INSERT INTO decrypted_event
          (event_nid, room_nid, session_id, message_index, payload, sender_evidence, decrypted_seq)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        ON CONFLICT (event_nid) DO UPDATE SET
          room_nid = excluded.room_nid, session_id = excluded.session_id, message_index = excluded.message_index,
          payload = excluded.payload, sender_evidence = excluded.sender_evidence, decrypted_seq = excluded.decrypted_seq
        """
    )
}

/// Deletes one event's decryption.
private enum DecryptedDelete {
    /// Binds the event.
    static let one: some StoreStatement<EventNid> = E2EEModule.statement("DELETE FROM decrypted_event WHERE event_nid = ?")
}

/// The recorded senders of one session's rows.
private enum SendersQuery {
    /// Binds the session.
    /// The session index keeps it to the session's rows.
    static let bySession: some StoreQuery<String, EventSender> = E2EEModule.query(
        "SELECT event_nid, sender_evidence FROM decrypted_event WHERE session_id = ?"
    )
}

/// Rewrites one row's recorded sender.
private enum SenderUpdate {
    /// Sender bytes and event.
    static let update: some StoreStatement<Parameters<[UInt8], EventNid>> = E2EEModule.statement(
        "UPDATE decrypted_event SET sender_evidence = ?1 WHERE event_nid = ?2"
    )
}
