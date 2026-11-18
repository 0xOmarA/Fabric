package import FabricCore
package import FabricE2EE
internal import FabricJSON
package import FabricProtocol
package import FabricStore

/// The primary writes of a redaction (DC 8.7 steps 1, 2 and 4), in the transaction that stores the
/// redaction or its target, with what a removed reaction, edit or reference was (`redacted_relation`, DC 8.2); the projections then cascade (step 3): `RelationsIndex` drops the relation of a
/// redacted event (edits, reactions, poll responses lose their effect) and the edited original reverts, and
/// the later stages re-select summaries, delete search rows and recount.
///
/// No unredacted copy of a redacted event is ever committed. The event writers (`TimelineMerge.apply`,
/// `RoomStateWriter.write`, the fetch and bundle paths) store the bytes they received, and `settle` is the
/// one integration point that makes their rows obey the redactions: every transaction that stores events of
/// a room calls `settle` with those events after the room's last writer of the transaction ran, and before
/// it commits. `settle` applies the redactions among the events and replaces every stored event that an
/// earlier redaction waits for by its redacted form, so the committed row is redacted and its earlier
/// redaction takes effect. A stored event is never overwritten by a writer (8.9), so a bundled or re-fetched
/// copy cannot resurrect an event Fabric has seen redacted.
///
/// Redacting the room's current `m.room.encryption` (state key `""`) feeds `invalidOrRedacted` to
/// `RoomEncryptionStore` in the same transaction: an encrypted room stays encrypted and records its
/// downgrade (step 4, C90, C62).
///
/// ```swift
/// let cascade = RedactionCascade(eraser: decryption)
/// let report = try TimelineMerge.apply(batch, at: .liveEnd, evidence: evidence, in: &txn)
/// let settlement = try cascade.settle(stored: batch.events.map(\.id), room: room, rules: rules, in: &txn)
/// ```
package struct RedactionCascade: Sendable {
    /// Deletes decrypted payloads of redacted events (EI 1.20).
    private let eraser: any RedactedPayloadEraser

    /// A cascade that erases payloads through `eraser`.
    package init(eraser: any RedactedPayloadEraser) {
        self.eraser = eraser
    }

    /// Applies DC 8.7 to `events`, which the transaction's writers just stored (or found stored) in `room`.
    ///
    /// First every redaction among the events is applied to its target (`apply`); then every event of the
    /// list that is still unredacted and that a stored redaction of the room waits for
    /// (`event_thread.waits_on`, written by the relations index when that redaction was committed) is
    /// replaced by its redacted form. Events of another room and events not stored are skipped, and calling
    /// it again changes nothing, so a caller may pass every event of a batch, the known ones included.
    ///
    /// Precondition for callers (the sync batch applier, pagination, `/context`, fetch by ID): call it after
    /// the room's last event writer of the transaction, with every event those writers stored; a writer that
    /// runs after it could store a target whose redaction is not applied until the next call.
    package func settle(
        stored events: some Sequence<EventId>, room: RoomId, rules: RoomVersionRules, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RedactionSettlement {
        let roomNid = try txn.intern(room)
        let stored = try Self.storedEvents(events, in: roomNid, txn)
        var redacted: [EventId] = []
        for event in stored {
            guard event.type == EventTypeNames.redaction, case .redacts(let target) = event.link else {
                continue
            }
            switch try apply(redaction: event.nid, target: target, room: room, rules: rules, in: &txn) {
            case .redacted: redacted.append(target)
            case .alreadyRedacted, .awaitingTarget, .targetInAnotherRoom: break
            }
        }
        for event in stored {
            guard let current = try txn.query(RelationEventQuery.byNid, event.nid).first, case .none = current.redaction,
                let waiting = try txn.query(AwaitingRedactionQuery.ofTarget, Parameters(event.nid, roomNid)).first
            else {
                continue
            }
            try redact(current, by: waiting, room: room, rules: rules, in: &txn)
            redacted.append(current.id)
        }
        return RedactionSettlement(redacted: redacted)
    }

    /// Applies the stored redaction event `redaction` of `room` to `target` (step 1, or step 2 when the
    /// target is unknown).
    ///
    /// A stored target of the same room gets the redacted form of `rules`, `redaction = redacted` and
    /// `redacted_by`; its decrypted payload is erased in the same transaction (C90), `redactions` is marked
    /// at `.event(room, target)`, and a target that is the room's current `m.room.encryption` downgrades the
    /// room's encryption (step 4). An unknown target is left to `settle`: the relations index records the
    /// redaction as waiting for it (`event_thread.waits_on`).
    package func apply(
        redaction: EventNid, target: EventId, room: RoomId, rules: RoomVersionRules, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RedactionOutcome {
        let roomNid = try txn.intern(room)
        let reference = try txn.intern(target, receivedIn: roomNid)
        guard let stored = try txn.query(RelationEventQuery.byNid, reference.nid).first else {
            // An evicted target is no longer vouched for (DC 3.6 "search_kept").
            try SearchKeptRows.forget(target, in: &txn)
            return .awaitingTarget
        }
        guard stored.room == roomNid else {
            return .targetInAnotherRoom
        }
        guard case .none = stored.redaction else {
            return .alreadyRedacted
        }
        try redact(stored, by: redaction, room: room, rules: rules, in: &txn)
        return .redacted
    }

    /// Replaces the unredacted stored event `stored` of `room` by its redacted form under `redaction`,
    /// erases its decrypted payload, feeds a redacted current `m.room.encryption` to the encryption
    /// state, marks the removal for the owner's fold of the write-ahead log (`RemovalFold`) and marks the attachments it
    /// named, read before the rewrite and the erasure, for removal from the media cache (`RedactedMedia`), all in the
    /// caller's transaction.
    private func redact(
        _ stored: RelationEvent, by redaction: EventNid, room: RoomId, rules: RoomVersionRules, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        var attachments = RedactedMedia.uris(ofEvent: stored.raw, type: stored.type)
        if let decrypted = try eraser.decryptedContent(of: stored.nid, in: txn) {
            attachments += RedactedMedia.uris(ofDecrypted: decrypted.content, type: decrypted.type)
        }
        let redacted = try Self.redactedBytes(of: stored.raw, rules: rules)
        if case .relation(let relation) = stored.link, RelationRowValue.changesAnotherTypes.contains(relation.type.wireValue) {
            // What the relation was, before the redacted bytes forget it (DC 8.2, `redacted_relation`).
            try txn.execute(
                RedactedRelationWrite.record, Parameters(stored.nid, relation.type.wireValue),
                effect: .changes([.redactions: [.event(room, stored.id)]]))
        }
        try txn.execute(
            RedactionWrite.redact, Parameters(redacted, Int64(redacted.count), redaction, stored.nid),
            effect: .changes([.redactions: [.event(room, stored.id)]]))
        try eraser.eventRedacted(stored.nid, in: &txn)
        try Self.observeEncryptionRedaction(of: stored, room: room, in: &txn)
        try RemovalFold.mark(removing: stored.id, in: &txn)
        for uri in attachments {
            try RedactedMedia.mark(uri, in: &txn)
        }
    }

    /// Records step 4 when `stored` is the event in effect for the room's `m.room.encryption` key `""`.
    ///
    /// Only the current event counts: a superseded encryption event, or one that only appeared in the
    /// timeline, says nothing about the room's state. The evidence passed along is never recorded, because
    /// `invalidOrRedacted` neither makes a room encrypted nor confirms it unencrypted (DC 9.4).
    private static func observeEncryptionRedaction(of stored: RelationEvent, room: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard stored.type == StateTypes.encryption, case .state = stored.category,
            let current = try txn.query(StateRowQuery.byKey, Parameters(stored.room, StateTypes.encryption, "")).first,
            current.event == stored.nid
        else {
            return
        }
        try RoomEncryptionStore.observe(.invalidOrRedacted, evidence: .streamStateEvent, room: room, nid: stored.room, in: &txn)
    }

    /// The stored events of `room` among `events`, in the order given.
    private static func storedEvents(_ events: some Sequence<EventId>, in room: RoomNid, _ txn: borrowing WriteTransaction)
        throws(StoreFailure) -> [RelationEvent]
    {
        var stored: [RelationEvent] = []
        for event in events {
            guard case .interned(let reference) = try txn.lookup(event),
                let row = try txn.query(RelationEventQuery.byNid, reference.nid).first, row.room == room
            else {
                continue
            }
            stored.append(row)
        }
        return stored
    }

    /// The redacted form of stored bytes; bytes that no longer parse as an event are `corruptRow`.
    private static func redactedBytes(of raw: [UInt8], rules: RoomVersionRules) throws(StoreFailure) -> [UInt8] {
        do {
            return try rules.redact(try JSONDocument.parse(raw).root).encoded()
        } catch {
            throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
        }
    }
}

/// What `RedactionCascade.settle` changed.
package struct RedactionSettlement: Sendable, Equatable {
    /// The events this call replaced by their redacted form, in the order it redacted them: first the
    /// targets of the redactions among the settled events, then the settled events earlier redactions
    /// waited for.
    package let redacted: [EventId]
}

/// What applying a redaction did.
package enum RedactionOutcome: Sendable, Equatable {
    /// The stored target now holds its redacted form.
    case redacted
    /// The target was already redacted; nothing changed.
    case alreadyRedacted
    /// The target is not stored; `settle` redacts it in the transaction that stores it.
    case awaitingTarget
    /// The target is stored in another room, so this room's redaction does not apply to it.
    case targetInAnotherRoom
}

/// Deletes the decrypted payload and undecryptable row of a redacted event in the redaction's transaction
/// (EI 1.20 `DecryptionService.eventRedacted`, C90).
///
/// EI's decryption service (W5.1) conforms; `NoStoredPayloads` stands in until then, which is exact because
/// nothing writes decrypted payloads before that service exists.
package protocol RedactedPayloadEraser: Sendable {
    /// Erases what EI stores for `event`.
    func eventRedacted(_ event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure)
    /// The decrypted payload of `event` as stored, read before `eventRedacted` erases it, so the attachments it names
    /// can be removed from the media cache (`RedactedMedia`); nil when no decrypted payload is stored.
    func decryptedContent(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RedactedPlaintext?
}

extension RedactedPayloadEraser {
    /// None: a store without EI's decryption holds no decrypted payload.
    package func decryptedContent(of event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RedactedPlaintext? {
        nil
    }
}

/// The decrypted payload of an event being redacted: its type and the bytes of its `content`.
package struct RedactedPlaintext: Sendable, Equatable {
    /// The payload's `type`.
    package let type: String
    /// The exact bytes of its `content` object.
    package let content: [UInt8]

    /// A payload of `type` with `content`.
    package init(type: String, content: [UInt8]) {
        self.type = type
        self.content = content
    }
}

/// The payload side of a store without EI's decryption (DC's own tests, whose stores have no `e2ee` module):
/// nothing is decrypted, so nothing is stored and nothing is erased.
package struct NoStoredPayloads: FetchedEventPayloads {
    /// The payload side.
    package init() {}

    /// Nothing is stored, so nothing is erased.
    package func eventRedacted(_ event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {}

    /// The store cannot hold decryption results, so encrypted events stay as they were stored.
    package func decryptStored(_ events: [EncryptedEventRef], room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {}
}

/// Replaces a stored event by its redacted form.
private enum RedactionWrite: StoreStatement {
    /// The update; it changes only an event that is not redacted yet.
    case redact

    /// redacted bytes, their size, the redaction, the target.
    typealias Bindings = Parameters<[UInt8], Int64, EventNid, EventNid>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE event SET raw = ?, raw_size = ?, redaction = 2, redacted_by = ?
        WHERE event_nid = ? AND redaction = 1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per redaction.
    var heat: StatementHeat { .hot }
}

/// The redaction of one room waiting for a target (`event_thread_waits`; hot: per arriving event).
private enum AwaitingRedactionQuery: StoreQuery {
    /// The earliest waiting redaction.
    case ofTarget

    /// target, room.
    typealias Bindings = Parameters<EventNid, RoomNid>
    /// The redaction.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString {
        """
        SELECT t.event_nid FROM event_thread AS t JOIN event AS e ON e.event_nid = t.event_nid
        WHERE t.waits_on = ? AND e.room_nid = ? AND e.type = 'm.room.redaction'
        ORDER BY t.event_nid LIMIT 1
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per arriving event.
    var heat: StatementHeat { .hot }
}
