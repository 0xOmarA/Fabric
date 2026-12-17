package import FabricCore
package import FabricStore

/// Maintains coverage and the room and people directories in the transaction that changed them.
/// Changes too large for the inline budget go to the coverage job. A missing decryption key
/// waits for the decryption projection. Redactions and forgetting always take effect inline.
package struct SearchIndex: Projection {
    /// `SearchIndex` (also the name `corruptProjection` carries for FTS5 damage, D15).
    package static let name = ProjectionName.searchIndex
    /// Durable marks for deferred work.
    package static let stage = ProjectionStage.deferredMarks
    /// The inputs of the backbone table, plus `roomState`.
    package static let inputs: Set<InputKind> = [.timeline, .decryption, .relations, .redactions, .summary, .membership, .roomState]
    package static let output = InputKind.searchCoverage

    /// The account's user, whose own membership changes every member's shared rooms.
    let ownUser: UserId
    /// The classifier over the decrypted payloads.
    let classifier: SearchClassifier
    /// The homeserver clock that bounds document timestamps.
    let clock: any SearchReceiveClock
    /// The per-transaction inline budget.
    let budget: InlineIndexBudget
    let progress: SearchFileProgress?

    /// The projection for `ownUser`'s store.
    package init(ownUser: UserId, plaintext: any SearchPlaintextSource, clock: any SearchReceiveClock, progress: SearchFileProgress? = nil) {
        self.progress = progress
        self.ownUser = ownUser
        classifier = SearchClassifier(plaintext: plaintext)
        self.clock = clock
        budget = InlineIndexBudget()
    }

    /// Indexes, re-indexes or removes the dirty events, updates coverage and the directories (O(changed rows)).
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        let run = SearchIndexRun(classifier: classifier, receiveLimit: clock.receiveLimit(), budget: budget)
        try run.apply(dirty, progress: progress, in: &txn)
        try DirectoryMaintenance.apply(dirty, ownUser: ownUser, in: &txn)
    }

    /// Recompute coverage and directory entries from the room's events and state.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try txn.lookup(roomId) else {
            return
        }
        try SearchRebuild.rebuildRoom(room, id: roomId, classifier: classifier, progress: progress, in: &txn)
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
