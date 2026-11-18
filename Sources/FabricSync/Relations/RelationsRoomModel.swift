internal import FabricCore
internal import FabricStore

/// Every output row of the relations index for one room: either computed from primary data (`computed`,
/// what `rebuild` writes and `digest` hashes) or read from the stored tables (`stored`, what
/// `storedDigest` hashes) (DC 4.1, BB-A9).
///
/// A room's rows are: relation rows, thread assignments and effective content pointers of its events that are
/// inputs (`RelationEvent.asInput`: they entered the timeline, DC 8.1), aggregates of the targets whose home is
/// the room (the room a target is stored in, or for a target not stored, the room it was first named from;
/// stored rows record it in `reaction_aggregate.room_nid`), and summaries of its threads. A valid annotation
/// always lies in its target's home, so every aggregate belongs to exactly one room. Outgoing items are read
/// for the whole account (the table holds only unreconciled items), so an item never depends on which room
/// it was queued in. Both sides list rows in key order, so equal rows give equal digests.
struct RelationsRoomModel: Sendable, Equatable {
    /// Relation rows, by relating event.
    let relations: [RelationRowValue]
    /// Thread assignments, by event.
    let assignments: [StoredAssignment]
    /// Effective content pointers, by event.
    let effective: [EffectiveContentValue]
    /// Reaction aggregates, by target then key.
    let aggregates: [ReactionAggregateValue]
    /// Thread summaries, by root.
    let summaries: [ThreadSummaryValue]

    /// The rows a rebuild of `room` writes, from primary data only.
    static func computed<Store: RelationsReading & ~Copyable>(
        room: RoomNid, ownUser: UserNid?, plaintext: any RelationPlaintextSource, in store: borrowing Store
    ) throws(StoreFailure) -> RelationsRoomModel {
        let stored = try store.query(RoomEventsQuery.ofRoom, room)
        var formulas = RelationFormulas(plaintextSource: plaintext, preloaded: stored)
        let events = stored.compactMap(\.asInput)
        let byNid = Dictionary(events.map { ($0.nid, $0) }, uniquingKeysWith: { first, _ in first })
        var relations: [RelationRowValue] = []
        var assignments: [StoredAssignment] = []
        for event in events {
            if let row = try formulas.row(for: event, in: store) {
                relations.append(row)
            }
            assignments.append(StoredAssignment(event: event.nid, assignment: try formulas.assignment(of: event, in: store)))
        }
        let outgoing = try OutgoingContribution.read(store.query(AllOutgoingRelationsQuery.all, NoBindings()), in: store)
        let inputs = RoomRelationInputs(relations: relations, events: byNid)
        var effective: [EffectiveContentValue] = []
        for event in events {
            effective.append(
                try formulas.effective(
                    of: event, replacements: inputs.replacements[event.nid] ?? [], outgoing: outgoing, in: store))
        }
        var annotatedTargets = Set(inputs.annotations.keys)
        for target in Set(outgoing.compactMap(\.reactionTarget)) where try store.query(EventHomeQuery.of, target).first == room {
            annotatedTargets.insert(target)
        }
        let annotated = annotatedTargets.sorted()
        let aggregates = annotated.flatMap { target in
            ReactionAggregateFormula.aggregates(
                of: target, annotations: inputs.annotations[target] ?? [], outgoing: outgoing, ownUser: ownUser)
        }
        var summaries: [ThreadSummaryValue] = []
        for root in inputs.replies.keys.sorted() {
            let replies = try (inputs.replies[root] ?? []).map { reply throws(StoreFailure) in
                ThreadReplyInput(reply: reply, mainPosition: try MainPosition.of(reply.relating, in: store))
            }
            let mentioned = try formulas.mentioned(inThreadOf: root, replies: replies, own: ownUser, in: store)
            if let summary = ThreadSummaryFormula.summary(
                of: root, replies: replies, rootEvent: try formulas.event(root, in: store), ownUser: ownUser, mentioned: mentioned)
            {
                summaries.append(summary)
            }
        }
        return RelationsRoomModel(
            relations: relations, assignments: assignments, effective: effective, aggregates: aggregates,
            summaries: summaries)
    }

    /// The rows stored for `room`.
    static func stored<Store: RelationsReading & ~Copyable>(room: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> RelationsRoomModel
    {
        RelationsRoomModel(
            relations: try store.query(RoomStoredRelationsQuery.ofRoom, room),
            assignments: try store.query(RoomStoredAssignmentsQuery.ofRoom, room),
            effective: try store.query(RoomStoredEffectiveQuery.ofRoom, room),
            aggregates: try store.query(RoomStoredAggregatesQuery.ofRoom, room),
            summaries: try store.query(RoomStoredSummariesQuery.ofRoom, room))
    }

    /// A model with no rows: the digest of a scope outside every room.
    static let empty = RelationsRoomModel(relations: [], assignments: [], effective: [], aggregates: [], summaries: [])

    /// The digest of every row, section by section.
    var digest: ProjectionDigest {
        var digester = ProjectionDigester()
        RelationsDigest.add(relations, into: &digester)
        RelationsDigest.add(assignments, into: &digester)
        RelationsDigest.add(effective, into: &digester)
        RelationsDigest.add(aggregates, into: &digester)
        RelationsDigest.add(summaries, into: &digester)
        return digester.finish()
    }
}

/// The aggregate inputs of one room, derived from computed relation rows instead of stored ones.
private struct RoomRelationInputs {
    /// Valid replacements by original.
    let replacements: [EventNid: [ReplacementInput]]
    /// Valid annotations by target.
    let annotations: [EventNid: [AnnotationInput]]
    /// Valid thread replies by root.
    let replies: [EventNid: [ThreadReplyRow]]

    /// Groups the valid rows of `relations`, reading each relating event from `events`.
    init(relations: [RelationRowValue], events: [EventNid: RelationEvent]) {
        var replacements: [EventNid: [ReplacementInput]] = [:]
        var annotations: [EventNid: [AnnotationInput]] = [:]
        var replies: [EventNid: [ThreadReplyRow]] = [:]
        for row in relations where row.validity == .valid {
            guard let target = row.targetNid, let event = events[row.relating] else {
                continue
            }
            switch row.kind {
            case .replace:
                replacements[target, default: []].append(
                    ReplacementInput(relating: row.relating, orderTimestamp: row.orderTimestamp, id: event.id))
            case .annotation(let key):
                annotations[target, default: []].append(
                    AnnotationInput(relating: row.relating, sender: row.sender, key: key, firstCommit: event.firstCommit))
            case .thread:
                replies[target, default: []].append(
                    ThreadReplyRow(relating: row.relating, room: row.room, sender: row.sender, firstCommit: event.firstCommit))
            case .reference, .unknown:
                continue
            }
        }
        self.replacements = replacements
        self.annotations = annotations
        self.replies = replies
    }
}

extension OutgoingContribution {
    /// The target of an outgoing reaction.
    var reactionTarget: EventNid? {
        switch self {
        case .reaction(let reaction): reaction.target
        case .edit: nil
        }
    }
}

extension MainPosition {
    /// Where `event` sits in its room's main sequence.
    static func of<Store: RelationsReading & ~Copyable>(_ event: EventNid, in store: borrowing Store)
        throws(StoreFailure) -> MainPosition
    {
        try store.query(MainPositionQuery.ofEvent, event).first.map(MainPosition.placed) ?? .notPlaced
    }
}

/// The stored events of one room, every column the formulas read (ordinary: rebuild and audit only).
private enum RoomEventsQuery: StoreQuery {
    /// The events, by integer.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One event.
    typealias Row = RelationEvent

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.event_nid, r.event_id, e.room_nid, e.sender_nid, e.type, e.state_key, e.origin_ts, e.redaction,
               e.redacted_by, e.raw, e.first_commit, e.timeline_entry
        FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid
        WHERE e.room_nid = ? ORDER BY e.event_nid
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The stored relation rows of one room (ordinary).
private enum RoomStoredRelationsQuery: StoreQuery {
    /// The rows, by relating event.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = RelationRowValue

    /// The SQL.
    var sql: StaticString {
        """
        SELECT relating_nid, room_nid, target_nid, rel_type, raw_rel_type, sender_nid, key, key_norm, validity,
               validity_reason, order_ts
        FROM event_relation WHERE room_nid = ? ORDER BY relating_nid
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The stored thread assignments of one room's events (ordinary).
private enum RoomStoredAssignmentsQuery: StoreQuery {
    /// The rows, by event.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = StoredAssignment

    /// The SQL.
    var sql: StaticString {
        """
        SELECT t.event_nid, t.thread, t.root_nid, t.waits_on
        FROM event AS e JOIN event_thread AS t ON t.event_nid = e.event_nid
        WHERE e.room_nid = ? ORDER BY t.event_nid
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The stored effective content pointers of one room's events (ordinary).
private enum RoomStoredEffectiveQuery: StoreQuery {
    /// The rows, by event.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = EffectiveContentValue

    /// The SQL.
    var sql: StaticString {
        """
        SELECT f.event_nid, f.edit_nid, f.pending_edit_txn, f.edit_count, f.content_version
        FROM event AS e JOIN event_effective AS f ON f.event_nid = e.event_nid
        WHERE e.room_nid = ? ORDER BY f.event_nid
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The stored aggregates of the targets whose home is one room, as their rows record it
/// (`reaction_aggregate_room`; ordinary).
private enum RoomStoredAggregatesQuery: StoreQuery {
    /// The rows, by target then key.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = ReactionAggregateValue

    /// The SQL.
    var sql: StaticString {
        """
        SELECT target_nid, key_norm, count, own_relating_nid, own_txn, first_order FROM reaction_aggregate
        WHERE room_nid = ? ORDER BY target_nid, key_norm
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Every outgoing reaction and edit whose target is a stored event (ordinary: rebuild and audit only).
enum AllOutgoingRelationsQuery: StoreQuery {
    /// The items, in queue order.
    case all

    /// None.
    typealias Bindings = NoBindings
    /// One item.
    typealias Row = OutgoingRelationRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT txn_id, room_nid, kind, target_event_nid, content, lane_seq, created_commit FROM outgoing
        WHERE target_kind = 2 AND kind IN (3, 4) ORDER BY room_nid, lane_seq
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// The home room of an interned event: the room it is stored in, else the room it was first named from (hot:
/// `apply` reads it per touched reaction target and thread root; two primary-key probes).
enum EventHomeQuery: StoreQuery {
    /// The home.
    case of

    /// The event.
    typealias Bindings = EventNid
    /// The room.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString {
        """
        SELECT coalesce(e.room_nid, f.room_nid) FROM event_ref AS f LEFT JOIN event AS e ON e.event_nid = f.event_nid
        WHERE f.event_nid = ?
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per touched target and root.
    var heat: StatementHeat { .hot }
}

extension EventHomeQuery {
    /// The home of `event`, the one room whose relation rows may count for it (a valid annotation or reply lies
    /// in its target's home, `RelationFormulas`), so `apply`, the chunked rebuild and the whole-room rebuild all
    /// read a target's inputs from the same room. Every interned event has one (`event_ref.room_nid` is not
    /// null), so a missing home is a broken store.
    static func home<Store: RelationsReading & ~Copyable>(of event: EventNid, in store: borrowing Store)
        throws(StoreFailure) -> RoomNid
    {
        guard let home = try store.query(EventHomeQuery.of, event).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "relations: a relation target has no home"))
        }
        return home
    }
}

/// The stored summaries of one room's threads (ordinary).
enum RoomStoredSummariesQuery: StoreQuery {
    /// The rows, by root.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid
    /// One row.
    typealias Row = ThreadSummaryValue

    /// The SQL.
    var sql: StaticString {
        """
        SELECT root_nid, room_nid, reply_count, server_count, latest_nid, participated, activity_commit
        FROM thread_summary WHERE room_nid = ? ORDER BY root_nid
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
