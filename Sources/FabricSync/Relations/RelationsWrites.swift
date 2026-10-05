internal import FabricCore
internal import FabricStore

/// The writes of the relations index: one upsert and one delete per output table, each marking `relations`
/// at the scopes whose rendering it changes (DC 4.3). Only `RelationsIndex` runs them (backbone 2.3).
enum RelationsWrite {
    /// Writes or replaces a relation row.
    static func put(_ row: RelationRowValue, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        guard case .interned(let target) = row.target else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "relations: a written target is not interned"))
        }
        try txn.execute(
            RelationRowWrite.upsert,
            Parameters(
                row.relating, row.room, target, row.kind.code, row.rawType, row.sender, row.kind.sentKey,
                row.kind.normalizedKey, row.validity.code, row.validity.reason, row.orderTimestamp),
            effect: .changes([.relations: scopes]))
    }

    /// Deletes the relation row of `relating`.
    static func deleteRow(of relating: EventNid, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(RelationDeleteWrite.relation, relating, effect: .changes([.relations: scopes]))
    }

    /// Writes or replaces a thread assignment.
    static func put(_ row: StoredAssignment, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let columns: AssignmentColumns =
            switch row.assignment {
            case .main: AssignmentColumns(kind: .main, root: nil, waitsOn: nil)
            case .thread(let root): AssignmentColumns(kind: .thread, root: try root.written(), waitsOn: nil)
            case .unresolved(let waitsOn): AssignmentColumns(kind: .unresolved, root: nil, waitsOn: try waitsOn.written())
            }
        try txn.execute(
            AssignmentWrite.upsert, Parameters(row.event, columns.kind, columns.root, columns.waitsOn),
            effect: .changes([.relations: scopes]))
    }

    /// Deletes the thread assignment of `event`.
    static func deleteAssignment(of event: EventNid, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(RelationDeleteWrite.assignment, event, effect: .changes([.relations: scopes]))
    }

    /// Writes or replaces an effective content pointer.
    static func put(_ row: EffectiveContentValue, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            EffectiveWrite.upsert,
            Parameters(row.event, row.edit, row.pendingEdit?.rawValue, row.editCount, row.contentVersion),
            effect: .changes([.relations: scopes]))
    }

    /// Deletes the effective content pointer of `event`.
    static func deleteEffective(of event: EventNid, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(RelationDeleteWrite.effective, event, effect: .changes([.relations: scopes]))
    }

    /// Replaces every aggregate of `target` with `rows`, each stored under the target's current home (the room
    /// it is stored in, else the room it was first named from), so a room's aggregates are read through
    /// `reaction_aggregate_room`.
    static func replaceAggregates(
        of target: EventNid, with rows: [ReactionAggregateValue], marking scopes: Set<DirtyScope>,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try txn.execute(RelationDeleteWrite.aggregates, target, effect: .changes([.relations: scopes]))
        guard !rows.isEmpty else {
            return
        }
        guard let home = try txn.query(EventHomeQuery.of, target).first else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "relations: an aggregated target has no home"))
        }
        for row in rows {
            try txn.execute(
                AggregateWrite.insert,
                Parameters(row.target, row.key.text, home, row.count, row.ownRelating, row.ownOutgoing?.rawValue, row.firstOrder),
                effect: .changes([.relations: scopes]))
        }
    }

    /// Whether the stored aggregates of `target` differ from `rows`, or are stored under a room that is no
    /// longer the target's home (its event was stored in another room after it was first named).
    static func aggregatesDiffer(of target: EventNid, from rows: [ReactionAggregateValue], in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard try txn.query(StoredAggregateQuery.ofTarget, target) == rows else {
            return true
        }
        guard !rows.isEmpty else {
            return false
        }
        let homes = try txn.query(StoredAggregateHomeQuery.ofTarget, target)
        return homes != [try txn.query(EventHomeQuery.of, target).first].compactMap(\.self)
    }

    /// Writes or replaces a thread summary.
    static func put(_ row: ThreadSummaryValue, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            SummaryWrite.upsert,
            Parameters(
                row.root, row.room, row.replyCount, row.serverCount, row.latest, row.participation, row.activityCommit),
            effect: .changes([.relations: scopes]))
    }

    /// Deletes the summary of the thread of `root`.
    static func deleteSummary(of root: EventNid, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(RelationDeleteWrite.summary, root, effect: .changes([.relations: scopes]))
    }

    /// Deletes every output row of `room` before a rebuild writes them again.
    static func clear(room: RoomNid, marking scopes: Set<DirtyScope>, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for statement in RoomClearWrite.allCases {
            try txn.execute(statement, room, effect: .changes([.relations: scopes]))
        }
    }
}

/// The columns of a thread assignment.
private struct AssignmentColumns {
    /// `thread`.
    let kind: ThreadAssignmentKind
    /// `root_nid`, present iff in a thread.
    let root: EventNid?
    /// `waits_on`, present iff unresolved.
    let waitsOn: EventNid?
}

extension RelationTargetKey {
    /// The integer a written row stores; a write never meets an un-interned target.
    fileprivate func written() throws(StoreFailure) -> EventNid {
        switch self {
        case .interned(let nid):
            return nid
        case .notInterned:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "relations: a written event is not interned"))
        }
    }
}

/// Writes or replaces an `event_relation` row (hot).
private enum RelationRowWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// relating, room, target, type, raw type, sender, key, normalised key, validity, reason, order timestamp.
    typealias Bindings = Parameters<
        EventNid, RoomNid, EventNid, FabricStore.RelationType, String, UserNid, String?, String?, RelationValidity,
        RelationInvalidReason?, Int64
    >

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_relation (relating_nid, room_nid, target_nid, rel_type, raw_rel_type, sender_nid, key,
                                    key_norm, validity, validity_reason, order_ts)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (relating_nid) DO UPDATE SET
          room_nid = excluded.room_nid, target_nid = excluded.target_nid, rel_type = excluded.rel_type,
          raw_rel_type = excluded.raw_rel_type, sender_nid = excluded.sender_nid, key = excluded.key,
          key_norm = excluded.key_norm, validity = excluded.validity, validity_reason = excluded.validity_reason,
          order_ts = excluded.order_ts
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per changed relation.
    var heat: StatementHeat { .hot }
}

/// Writes or replaces an `event_thread` row (hot).
private enum AssignmentWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// event, kind, root, waited-on event.
    typealias Bindings = Parameters<EventNid, ThreadAssignmentKind, EventNid?, EventNid?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_thread (event_nid, thread, root_nid, waits_on) VALUES (?, ?, ?, ?)
        ON CONFLICT (event_nid) DO UPDATE SET
          thread = excluded.thread, root_nid = excluded.root_nid, waits_on = excluded.waits_on
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per stored event.
    var heat: StatementHeat { .hot }
}

/// Writes or replaces an `event_effective` row (hot).
private enum EffectiveWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// event, edit, queued edit, edit count, content version.
    typealias Bindings = Parameters<EventNid, EventNid?, String?, Int64, [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO event_effective (event_nid, edit_nid, pending_edit_txn, edit_count, content_version)
        VALUES (?, ?, ?, ?, ?)
        ON CONFLICT (event_nid) DO UPDATE SET
          edit_nid = excluded.edit_nid, pending_edit_txn = excluded.pending_edit_txn,
          edit_count = excluded.edit_count, content_version = excluded.content_version
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per stored event.
    var heat: StatementHeat { .hot }
}

/// Inserts a `reaction_aggregate` row (hot).
private enum AggregateWrite: StoreStatement {
    /// The insert.
    case insert

    /// target, grouping key, home room, count, own annotation, own outgoing reaction, first order.
    typealias Bindings = Parameters<EventNid, String, RoomNid, Int64, EventNid?, String?, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO reaction_aggregate (target_nid, key_norm, room_nid, count, own_relating_nid, own_txn, first_order)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per touched target.
    var heat: StatementHeat { .hot }
}

/// Writes or replaces a `thread_summary` row (hot).
private enum SummaryWrite: StoreStatement {
    /// The upsert.
    case upsert

    /// root, room, reply count, server count, latest reply, participation, activity commit.
    typealias Bindings = Parameters<EventNid, RoomNid, Int64, Int64?, EventNid, Participation, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO thread_summary (root_nid, room_nid, reply_count, server_count, latest_nid, participated,
                                    activity_commit)
        VALUES (?, ?, ?, ?, ?, ?, ?)
        ON CONFLICT (root_nid) DO UPDATE SET
          room_nid = excluded.room_nid, reply_count = excluded.reply_count, server_count = excluded.server_count,
          latest_nid = excluded.latest_nid, participated = excluded.participated,
          activity_commit = excluded.activity_commit
        """
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per touched root.
    var heat: StatementHeat { .hot }
}

/// Deletes one output row by its key (hot).
private enum RelationDeleteWrite: StoreStatement {
    /// The relation row of a relating event.
    case relation
    /// The thread assignment of an event.
    case assignment
    /// The effective content pointer of an event.
    case effective
    /// Every aggregate of a target.
    case aggregates
    /// The summary of a root.
    case summary

    /// The key.
    typealias Bindings = EventNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .relation: "DELETE FROM event_relation WHERE relating_nid = ?"
        case .assignment: "DELETE FROM event_thread WHERE event_nid = ?"
        case .effective: "DELETE FROM event_effective WHERE event_nid = ?"
        case .aggregates: "DELETE FROM reaction_aggregate WHERE target_nid = ?"
        case .summary: "DELETE FROM thread_summary WHERE root_nid = ?"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
    /// Runs per changed key.
    var heat: StatementHeat { .hot }
}

/// Deletes every output row of one room (ordinary: `rebuild` only, never on the batch path).
private enum RoomClearWrite: StoreStatement, CaseIterable {
    /// Relation rows of the room's events.
    case relations
    /// Thread assignments of the room's events.
    case assignments
    /// Effective content pointers of the room's events.
    case effective
    /// Aggregates stored under the room as their target's home (`reaction_aggregate_room`).
    case aggregates
    /// Summaries of the room's threads.
    case summaries

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .relations:
            "DELETE FROM event_relation WHERE room_nid = ?"
        case .assignments:
            "DELETE FROM event_thread WHERE event_nid IN (SELECT event_nid FROM event WHERE room_nid = ?)"
        case .effective:
            "DELETE FROM event_effective WHERE event_nid IN (SELECT event_nid FROM event WHERE room_nid = ?)"
        case .aggregates:
            "DELETE FROM reaction_aggregate WHERE room_nid = ?"
        case .summaries:
            "DELETE FROM thread_summary WHERE room_nid = ?"
        }
    }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
