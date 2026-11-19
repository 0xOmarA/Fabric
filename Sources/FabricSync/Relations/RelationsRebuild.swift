internal import FabricCore
package import FabricJSON
package import FabricStore

/// One chunk of a repair's rebuild of one room's relations index (DC 6.9 `rebuild`, `ChunkedRoomRebuild`;
/// attack R1-P6), so a room of 20,000 stored events is rewritten in many bounded transactions, never one.
///
/// The first chunk deletes the room's stray relation rows (rows of the room whose relating event is not stored
/// in it) before anything reads a relation row, so no stray can count as a replacement, an annotation or a
/// reply. Then the rebuild runs in three phases, walking the room's stored events in `(type, event_nid)` order
/// through `event_room_type`, a batch at a time with the budget checked between batches:
/// 1. `rows`: each event's relation row and thread assignment, from primary data with the per-key formulas
///    `apply` uses; a stored row that differs is replaced, and one the formula no longer yields (or the row of
///    an event that is not an input, `RelationEvent.asInput`) is deleted.
/// 2. `effective`: each input's effective content pointer, which reads the replacement rows phase 1 rewrote;
///    the pointer of an event that is not an input is deleted.
/// 3. the tail: the reaction aggregates of the targets the room's valid annotations name, of the targets whose
///    aggregates are stored under the room, and of the targets of the account's outgoing reactions whose home
///    is the room; then the summaries of the roots the room's valid replies name and of the room's stored
///    summaries.
///
/// Each chunk's work is bounded by its batch. The stray delete and the tail are bounded by the room's own
/// relation rows (`event_relation_room`), its stored aggregates (`reaction_aggregate_room`) and thread
/// summaries (`thread_summary_room`), plus the account's unreconciled outgoing items, which `outgoing` holds
/// only until their events arrive; none of them reads another room's rows or the room's events.
///
/// The result equals `RelationsIndex.rebuild`: every key the whole-room rebuild writes is recomputed with the
/// same formula over the same inputs, and commits between two chunks run `apply`, which keeps the keys they
/// touch equal to it.
struct RelationsRebuildRun {
    /// Events read per batch, between two checks of the budget (it divides `RoomRebuildBudget.standard`).
    static let batch: Int64 = 200

    /// The room.
    private let room: RoomNid
    /// Its ID, for the change-feed marks.
    private let roomId: RoomId
    /// The user's integer, when interned.
    private let ownUser: UserNid?
    /// The decrypted payloads of encrypted events.
    private let plaintext: any RelationPlaintextSource

    /// A rebuild of `room` for `ownUser`.
    init(room: RoomNid, roomId: RoomId, ownUser: UserNid?, plaintext: any RelationPlaintextSource) {
        self.room = room
        self.roomId = roomId
        self.ownUser = ownUser
        self.plaintext = plaintext
    }

    /// The marks every write of the rebuild makes, as `rebuild` does.
    private var marks: Set<DirtyScope> { [.room(roomId)] }

    /// Runs the rebuild from `phase` until the chunk walked `budget.keys` events or the tail is written; the first
    /// chunk deletes the room's stray relation rows first.
    func chunk(from phase: RelationsRebuildPhase, within budget: RoomRebuildBudget, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomRebuildChunk<RelationsRebuildCursor>
    {
        if case .rows(after: .none) = phase {
            try txn.execute(RelationsRebuildWrite.strayRelations, room, effect: .changes([.relations: marks]))
        }
        var walked = 0
        return try resume(from: phase, within: budget, walked: &walked, in: &txn)
    }

    /// Runs the phases from `phase` until the chunk walked `budget.keys` events, counted in `walked` across the phases
    /// of the chunk, or the tail is written.
    private func resume(
        from phase: RelationsRebuildPhase, within budget: RoomRebuildBudget, walked: inout Int, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomRebuildChunk<RelationsRebuildCursor> {
        switch phase {
        case .rows(let after):
            switch try rewriteEvents(after: after, within: budget, walked: &walked, in: &txn, writing: rewriteRows) {
            case .more(let last): return .more(.rows(through: last))
            case .finished:
                guard !budget.isSpent(after: walked) else {
                    return .more(.rowsFinished)
                }
                return try resume(from: .effective(after: nil), within: budget, walked: &walked, in: &txn)
            }
        case .effective(let after):
            switch try rewriteEvents(after: after, within: budget, walked: &walked, in: &txn, writing: rewriteEffective) {
            case .more(let last): return .more(.effective(through: last))
            case .finished:
                guard !budget.isSpent(after: walked) else {
                    return .more(.effectiveFinished)
                }
                return try resume(from: .tail, within: budget, walked: &walked, in: &txn)
            }
        case .tail:
            try rewriteTail(in: &txn)
            return .finished
        }
    }

    /// Walks the room's events after `after` a batch at a time, writing each batch with `write` and counting its
    /// events in `walked`, until the chunk walked `budget.keys` events or every event is done.
    private func rewriteEvents(
        after: RoomEventKey?, within budget: RoomRebuildBudget, walked: inout Int, in txn: inout WriteTransaction,
        writing write: ([RelationEvent], inout RelationFormulas, inout WriteTransaction) throws(StoreFailure) -> Void
    ) throws(StoreFailure) -> EventWalk {
        let bindings = RoomEventBatchBindings(room: room, after: after, limit: Self.batch)
        let events = try txn.query(bindings.query, bindings)
        var formulas = RelationFormulas(plaintextSource: plaintext, preloaded: events)
        try write(events, &formulas, &txn)
        walked += events.count
        guard events.count == Self.batch, let last = events.last.map(RoomEventKey.init) else {
            return .finished
        }
        guard !budget.isSpent(after: walked) else {
            return .more(last)
        }
        return try rewriteEvents(after: last, within: budget, walked: &walked, in: &txn, writing: write)
    }

    /// Phase 1 for one batch: the relation row and the thread assignment of each event, none for an event that
    /// is not an input.
    private func rewriteRows(_ events: [RelationEvent], formulas: inout RelationFormulas, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for event in events {
            let input = event.asInput
            let row = try input.flatMap { input throws(StoreFailure) in try formulas.row(for: input, in: txn) }
            switch (try txn.query(StoredRelationQuery.byRelating, event.nid).first, row) {
            case (let old, .some(let new)) where old != new: try RelationsWrite.put(new, marking: marks, in: &txn)
            case (.some, .none): try RelationsWrite.deleteRow(of: event.nid, marking: marks, in: &txn)
            case (_, .some), (.none, .none): break
            }
            let assignment = try input.map { input throws(StoreFailure) in
                StoredAssignment(event: input.nid, assignment: try formulas.assignment(of: input, in: txn))
            }
            switch (try txn.query(StoredAssignmentQuery.ofEvent, event.nid).first, assignment) {
            case (let old, .some(let new)) where old != new: try RelationsWrite.put(new, marking: marks, in: &txn)
            case (.some, .none): try RelationsWrite.deleteAssignment(of: event.nid, marking: marks, in: &txn)
            case (_, .some), (.none, .none): break
            }
        }
    }

    /// Phase 2 for one batch: the effective content pointer of each event, none for an event that is not an
    /// input.
    private func rewriteEffective(_ events: [RelationEvent], formulas: inout RelationFormulas, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for event in events {
            let effective = try event.asInput.map { input throws(StoreFailure) in
                let outgoing = try OutgoingContribution.read(txn.query(OutgoingRelationQuery.ofTarget, input.nid.value), in: txn)
                return try formulas.effective(
                    of: input, replacements: try txn.query(ReplacementInputQuery.ofTarget, Parameters(input.nid, input.room)), outgoing: outgoing, in: txn)
            }
            switch (try txn.query(StoredEffectiveQuery.ofEvent, event.nid).first, effective) {
            case (let old, .some(let new)) where old != new: try RelationsWrite.put(new, marking: marks, in: &txn)
            case (.some, .none): try RelationsWrite.deleteEffective(of: event.nid, marking: marks, in: &txn)
            case (_, .some), (.none, .none): break
            }
        }
    }

    /// Phase 3: the aggregates of the targets whose home is the room, and the summaries of its threads.
    private func rewriteTail(in txn: inout WriteTransaction) throws(StoreFailure) {
        var formulas = RelationFormulas(plaintextSource: plaintext)
        let outgoing = try OutgoingContribution.read(txn.query(AllOutgoingRelationsQuery.all, NoBindings()), in: txn)
        var targets = Set(try txn.query(RelationsRebuildQuery.annotatedTargets, room))
            .union(try txn.query(RelationsRebuildQuery.aggregatedTargets, room))
        for target in Set(outgoing.compactMap(\.reactionTarget)) where try txn.query(EventHomeQuery.of, target).first == room {
            targets.insert(target)
        }
        for target in targets.sorted() {
            let home = try EventHomeQuery.home(of: target, in: txn)
            let new = ReactionAggregateFormula.aggregates(
                of: target, annotations: try txn.query(AnnotationInputQuery.ofTarget, Parameters(target, home)), outgoing: outgoing,
                ownUser: ownUser)
            if try RelationsWrite.aggregatesDiffer(of: target, home: home, from: new, in: txn) {
                try RelationsWrite.replaceAggregates(of: target, home: home, with: new, marking: marks, in: &txn)
            }
        }
        let roots = Set(try txn.query(RelationsRebuildQuery.threadRoots, room))
            .union(try txn.query(RoomStoredSummariesQuery.ofRoom, room).map(\.root))
        for root in roots.sorted() {
            let home = try EventHomeQuery.home(of: root, in: txn)
            let replies = try txn.query(ThreadReplyInputQuery.ofRoot, Parameters(root, home)).map { reply throws(StoreFailure) in
                ThreadReplyInput(reply: reply, mainPosition: try MainPosition.of(reply.relating, in: txn))
            }
            let mentioned = try formulas.mentioned(inThreadOf: root, replies: replies, own: ownUser, in: txn)
            let new = ThreadSummaryFormula.summary(
                of: root, replies: replies, rootEvent: try formulas.event(root, in: txn), ownUser: ownUser, mentioned: mentioned)
            switch (try txn.query(StoredSummaryQuery.ofRoot, root).first, new) {
            case (let old, .some(let new)) where old != new: try RelationsWrite.put(new, marking: marks, in: &txn)
            case (.some, .none): try RelationsWrite.deleteSummary(of: root, marking: marks, in: &txn)
            case (_, .some), (.none, .none): break
            }
        }
    }
}

/// Where a chunk of the relations rebuild starts.
enum RelationsRebuildPhase: Sendable, Hashable {
    /// Relation rows and assignments of the events after this key (from the first event when `nil`).
    case rows(after: RoomEventKey?)
    /// Effective content of the events after this key (from the first event when `nil`).
    case effective(after: RoomEventKey?)
    /// Aggregates and thread summaries.
    case tail

    /// The phase a repair resumes at.
    init(_ position: RoomRebuildPosition<RelationsRebuildCursor>) {
        self =
            switch position {
            case .start: .rows(after: nil)
            case .resume(.rows(let last)): .rows(after: last)
            case .resume(.rowsFinished): .effective(after: nil)
            case .resume(.effective(let last)): .effective(after: last)
            case .resume(.effectiveFinished): .tail
            }
    }
}

/// Where a chunked rebuild of a room's relations index stands between two chunks, persisted in the repair's
/// payload as `["rows", key]`, `["rowsDone"]`, `["effective", key]` or `["effectiveDone"]`.
package enum RelationsRebuildCursor: Sendable, Hashable, JSONCodable {
    /// Relation rows and assignments are rewritten up to and including this event.
    case rows(through: RoomEventKey)
    /// Every relation row and assignment is rewritten.
    case rowsFinished
    /// Effective content is rewritten up to and including this event.
    case effective(through: RoomEventKey)
    /// Every per-event row is rewritten; the tail remains.
    case effectiveFinished

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "relationsRebuildCursor")
        switch (tagged.tag, tagged.parts.first, tagged.parts.count) {
        case ("rows", .some(let key), 1): self = .rows(through: try RoomEventKey(json: key))
        case ("rowsDone", _, 0): self = .rowsFinished
        case ("effective", .some(let key), 1): self = .effective(through: try RoomEventKey(json: key))
        case ("effectiveDone", _, 0): self = .effectiveFinished
        default: throw tagged.unknown()
        }
    }

    /// Encodes the tagged form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .rows(let key): ["rows", key.jsonValue()]
        case .rowsFinished: ["rowsDone"]
        case .effective(let key): ["effective", key.jsonValue()]
        case .effectiveFinished: ["effectiveDone"]
        }
    }
}

/// An event's place in the rebuild's walk: its type, then its integer (the order of `event_room_type`).
package struct RoomEventKey: Sendable, Hashable, JSONCodable {
    /// The outer type.
    let type: String
    /// The event.
    let event: EventNid

    /// The key of `event`.
    init(_ event: RelationEvent) {
        type = event.type
        self.event = event.nid
    }

    /// Decodes `[type, event_nid]`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let elements = try json.elements()
        guard elements.count == 2 else {
            throw TaggedJSON.violation("roomEventKey")
        }
        type = try elements[0].string()
        do {
            event = try EventNid(try elements[1].int64())
        } catch {
            throw TaggedJSON.violation("roomEventKey")
        }
    }

    /// Encodes `[type, event_nid]`.
    package func jsonValue() -> JSONValue {
        [.string(type), event.value.jsonValue()]
    }
}

/// How a walk over the room's events ended.
private enum EventWalk {
    /// Events after this key remain.
    case more(RoomEventKey)
    /// Every event is done.
    case finished
}

/// One batch of a room's events in `(type, event_nid)` order, every column the formulas read.
private enum RoomEventBatchQuery: StoreQuery {
    /// The room's first events.
    case first
    /// The events after a key.
    case after

    /// The room, the key to start after for `after`, and the batch size.
    typealias Bindings = RoomEventBatchBindings
    /// One event.
    typealias Row = RelationEvent

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .first:
            """
            SELECT e.event_nid, r.event_id, e.room_nid, e.sender_nid, e.type, e.state_key, e.origin_ts, e.redaction,
                   e.redacted_by, e.raw, e.first_commit, e.timeline_entry
            FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid
            WHERE e.room_nid = ?1 ORDER BY e.type, e.event_nid LIMIT ?2
            """
        case .after:
            """
            SELECT e.event_nid, r.event_id, e.room_nid, e.sender_nid, e.type, e.state_key, e.origin_ts, e.redaction,
                   e.redacted_by, e.raw, e.first_commit, e.timeline_entry
            FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid
            WHERE e.room_nid = ?1 AND (e.type, e.event_nid) > (?2, ?3) ORDER BY e.type, e.event_nid LIMIT ?4
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Per rebuild batch.
    var heat: StatementHeat { .hot }
}

/// The bindings of `RoomEventBatchQuery`: the room, the key to start after (none for `first`), the batch size.
private struct RoomEventBatchBindings: SQLBindable {
    /// The room.
    let room: RoomNid
    /// The last event of the previous batch.
    let after: RoomEventKey?
    /// The most events to return.
    let limit: Int64

    /// The query that takes these bindings.
    var query: RoomEventBatchQuery {
        after == nil ? .first : .after
    }

    /// Binds the room, the key when present, then the limit.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try room.bind(to: &cursor)
        if let after {
            try after.type.bind(to: &cursor)
            try after.event.bind(to: &cursor)
        }
        try limit.bind(to: &cursor)
    }
}

/// The room-scope reads of the rebuild's tail, each a seek of a room-scoped index, so they are bounded by the
/// room's relation rows and stored aggregates (ordinary).
private enum RelationsRebuildQuery: StoreQuery {
    /// Targets of the room's valid annotations (`event_relation_room`).
    case annotatedTargets
    /// Roots of the room's valid thread replies (`event_relation_room`).
    case threadRoots
    /// Targets whose aggregates are stored under the room (`reaction_aggregate_room`).
    case aggregatedTargets

    /// The room.
    typealias Bindings = RoomNid
    /// One target or root.
    typealias Row = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .annotatedTargets:
            "SELECT DISTINCT target_nid FROM event_relation WHERE room_nid = ? AND rel_type = 2 AND validity = 1"
        case .threadRoots:
            "SELECT DISTINCT target_nid FROM event_relation WHERE room_nid = ? AND rel_type = 3 AND validity = 1"
        case .aggregatedTargets:
            "SELECT DISTINCT target_nid FROM reaction_aggregate WHERE room_nid = ?"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The delete the rebuild's first chunk runs before any phase reads a relation row.
private enum RelationsRebuildWrite: StoreStatement {
    /// Relation rows of the room whose relating event is not stored in the room (`event_relation_room`, then a
    /// primary-key probe of `event` per row).
    case strayRelations

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        DELETE FROM event_relation WHERE room_nid = ?1
          AND NOT EXISTS (SELECT 1 FROM event AS e WHERE e.event_nid = event_relation.relating_nid AND e.room_nid = ?1)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
