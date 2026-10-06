package import FabricCore
package import FabricStore

/// The search projection (DC 14.4, backbone 2.3 table): the blind message index, its coverage counters, and the
/// plaintext room and people directories, maintained in the same transactions as their inputs (C95).
///
/// It runs at the `deferredMarks` stage on `timeline`, `decryption`, `relations`, `redactions`, `summary`,
/// `membership` and `roomState`, and marks `searchCoverage`. `apply` re-examines only the events its `.event`
/// scopes name: an event whose document already holds its current `content_version` costs two indexed reads;
/// any other is classified (`SearchClassifier`) and written by `IndexTransition`. Indexable events are indexed
/// inline, newest first, while the transaction's budget lasts (64 events of at most 4 KB of text each,
/// `InlineIndexBudget`); the rest become `search_pending(overBudget)` for the `searchIndex` job, and events
/// without plaintext `search_pending(awaitingPlaintext)` until EI's `decryption` mark brings them back (C96).
/// Deletions (redaction, eviction, forget) are always inline (SEARCH-04).
///
/// A `.room` scope of `relations` with no `.event` scope of that room (a relations rebuild after repair) leaves
/// a reconcile mark for the job, which compares the room's events with their documents in chunks; `apply` never
/// walks a room.
///
/// FTS5 damage (D15) degrades search only: the message rows and the directory rows are each written inside
/// their own savepoint, and damage met by either rolls back that part alone and requests the rebuild of its
/// tables (`SearchRebuildTarget`), so the transaction carrying the marks commits.
///
/// BB 10.5 change (W6.3): `roomState` joins the inputs of the backbone table, because the room directory holds
/// topics and aliases, which the summary does not carry, so no summary mark follows their change.
///
/// ```swift
/// let registry = try ProjectionRegistry([RelationsIndex(...), RoomSummary(...), SearchIndex(ownUser: me, plaintext: source, clock: clock)])
/// ```
package struct SearchIndex: Projection {
    /// `SearchIndex` (also the name `corruptProjection` carries for FTS5 damage, D15).
    package static let name = ProjectionName.searchIndex
    /// Durable marks for deferred work.
    package static let stage = ProjectionStage.deferredMarks
    /// The inputs of the backbone table, plus `roomState`.
    package static let inputs: Set<InputKind> = [.timeline, .decryption, .relations, .redactions, .summary, .membership, .roomState]
    /// Search coverage.
    package static let output = InputKind.searchCoverage

    /// The account's user, whose own membership changes every member's shared rooms.
    let ownUser: UserId
    /// The classifier over the decrypted payloads.
    let classifier: SearchClassifier
    /// The homeserver clock that bounds document timestamps.
    let clock: any SearchReceiveClock
    /// The per-transaction inline budget.
    let budget: InlineIndexBudget

    /// The projection for `ownUser`'s store.
    package init(ownUser: UserId, plaintext: any SearchPlaintextSource, clock: any SearchReceiveClock) {
        self.ownUser = ownUser
        classifier = SearchClassifier(plaintext: plaintext)
        self.clock = clock
        budget = InlineIndexBudget()
    }

    /// Indexes, re-indexes or removes the dirty events, updates coverage and the directories (O(changed rows)).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let run = SearchIndexRun(classifier: classifier, receiveLimit: clock.receiveLimit(), budget: budget)
        try run.apply(dirty, in: &txn)
        try DirectoryMaintenance.apply(dirty, ownUser: ownUser, in: &txn)
    }

    /// Rewrites the scope's room from primary data: its documents and pending rows are replaced by one pending
    /// row per candidate event, which the `searchIndex` job indexes, and its coverage and directory rows are
    /// recomputed (repair and the audit; DC 14.8 is the account-wide form). It also runs in `sync.repairRoom`'s
    /// rebuild step, so FTS5 damage met here degrades like `apply`: either part rolls back alone, writes what it
    /// can without the damaged tables and requests their rebuild, and the repair transaction commits.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try txn.lookup(roomId) else {
            return
        }
        try SearchRebuild.rebuildRoom(room, id: roomId, classifier: classifier, in: &txn)
        try DirectoryMaintenance.refreshRoom(room, in: &txn)
    }

    /// The digest of what the index should hold for the scope's room, from primary data.
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return SearchDigest.empty
        }
        return try SearchDigest.expected(room: room, classifier: classifier, in: snapshot)
    }

    /// The digest of the index rows stored for the scope's room.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return SearchDigest.empty
        }
        return try SearchDigest.stored(room: room, in: snapshot)
    }
}
