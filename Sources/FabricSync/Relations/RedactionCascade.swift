package import FabricCore
package import FabricJSON
package import FabricProtocol
package import FabricStore

/// The primary writes of a redaction (DC 8.7 steps 1 and 2), in the transaction that stores the redaction
/// or its target; the projections then cascade (step 3): `RelationsIndex` drops the relation of a redacted
/// event (edits, reactions, poll responses lose their effect) and the edited original reverts, and the later
/// stages re-select summaries, delete search rows and recount.
///
/// No unredacted copy of a redacted event is ever written: a stored target is replaced by the room version's
/// redacted form in place (`apply`), and a target that arrives after its redaction is stored redacted
/// (`arrival`). The same check keeps a bundled or re-fetched copy from resurrecting an event Fabric has seen
/// redacted, because a stored event is never overwritten (8.9).
///
/// ```swift
/// let cascade = RedactionCascade(eraser: decryption)
/// switch try cascade.apply(redaction: nid, target: target, room: room, rules: rules, in: &txn) { ... }
/// ```
package struct RedactionCascade: Sendable {
    /// Deletes decrypted payloads of redacted events (EI 1.20).
    private let eraser: any RedactedPayloadEraser

    /// A cascade that erases payloads through `eraser`.
    package init(eraser: any RedactedPayloadEraser) {
        self.eraser = eraser
    }

    /// Applies the stored redaction event `redaction` of `room` to `target` (step 1, or step 2 when the
    /// target is unknown).
    ///
    /// A stored target of the same room gets the redacted form of `rules`, `redaction = redacted` and
    /// `redacted_by`; its decrypted payload is erased in the same transaction (C90) and `redactions` is
    /// marked at `.event(room, target)`. An unknown target is left to `arrival`: the relations index records
    /// the redaction as waiting for it (`event_thread.waits_on`).
    package func apply(
        redaction: EventNid, target: EventId, room: RoomId, rules: RoomVersionRules, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RedactionOutcome {
        let roomNid = try txn.intern(room)
        let reference = try txn.intern(target, receivedIn: roomNid)
        guard let stored = try txn.query(RelationEventQuery.byNid, reference.nid).first else {
            return .awaitingTarget
        }
        guard stored.room == roomNid else {
            return .targetInAnotherRoom
        }
        guard case .none = stored.redaction else {
            return .alreadyRedacted
        }
        let redacted = try Self.redactedBytes(of: stored.raw, rules: rules)
        try txn.execute(
            RedactionWrite.redact, Parameters(redacted, Int64(redacted.count), redaction, reference.nid),
            effect: .changes([.redactions: [.event(room, target)]]))
        try eraser.eventRedacted(reference.nid, in: &txn)
        return .redacted
    }

    /// What an event arriving in `room` must be stored as (step 2 and 8.9).
    ///
    /// An event already stored is never written again, redacted or not. An event a stored redaction is
    /// waiting for is stored in its redacted form; `redactionsInBatch` names the redactions the caller
    /// stored earlier in the same transaction (target to redaction), whose waiting rows the relations index
    /// writes only when its stage runs at the end of the transaction.
    package func arrival(
        of event: EventId, raw: RawJSON, room: RoomId, rules: RoomVersionRules,
        redactionsInBatch: [EventId: EventNid] = [:], in txn: borrowing WriteTransaction
    ) throws(StoreFailure) -> ArrivalForm {
        guard case .interned(let reference) = try txn.lookup(event) else {
            return .asReceived
        }
        if try txn.query(RelationEventQuery.byNid, reference.nid).first != nil {
            return .alreadyStored
        }
        let waiting: EventNid?
        if let inBatch = redactionsInBatch[event] {
            waiting = inBatch
        } else if case .interned(let roomNid) = try txn.lookup(room) {
            waiting = try txn.query(AwaitingRedactionQuery.ofTarget, Parameters(reference.nid, roomNid)).first
        } else {
            waiting = nil
        }
        guard let waiting else {
            return .asReceived
        }
        return .redacted(RedactedArrival(bytes: try Self.redactedBytes(of: raw.bytes, rules: rules), redaction: waiting))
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

/// What applying a redaction did.
package enum RedactionOutcome: Sendable, Equatable {
    /// The stored target now holds its redacted form.
    case redacted
    /// The target was already redacted; nothing changed.
    case alreadyRedacted
    /// The target is not stored; it is stored redacted when it arrives.
    case awaitingTarget
    /// The target is stored in another room, so this room's redaction does not apply to it.
    case targetInAnotherRoom
}

/// How an arriving event is stored.
package enum ArrivalForm: Sendable, Equatable {
    /// The event is stored already; the stored row is kept as it is.
    case alreadyStored
    /// No redaction waits for it: store the bytes as received.
    case asReceived
    /// A redaction waits for it: store these redacted bytes with `redaction = redacted`.
    case redacted(RedactedArrival)
}

/// The redacted form an arriving event is stored in.
package struct RedactedArrival: Sendable, Equatable {
    /// The room version's redacted form of the received bytes.
    package let bytes: [UInt8]
    /// The redaction event, stored as `redacted_by`.
    package let redaction: EventNid
}

/// Deletes the decrypted payload and undecryptable row of a redacted event in the redaction's transaction
/// (EI 1.20 `DecryptionService.eventRedacted`, C90).
///
/// EI's decryption service (W5.1) conforms; `NoStoredPayloads` stands in until then, which is exact because
/// nothing writes decrypted payloads before that service exists.
package protocol RedactedPayloadEraser: Sendable {
    /// Erases what EI stores for `event`.
    func eventRedacted(_ event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure)
}

/// The eraser of a store without decrypted payloads.
package struct NoStoredPayloads: RedactedPayloadEraser {
    /// The eraser.
    package init() {}

    /// Nothing is stored, so nothing is erased.
    package func eventRedacted(_ event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {}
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
