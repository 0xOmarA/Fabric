package import FabricCore
package import FabricE2EE
package import FabricStore

extension SearchFileProgress {
    /// The live index over `file`, sharing the stage's progress: plans from `readers` (the account store's), analyses
    /// with `analyzer`, writes the bridge's token columns (`FabricTextEncoding`).
    package func liveIndex(
        readers: ReaderPool, file: SearchFileConnection, ownUser: UserId, plaintext: any EventPlaintextSource,
        analyzer: any SearchAnalyzing, clock: any SearchReceiveClock, activity: Activity = .untracked
    ) -> SearchFileLiveIndex {
        SearchFileLiveIndex(
            readers: readers, file: file,
            drainer: SearchOutboxDrain(ownUser: ownUser, plaintext: plaintext, analyzer: analyzer, clock: clock),
            progress: self, shape: .standard,
            activity: activity)
    }
}

/// The move's calls on the live index (`SearchMoveWriting`, `docs/research/search-spec-proposal.md#the-search-engine-contract`), for the
/// file whose salt is `salt`: the state from the file's rows and the store's `moved`, the first transaction, and one
/// batch at a time, and the completion stamp once a checkpoint has made the finish durable.
package struct SearchFileMoveWriter: SearchMoveWriting {
    let live: SearchFileLiveIndex
    /// The store's readers, for `moved`.
    let readers: ReaderPool
    /// The current file's salt.
    let salt: SearchFileSalt
    /// The account store's writer, for the completion stamp.
    let store: any SearchFileStateWriting

    /// The move's writer over `live`, for the file of `salt`.
    package init(live: SearchFileLiveIndex, readers: ReaderPool, salt: SearchFileSalt, store: any SearchFileStateWriting) {
        self.live = live
        self.readers = readers
        self.salt = salt
        self.store = store
    }

    /// The file's rows, the salt, and whether the store's `moved` names it.
    package func moveState() async throws(StoreFailure) -> SearchMoveState {
        let rows = try await live.moveRows()
        let moved = try await readers.read { snapshot throws(StoreFailure) in
            try SearchMoveMirror.moved(in: snapshot)
        }.value == salt
        return SearchMoveState(salt: salt.bytes, conversations: rows.mapValues(\.progress), moved: moved)
    }

    /// The first transaction: each conversation's row at its start, and the seeded use facts.
    package func beginMove(_ conversations: [SearchMoveStart]) async throws(StoreFailure) {
        try await live.beginMove(conversations)
    }

    /// One batch of the walk.
    package func writeBatch(_ batch: SearchMoveBatch) async throws(StoreFailure) {
        _ = try await live.writeMoveBatch(
            conversation: batch.conversation, events: batch.events, below: batch.below?.value, done: batch.done,
            lastSent: batch.lastSent)
    }

    /// Records the salt in the account store once the finished walk is durable.
    package func finishMove() async throws(StoreFailure) -> Bool {
        try await live.finishMove(salt: salt, store: store)
    }
}
