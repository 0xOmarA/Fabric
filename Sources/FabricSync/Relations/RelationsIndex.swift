package import FabricCore
package import FabricStore

/// The relations projection (DC 8, backbone 2.3): relation rows, thread assignments, effective content,
/// reaction aggregates and thread summaries for events from every source, whether or not the target is
/// stored.
///
/// It runs at the `perEvent` stage on `timeline`, `decryption`, `redactions` and `outgoing` and marks
/// `relations`, which room summaries, unread counts and search read at later stages. `apply` is incremental:
/// it recomputes only the keys reachable from the changed events (their relation rows, the rows naming
/// them, the events whose thread assignment inherits from them, and the touched targets and roots), each
/// with the same per-key formula `rebuild` uses, so incremental results equal a rebuild by construction
/// (`incrementalRelationsEqualRebuild`, C89). A repair rebuilds a room in bounded chunks
/// (`ChunkedRoomRebuild`, `RelationsRebuildRun`), so a room of 20,000 stored events is never rewritten in one
/// transaction.
///
/// Its per-event rows (relation row, thread assignment, effective content) exist only for events that entered
/// their room's timeline (`RelationEvent.asInput`, `event.timeline_entry`, DC 8.1): a state event that only a
/// state block carried gets none until a timeline writer stores it (back-pagination, for example), and `apply`,
/// `rebuild`, the chunked rebuild and `digest` share that one definition, so a state snapshot never leaves the
/// audit a mismatch.
///
/// Input contract with the writers of primary data (DC 4.3):
/// - storing, placing or evicting an event marks `timeline` at `.event(room, event)`; a `.room` scope alone
///   recomputes nothing here, because only event scopes say which keys changed; a state block stores events
///   without that mark, and they are no inputs;
/// - a decryption result that changes marks `decryption` at `.event(room, event)` (EI);
/// - a redaction applied marks `redactions` at `.event(room, target)` (`RedactionCascade`);
/// - an outgoing reaction or edit that is inserted, changed or deleted marks `outgoing` at
///   `.event(room, target)`; a `.room` scope recomputes the targets of the room's current outgoing items.
///
/// ```swift
/// let registry = try ProjectionRegistry([RelationsIndex(ownUser: account, plaintext: payloads), ...])
/// ```
package struct RelationsIndex: Projection {
    /// `RelationsIndex`.
    package static let name = ProjectionName("RelationsIndex")
    /// Per-event derived data.
    package static let stage = ProjectionStage.perEvent
    /// The primary inputs of DC 4.2.
    package static let inputs: Set<InputKind> = [.timeline, .decryption, .redactions, .outgoing]
    /// Relation index rows and effective content.
    package static let output = InputKind.relations

    /// The account's user, whose reactions and thread participation are the user's own.
    private let ownUser: UserId
    /// The decrypted payloads of encrypted events.
    private let plaintext: any RelationPlaintextSource

    /// The projection for `ownUser`'s store, reading decrypted payloads from `plaintext`.
    package init(ownUser: UserId, plaintext: any RelationPlaintextSource) {
        self.ownUser = ownUser
        self.plaintext = plaintext
    }

    /// Recomputes the keys reachable from the dirty events (DC 4.1, O(changed rows)).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var run = RelationsIncrementalRun(ownUser: try ownNid(in: txn), plaintext: plaintext)
        try run.apply(dirty, in: &txn)
    }

    /// Rewrites every output row of the scope's room from primary data (repair and the audit).
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try txn.lookup(roomId) else {
            return
        }
        let model = try RelationsRoomModel.computed(room: room, ownUser: try ownNid(in: txn), plaintext: plaintext, in: txn)
        let marks: Set<DirtyScope> = [.room(roomId)]
        try RelationsWrite.clear(room: room, marking: marks, in: &txn)
        for row in model.relations {
            try RelationsWrite.put(row, marking: marks, in: &txn)
        }
        for row in model.assignments {
            try RelationsWrite.put(row, marking: marks, in: &txn)
        }
        for row in model.effective {
            try RelationsWrite.put(row, marking: marks, in: &txn)
        }
        // Every computed aggregate's target has the room as its home: its annotations are valid rows of the
        // room, which `RelationFormulas` marks `crossRoom` unless the target's home is the room, and its outgoing
        // reactions are taken only for targets whose home is the room.
        for (target, rows) in Dictionary(grouping: model.aggregates, by: \.target).sorted(by: { $0.key < $1.key }) {
            try RelationsWrite.replaceAggregates(of: target, home: room, with: rows, marking: marks, in: &txn)
        }
        for row in model.summaries {
            try RelationsWrite.put(row, marking: marks, in: &txn)
        }
    }

    /// The digest of what `rebuild` would write for the scope's room.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return RelationsRoomModel.empty.digest
        }
        let own = try ownNid(in: snapshot)
        return try RelationsRoomModel.computed(room: room, ownUser: own, plaintext: plaintext, in: snapshot).digest
    }

    /// The digest of the rows stored for the scope's room.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return RelationsRoomModel.empty.digest
        }
        return try RelationsRoomModel.stored(room: room, in: snapshot).digest
    }

    /// Recomputes the summary of every thread of `room` under today's rules, for the counting rule's revision
    /// (`UnreadRuleRevisionJob`): a thread the user was mentioned in, which an older build did not count as theirs,
    /// becomes theirs (the owner's report R18).
    package func refreshThreadSummaries(of room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .interned(let nid) = try txn.lookup(room) else {
            return
        }
        var run = RelationsIncrementalRun(ownUser: try ownNid(in: txn), plaintext: plaintext)
        for root in try txn.query(UnreadScopeSQL.threadRoots, nid) {
            try run.recomputeSummary(of: root, in: &txn)
        }
    }

    /// The user's integer, or `nil` while the store has never interned the user (then nothing is the
    /// user's own yet).
    private func ownNid<Store: RelationsReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> UserNid? {
        switch try store.lookup(ownUser) {
        case .interned(let nid): nid
        case .notInterned: nil
        }
    }
}

extension RelationsIndex: ChunkedRoomRebuild {
    /// Where the room's rebuild stands between two chunks.
    package typealias RebuildCursor = RelationsRebuildCursor

    /// Rewrites the next part of the room's rows from primary data until `budget` is spent.
    package func rebuildChunk(
        of roomId: RoomId, from position: RoomRebuildPosition<RelationsRebuildCursor>, within budget: RoomRebuildBudget,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> RoomRebuildChunk<RelationsRebuildCursor> {
        guard case .interned(let room) = try txn.lookup(roomId) else {
            return .finished
        }
        let run = RelationsRebuildRun(room: room, roomId: roomId, ownUser: try ownNid(in: txn), plaintext: plaintext)
        return try run.chunk(from: RelationsRebuildPhase(position), within: budget, in: &txn)
    }
}
