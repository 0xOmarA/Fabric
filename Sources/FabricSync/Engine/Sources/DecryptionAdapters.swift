package import FabricCore
package import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
package import FabricStore

/// DC's side of EI's decryption contracts (backbone 10.2, G2; EI 1.20; DC 21.2): the stored ciphertext of waiting
/// events, the decrypted content the projections read, the decryption of events stored outside the stream and
/// the erasure of a redacted event's payload.
///
/// The protocols are declared at the lowest consuming level (`EncryptedEventSource` in FabricE2EE,
/// `RelationPlaintextSource`, `RedactedPayloadEraser` and `FetchedEventPayloads` in FabricSync); the account
/// runtime wires these implementations, and the sync engine's tests wire them the same way.
///
/// ```swift
/// let sources = DecryptionSources(events: StoredEncryptedEvents(), membership: ..., relevance: ..., backup: ...)
/// let summary = RoomSummary(ownUser: me, plaintext: DecryptedRelationPlaintext(), previewWords: words)
/// let settlement = FetchedEventSettlement(account: me, payloads: DecryptionPayloads(decryption: ingest.decryption))
/// ```
package struct StoredEncryptedEvents: EncryptedEventSource {
    /// The source.
    package init() {}

    /// The stored `m.room.encrypted` events among `events`, read from `event` with their container room; an event
    /// that is no longer encrypted (redacted) or not stored is left out (EI 1.20).
    package func encryptedEvents(_ events: [EventNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> [StoredEncryptedEvent] {
        var stored: [StoredEncryptedEvent] = []
        for nid in events {
            guard let row = try txn.query(EncryptedEventQuery.byNid, nid).first, case .interned(let room) = try txn.identifier(of: row.room),
                let event = row.ref(nid: nid, room: room)
            else {
                continue
            }
            stored.append(StoredEncryptedEvent(room: room, event: event))
        }
        return stored
    }
}

/// The decrypted content of encrypted events for the relations index, the summary and the counts (DC 8.2, 21.2),
/// read from EI's stored results with `DecryptedPayloadReader`; it never decrypts.
package struct DecryptedRelationPlaintext: RelationPlaintextSource {
    /// The reader.
    private let reader = DecryptedPayloadReader()

    /// The source.
    package init() {}

    /// The decrypted content of `event` as the transaction sees it.
    package func plaintext(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RelationPlaintext {
        try Self.plaintext(of: try reader.read(event, in: txn))
    }

    /// The decrypted content of `event` in a snapshot.
    package func plaintext(of event: EventNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> RelationPlaintext {
        try Self.plaintext(of: try reader.read(event, in: snapshot))
    }

    /// The relations view of one decryption state; a stored payload that does not read back is a corrupt row.
    private static func plaintext(of read: DecryptedRead) throws(StoreFailure) -> RelationPlaintext {
        guard case .decrypted(let decrypted) = read else {
            return .notDecrypted
        }
        let contents: DecryptedContents
        do {
            contents = try decrypted.payload.contents()
        } catch {
            throw .corruptRow(RowLocation(module: .e2ee, column: "decrypted_event.payload", defect: .undecodableJSON))
        }
        let version = (0..<8).reversed().map { UInt8(truncatingIfNeeded: decrypted.version.value >> (8 * $0)) }
        return .decrypted(DecryptedRelationContent(type: contents.type.rawValue, content: contents.content, version: version))
    }
}

/// EI's decryption service as the writes of events see it: the decryption of encrypted events a response outside
/// the stream stored (EI 1.20 "every path", DC 7.3 step 5), and the erasure of a redacted event's decryption
/// results in the redacting transaction (DC 8.7 step 1, C90).
package struct DecryptionPayloads: FetchedEventPayloads {
    /// EI's decryption service.
    private let decryption: DecryptionService

    /// The payload side over `decryption`.
    package init(decryption: DecryptionService) {
        self.decryption = decryption
    }

    /// Decrypts `events` of `room` with nothing prepared: a response outside the stream has no prepare stage, and
    /// every event is looked up and decrypted inside the transaction that stores it.
    ///
    /// The page's counts go to `info` when any event stays undecryptable: a gap fill pages a backlog in 100-event pages,
    /// and a persisted line per page would make the lines grow with the backlog, which backbone 7.1 forbids (EI 1.32,
    /// CR-W13-137); the sync batch that placed the gap wrote its one `notice` already. A page of a conversation on screen
    /// goes to `notice`: the person's own scrolling bounds those pages, and they are the history whose unreadable rows the
    /// person sees (the owner's report of 2026-11-17).
    package func decryptStored(_ events: [EncryptedEventRef], room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let summary = try decryption.decryptRoomEvents(events, room: room, prepared: .none, in: &txn)
        guard summary.leftUndecryptable else {
            return
        }
        if case .app(let app) = txn.context.attention, app.shownTimelines.contains(where: { $0.room == room }) {
            Log.crypto.notice("shown page decryption: \(summary, privacy: .public)")
        } else {
            Log.crypto.info("stored page decryption: \(summary, privacy: .public)")
        }
    }

    /// The decrypted payload of `event` as EI stored it, read before the redaction erases it (`RedactedMedia`).
    package func decryptedContent(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RedactedPlaintext? {
        guard case .decrypted(let content) = try DecryptedRelationPlaintext().plaintext(of: event, in: txn) else {
            return nil
        }
        return RedactedPlaintext(type: content.type, content: content.content.bytes)
    }

    /// Deletes the decryption and undecryptable rows of `event`, marking `decryption` at the event.
    package func eventRedacted(_ event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let id) = try txn.identifier(of: event), case .interned(let reference) = try txn.lookup(id),
            case .interned(let room) = try txn.identifier(of: reference.container)
        else {
            return
        }
        try decryption.eventRedacted(event, room: room, event: id, in: &txn)
    }
}

/// The encrypted events a write stored, read back from their stored rows as EI decrypts them (DC 6.4 step 5g, 7.3
/// step 5, 8.7, 8.9; EI 1.20).
///
/// Every write that stores events (a sync delta's timeline and the events bundled in it, a `/messages` page, a
/// `/context` island, a fetch by ID, a `/relations` or thread page) hands its stored encrypted events to EI in the
/// same transaction, after its redactions are settled. Reading the stored row rather than the received envelope
/// keeps two rules in one place: an event first stored in another room is that room's and is left out, and an
/// event the transaction's redactions replaced by its redacted form never becomes a ref, so no plaintext of a
/// redacted event is ever written (C90).
enum EncryptedEventRefs {
    /// The stored, unredacted `m.room.encrypted` events of `room` among `events`, in the given order, each once.
    static func stored(_ events: [EventId], room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [EncryptedEventRef] {
        guard case .interned(let roomNid) = try txn.lookup(room) else {
            return []
        }
        var seen = Set<EventNid>()
        var refs: [EncryptedEventRef] = []
        for id in events {
            guard case .interned(let reference) = try txn.lookup(id), reference.container == roomNid, seen.insert(reference.nid).inserted,
                let row = try txn.query(EncryptedEventQuery.byNid, reference.nid).first, let ref = row.ref(nid: reference.nid, room: room)
            else {
                continue
            }
            refs.append(ref)
        }
        return refs
    }
}

/// One stored event as the waiting lookup reads it.
private struct EncryptedEventRow: Sendable, SQLRowDecodable {
    /// The container room.
    let room: RoomNid
    /// The outer type.
    let type: String
    /// The stored bytes.
    let raw: [UInt8]
    /// Whether the event is redacted.
    let redaction: RedactionState

    /// Decodes `room_nid, type, raw, redaction`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try RoomNid(row: row)
        type = try row.text(1)
        raw = try row.blob(2)
        redaction = try row.code(RedactionState.self, 3)
    }

    /// The encrypted event of this row, when it is an unredacted `m.room.encrypted` event that decodes.
    func ref(nid: EventNid, room: RoomId) -> EncryptedEventRef? {
        guard type == "m.room.encrypted", redaction == .none, let root = try? RawJSON(bytes: raw).document().root,
            case .valid(let event, _) = TimelineEvent.decode(root, room: .container(room)),
            let content = try? EncryptedEventContent(json: event.content.view)
        else {
            return nil
        }
        return EncryptedEventRef(nid: nid, id: event.eventId, sender: event.sender, originServerTimestamp: event.originServerTimestamp, content: content)
    }
}

/// Reads one stored event.
private enum EncryptedEventQuery: StoreQuery {
    /// By integer.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The row.
    typealias Row = EncryptedEventRow

    /// The SQL.
    var sql: StaticString { "SELECT room_nid, type, raw, redaction FROM event WHERE event_nid = ?1" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per waiting event of a late key and per encrypted event a write stores.
    var heat: StatementHeat { .hot }
}
