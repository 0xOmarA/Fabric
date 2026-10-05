internal import FabricCore
package import FabricJSON
package import FabricStore

/// One chunk of a repair's rebuild of one room's relations index (DC 6.9 `rebuild`, `ChunkedRoomRebuild`;
/// attack R1-P6), so a room of 20,000 stored events is rewritten in many bounded transactions, never one.
///
/// The rebuild runs in three phases over the room's events, walked in `(type, event_nid)` order through
/// `event_room_type`, a batch at a time with the budget checked between batches:
/// 1. `rows`: each event's relation row and thread assignment, from primary data with the per-key formulas
///    `apply` uses; a stored row that differs is replaced and one the formula no longer yields is deleted.
/// 2. `effective`: each event's effective content pointer, which reads the replacement rows phase 1 rewrote.
/// 3. the tail: relation rows whose relating event is no longer the room's, then the reaction aggregates of
///    every target whose home is the room and the summaries of the room's threads, from the rewritten
///    relation rows. The tail is bounded by the room's relations, not by its events.
///
/// The result equals `RelationsIndex.rebuild`: every key the whole-room rebuild writes is recomputed with the
/// same formula, and commits between two chunks run `apply`, which keeps the keys they touch equal to it.
struct RelationsRebuildRun {
    /// Events read per batch, between two checks of the budget.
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

    /// Runs the rebuild from `phase` until `budget` is spent or the tail is written.
    func chunk(from phase: RelationsRebuildPhase, within budget: RoomRebuildBudget, in txn: inout WriteTransaction)
        throws(StoreFailure) -> RoomRebuildChunk<RelationsRebuildCursor>
    {
        switch phase {
        case .rows(let after):
            switch try rewriteEvents(after: after, within: budget, in: &txn, writing: rewriteRows) {
            case .more(let last): return .more(.rows(through: last))
            case .finished: return budget.isSpent ? .more(.rowsFinished) : try chunk(from: .effective(after: nil), within: budget, in: &txn)
            }
        case .effective(let after):
            switch try rewriteEvents(after: after, within: budget, in: &txn, writing: rewriteEffective) {
            case .more(let last): return .more(.effective(through: last))
            case .finished: return budget.isSpent ? .more(.effectiveFinished) : try chunk(from: .tail, within: budget, in: &txn)
            }
        case .tail:
            try rewriteTail(in: &txn)
            return .finished
        }
    }

    /// Walks the room's events after `after` a batch at a time, writing each batch with `write`, until the
    /// budget is spent or every event is done.
    private func rewriteEvents(
        after: RoomEventKey?, within budget: RoomRebuildBudget, in txn: inout WriteTransaction,
        writing write: ([RelationEvent], inout RelationFormulas, inout WriteTransaction) throws(StoreFailure) -> Void
    ) throws(StoreFailure) -> EventWalk {
        let bindings = RoomEventBatchBindings(room: room, after: after, limit: Self.batch)
        let events = try txn.query(bindings.query, bindings)
        var formulas = RelationFormulas(plaintextSource: plaintext, preloaded: events)
        try write(events, &formulas, &txn)
        guard events.count == Self.batch, let last = events.last.map(RoomEventKey.init) else {
            return .finished
        }
        guard !budget.isSpent else {
            return .more(last)
        }
        return try rewriteEvents(after: last, within: budget, in: &txn, writing: write)
    }

    /// Phase 1 for one batch: the relation row and the thread assignment of each event.
    private func rewriteRows(_ events: [RelationEvent], formulas: inout RelationFormulas, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for event in events {
            let row = try formulas.row(for: event, in: txn)
            switch (try txn.query(StoredRelationQuery.byRelating, event.nid).first, row) {
            case (let old, .some(let new)) where old != new: try RelationsWrite.put(new, marking: marks, in: &txn)
            case (.some, .none): try RelationsWrite.deleteRow(of: event.nid, marking: marks, in: &txn)
            case (_, .some), (.none, .none): break
            }
            let assignment = StoredAssignment(event: event.nid, assignment: try formulas.assignment(of: event, in: txn))
            if try txn.query(StoredAssignmentQuery.ofEvent, event.nid).first != assignment {
                try RelationsWrite.put(assignment, marking: marks, in: &txn)
            }
        }
    }

    /// Phase 2 for one batch: the effective content pointer of each event.
    private func rewriteEffective(_ events: [RelationEvent], formulas: inout RelationFormulas, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for event in events {
            let outgoing = try OutgoingContribution.read(txn.query(OutgoingRelationQuery.ofTarget, event.nid.value), in: txn)
            let effective = try formulas.effective(
                of: event, replacements: try txn.query(ReplacementInputQuery.ofTarget, event.nid), outgoing: outgoing, in: txn)
            if try txn.query(StoredEffectiveQuery.ofEvent, event.nid).first != effective {
                try RelationsWrite.put(effective, marking: marks, in: &txn)
            }
        }
    }

    /// Phase 3: relation rows of events that are not the room's, the aggregates of the targets whose home is
    /// the room, and the summaries of its threads.
    private func rewriteTail(in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(RelationsRebuildWrite.strayRelations, room, effect: .changes([.relations: marks]))
        var formulas = RelationFormulas(plaintextSource: plaintext)
        let outgoing = try OutgoingContribution.read(txn.query(AllOutgoingRelationsQuery.all, NoBindings()), in: txn)
        var targets = Set(try txn.query(RelationsRebuildQuery.annotatedTargets, room))
            .union(try txn.query(RelationsRebuildQuery.aggregatedTargets, room))
        for target in Set(outgoing.compactMap(\.reactionTarget)) where try txn.query(EventHomeQuery.of, target).first == room {
            targets.insert(target)
        }
        for target in targets.sorted() {
            let new = ReactionAggregateFormula.aggregates(
                of: target, annotations: try txn.query(AnnotationInputQuery.ofTarget, target), outgoing: outgoing, ownUser: ownUser)
            if try txn.query(StoredAggregateQuery.ofTarget, target) != new {
                try RelationsWrite.replaceAggregates(of: target, with: new, marking: marks, in: &txn)
            }
        }
        let roots = Set(try txn.query(RelationsRebuildQuery.threadRoots, room))
            .union(try txn.query(RoomStoredSummariesQuery.ofRoom, room).map(\.root))
        for root in roots.sorted() {
            let replies = try txn.query(ThreadReplyInputQuery.ofRoot, root).map { reply throws(StoreFailure) in
                ThreadReplyInput(reply: reply, mainPosition: try MainPosition.of(reply.relating, in: txn))
            }
            let new = ThreadSummaryFormula.summary(of: root, replies: replies, rootEvent: try formulas.event(root, in: txn), ownUser: ownUser)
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
    /// Stray relation rows, aggregates and thread summaries.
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
                   e.redacted_by, e.raw, e.first_commit
            FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid
            WHERE e.room_nid = ?1 ORDER BY e.type, e.event_nid LIMIT ?2
            """
        case .after:
            """
            SELECT e.event_nid, r.event_id, e.room_nid, e.sender_nid, e.type, e.state_key, e.origin_ts, e.redaction,
                   e.redacted_by, e.raw, e.first_commit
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

/// The room-scope reads of the rebuild's tail, bounded by the room's relations (ordinary).
private enum RelationsRebuildQuery: StoreQuery {
    /// Targets of the room's valid annotations.
    case annotatedTargets
    /// Roots of the room's valid thread replies.
    case threadRoots
    /// Targets with a stored aggregate whose home is the room.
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
            """
            SELECT DISTINCT a.target_nid FROM reaction_aggregate AS a JOIN event_ref AS f ON f.event_nid = a.target_nid
            LEFT JOIN event AS e ON e.event_nid = a.target_nid WHERE coalesce(e.room_nid, f.room_nid) = ?
            """
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The delete of the rebuild's tail.
private enum RelationsRebuildWrite: StoreStatement {
    /// Relation rows of the room whose relating event is not stored in the room.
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
