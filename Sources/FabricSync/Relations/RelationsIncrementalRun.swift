internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// One incremental run of `RelationsIndex.apply` (DC 4.1: O(changed rows)).
///
/// The run recomputes, in order: the relation rows of the changed events and of the events relating to
/// them (a stored target changes the validity of rows naming it); the thread assignments reachable from
/// them, following dependents only while an assignment actually changes; the effective content of changed
/// events and touched originals; the aggregates of touched targets; the summaries of touched roots. Each
/// key is compared with its stored row and written only when it differs, so marks name real changes.
struct RelationsIncrementalRun {
    /// The user's integer, when interned.
    private let ownUser: UserNid?
    /// The per-key formulas with this run's caches.
    private var formulas: RelationFormulas
    /// Change-feed scopes resolved so far.
    private var scopes = RelationScopes()
    /// The keys whose aggregates the relation rows touched.
    private var touched = TouchedKeys()

    /// A run for `ownUser` reading payloads from `plaintext`.
    init(ownUser: UserNid?, plaintext: any RelationPlaintextSource) {
        self.ownUser = ownUser
        formulas = RelationFormulas(plaintextSource: plaintext)
    }

    /// Applies the dirty marks of the projection's inputs.
    mutating func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let changed = try changedEvents(dirty, in: txn)
        let outgoingTargets = try outgoingTargets(dirty, in: txn)
        var relationWork = Set(changed)
        for event in changed {
            relationWork.formUnion(try txn.query(RelationDependentQuery.relatingTo, event))
        }
        for event in relationWork.sorted() {
            try recomputeRow(of: event, in: &txn)
        }
        try propagateAssignments(from: relationWork.sorted(), in: &txn)
        for event in Set(changed).union(touched.originals).union(outgoingTargets).sorted() {
            try recomputeEffective(of: event, in: &txn)
        }
        for target in touched.targets.union(outgoingTargets).sorted() {
            try recomputeAggregates(of: target, in: &txn)
        }
        for root in touched.roots.union(changed).sorted() {
            try recomputeSummary(of: root, in: &txn)
        }
    }

    /// The events named by `.event` scopes of `timeline`, `decryption` and `redactions`.
    private func changedEvents(_ dirty: DirtySet, in txn: borrowing WriteTransaction) throws(StoreFailure) -> [EventNid] {
        var events: Set<EventNid> = []
        for kind in [InputKind.timeline, .decryption, .redactions] {
            for case .event(_, let id) in dirty.scopes(of: kind) {
                if case .interned(let reference) = try txn.lookup(id) {
                    events.insert(reference.nid)
                }
            }
        }
        return events.sorted()
    }

    /// The targets whose provisional contributions may have changed: `.event` scopes of `outgoing`, and the
    /// current outgoing relation targets of rooms marked as a whole.
    private func outgoingTargets(_ dirty: DirtySet, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> Set<EventNid>
    {
        var targets: Set<EventNid> = []
        for scope in dirty.scopes(of: .outgoing) {
            switch scope {
            case .event(_, let id):
                if case .interned(let reference) = try txn.lookup(id) {
                    targets.insert(reference.nid)
                }
            case .room(let roomId):
                if case .interned(let room) = try txn.lookup(roomId) {
                    targets.formUnion(try txn.query(OutgoingRelationQuery.ofRoom, room.value).map(\.target))
                }
            case .account, .thread, .user:
                continue
            }
        }
        return targets
    }

    /// Recomputes the relation row of `event` and records the keys its old and new rows touch.
    private mutating func recomputeRow(of event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let old = try txn.query(StoredRelationQuery.byRelating, event).first
        let relating = try formulas.event(event, in: txn)
        if let relating, case .relation(.replace(target: let original)) = relating.link {
            // An edit of an evicted original: the store's word moves to the edit (DC 3.6 "search_kept"). Only a row that
            // exists changes, so an edit of a stored original writes nothing here.
            try SearchKeptRows.replace(original, byEdit: relating.id, in: &txn)
        }
        let input = relating?.asInput
        let new = try input.flatMap { input throws(StoreFailure) in try formulas.row(for: input, in: txn) }
        touched.record(old)
        touched.record(new)
        guard old != new else {
            return
        }
        let marks = try scopes.event(event, in: txn)
        if let new, new.isValid(.replace), let relating {
            // An edit now replaces the text the original showed: its earlier copies (the preview, the search text) are
            // rewritten, and the write-ahead log is folded so their earlier page images go too (`RemovalFold`).
            try RemovalFold.mark(removing: relating.id, in: &txn)
        }
        if let new {
            try RelationsWrite.put(new, marking: marks, in: &txn)
        } else {
            try RelationsWrite.deleteRow(of: event, marking: marks, in: &txn)
        }
    }

    /// Recomputes thread assignments from `seeds`, following an event's dependents (relations naming it,
    /// events waiting for it, its redaction) only when its assignment changed; each event is computed once,
    /// because the formula reads the chain from primary data and not from stored assignments.
    private mutating func propagateAssignments(from seeds: [EventNid], in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        var queue = seeds
        var visited: Set<EventNid> = []
        while let event = queue.popLast() {
            guard visited.insert(event).inserted else {
                continue
            }
            let old = try txn.query(StoredAssignmentQuery.ofEvent, event).first
            let input = try formulas.event(event, in: txn)?.asInput
            let new = try input.map { input throws(StoreFailure) in
                StoredAssignment(event: event, assignment: try formulas.assignment(of: input, in: txn))
            }
            guard old != new else {
                continue
            }
            let marks = try scopes.event(event, in: txn)
            if let new {
                try RelationsWrite.put(new, marking: marks, in: &txn)
            } else {
                try RelationsWrite.deleteAssignment(of: event, marking: marks, in: &txn)
            }
            queue.append(contentsOf: try txn.query(RelationDependentQuery.relatingTo, event))
            queue.append(contentsOf: try txn.query(RelationDependentQuery.waitingOn, event))
            if case .redacted(let redaction)? = input?.redaction {
                queue.append(redaction)
            }
        }
    }

    /// Recomputes the effective content pointer of `event`.
    private mutating func recomputeEffective(of event: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let old = try txn.query(StoredEffectiveQuery.ofEvent, event).first
        let new: EffectiveContentValue?
        if let input = try formulas.event(event, in: txn)?.asInput {
            let outgoing = try OutgoingContribution.read(txn.query(OutgoingRelationQuery.ofTarget, event.value), in: txn)
            new = try formulas.effective(
                of: input, replacements: try txn.query(ReplacementInputQuery.ofTarget, Parameters(event, input.room)), outgoing: outgoing,
                in: txn)
        } else {
            new = nil
        }
        guard old != new else {
            return
        }
        let marks = try scopes.event(event, in: txn)
        if let new {
            try RelationsWrite.put(new, marking: marks, in: &txn)
        } else {
            try RelationsWrite.deleteEffective(of: event, marking: marks, in: &txn)
        }
    }

    /// Recomputes every reaction aggregate of `target`.
    private mutating func recomputeAggregates(of target: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let home = try EventHomeQuery.home(of: target, in: txn)
        let outgoing = try OutgoingContribution.read(txn.query(OutgoingRelationQuery.ofTarget, target.value), in: txn)
        let new = ReactionAggregateFormula.aggregates(
            of: target, annotations: try txn.query(AnnotationInputQuery.ofTarget, Parameters(target, home)), outgoing: outgoing,
            ownUser: ownUser)
        guard try RelationsWrite.aggregatesDiffer(of: target, home: home, from: new, in: txn) else {
            return
        }
        try RelationsWrite.replaceAggregates(
            of: target, home: home, with: new, marking: try scopes.event(target, in: txn), in: &txn)
    }

    /// Recomputes the summary of the thread of `root`.
    mutating func recomputeSummary(of root: EventNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        var replies: [ThreadReplyInput] = []
        let home = try EventHomeQuery.home(of: root, in: txn)
        for reply in try txn.query(ThreadReplyInputQuery.ofRoot, Parameters(root, home)) {
            replies.append(ThreadReplyInput(reply: reply, mainPosition: try MainPosition.of(reply.relating, in: txn)))
        }
        let mentioned = try formulas.mentioned(inThreadOf: root, replies: replies, own: ownUser, in: txn)
        let new = ThreadSummaryFormula.summary(
            of: root, replies: replies, rootEvent: try formulas.event(root, in: txn), ownUser: ownUser, mentioned: mentioned)
        let old = try txn.query(StoredSummaryQuery.ofRoot, root).first
        guard old != new else {
            return
        }
        let marks = try scopes.thread(root, in: txn)
        if let new {
            try RelationsWrite.put(new, marking: marks, in: &txn)
        } else {
            try RelationsWrite.deleteSummary(of: root, marking: marks, in: &txn)
        }
    }
}

/// The aggregate keys touched by recomputed relation rows: both a row's old and its new target, because a
/// row that leaves a target changes that target's aggregate as much as the one it joins.
private struct TouchedKeys {
    /// Originals of replacement rows.
    private(set) var originals: Set<EventNid> = []
    /// Targets of annotation rows.
    private(set) var targets: Set<EventNid> = []
    /// Roots of thread rows.
    private(set) var roots: Set<EventNid> = []

    /// Records the target of `row`, if any.
    mutating func record(_ row: RelationRowValue?) {
        guard let row, let target = row.targetNid else {
            return
        }
        switch row.kind {
        case .replace: originals.insert(target)
        case .annotation: targets.insert(target)
        case .thread: roots.insert(target)
        case .reference, .unknown: break
        }
    }
}

/// Resolves the change-feed scopes of written rows, remembering room IDs.
struct RelationScopes {
    /// Room IDs resolved so far.
    private var rooms: [RoomNid: RoomId] = [:]

    /// `.room` and `.event` scopes of an event, located by its container room; empty when the event's
    /// integer is not interned (which a written row never names).
    mutating func event<Store: RelationsReading & ~Copyable>(_ event: EventNid, in store: borrowing Store)
        throws(StoreFailure) -> Set<DirtyScope>
    {
        guard case .interned(let id) = try store.identifier(of: event), case .interned(let reference) = try store.lookup(id),
            let room = try room(reference.container, in: store)
        else {
            return []
        }
        return [.room(room), .event(room, id)]
    }

    /// The event scopes of a thread root plus its `.thread` scope.
    mutating func thread<Store: RelationsReading & ~Copyable>(_ root: EventNid, in store: borrowing Store)
        throws(StoreFailure) -> Set<DirtyScope>
    {
        let scopes = try event(root, in: store)
        let threads = scopes.compactMap { scope -> DirtyScope? in
            guard case .event(let room, let id) = scope else {
                return nil
            }
            return .thread(room, root: id)
        }
        return scopes.union(threads)
    }

    /// The room ID of `room`.
    private mutating func room<Store: RelationsReading & ~Copyable>(_ room: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> RoomId?
    {
        if let known = rooms[room] {
            return known
        }
        guard case .interned(let id) = try store.identifier(of: room) else {
            return nil
        }
        rooms[room] = id
        return id
    }
}
