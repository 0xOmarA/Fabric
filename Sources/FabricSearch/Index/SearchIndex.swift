package import FabricCore
package import FabricE2EE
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
    package init(ownUser: UserId, plaintext: any EventPlaintextSource, clock: any SearchReceiveClock, progress: SearchFileProgress? = nil) {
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

    /// Compare each document with its current effective version and check coverage once.
    /// Pending backfill already counts toward coverage, even before its document is written.
    package func matchesRebuild(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .inside(let id) = scope.room, case .interned(let room) = try snapshot.lookup(id) else { return true }
        let candidates = try snapshot.query(SearchRebuildSQL.candidatesByRoom, room)
        let documents = try snapshot.query(SearchRebuildSQL.documentsByRoom, room)
        var expected = CoverageCounts.zero
        for event in Set(candidates).union(documents.map(\.event)).sorted() {
            let classification = try classifier.classify(event, in: snapshot)
            let stored = try StoredStanding.read(event, in: snapshot)
            switch stored {
            case .none:
                guard classification.standing == .notCounted else { return false }
            case .document(let document, _):
                guard classification.standing == stored.standing, classification.counted?.version == document.version else { return false }
            case .pending(let pending) where pending.reason == .awaitingPlaintext:
                guard classification.standing == .waitingForKeys else { return false }
            case .pending:
                guard classification.standing == .indexed,
                      try snapshot.query(EventSQL.contentVersion, event).first == classification.counted?.version else { return false }
            }
            expected.add(classification.standing, 1)
        }
        let reach = try snapshot.query(EventSQL.topItem, room).first?.reach ?? .gapsRemain
        let row = try snapshot.query(SearchCoverageSQL.byRoom, room).first
        var counts = row?.counts ?? .zero
        counts.indexed &+= counts.pending
        counts.pending = 0
        return counts == expected && (row?.reach ?? .gapsRemain) == reach
    }
}
