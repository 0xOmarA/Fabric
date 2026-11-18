package import FabricCore
package import FabricSearch
package import FabricStore

/// The search file attached to a store connection of the writer's own, as the app writes it.
extension SearchFileConnection: SearchFileStorage {}

/// The search file writer as the owner runs it (search engine options 4.4): the store stage that writes the outbox in
/// the store's own transactions, and the live index that drains it into the file. Both halves share one
/// `SearchFileProgress`, so they are only ever made here: the stage first, registered with the store's projections
/// before the store's writer opens, then the live index once the search file is open
/// (`SearchFileHandle.writerConnection()`).
///
/// ```swift
/// let parts = SearchFileWriterParts()
/// projections.append(parts.stage)                                   // before the store's writer opens
/// let live = parts.liveIndex(readers: readers, file: try handle.writerConnection(), ownUser: me,
///                            plaintext: plaintext, analyzer: analyzer, clock: clock)
/// _ = try await live.recover()                                      // once, before the first drain and the move
/// // after each store commit: _ = try await live.drain()
/// ```
package struct SearchFileWriterParts: Sendable {
    /// What the file holds, as the stage and the live index share it.
    package let progress: SearchFileProgress
    /// The store stage.
    package let stage: SearchFileStage

    /// New parts; nothing is known of the file until the live index recovers.
    package init() {
        let progress = SearchFileProgress()
        self.progress = progress
        stage = SearchFileStage(progress: progress)
    }

    /// The live index over `file`, sharing the stage's progress: plans from `readers` (the account store's), analyses
    /// with `analyzer`, writes the bridge's token columns (`FabricTextEncoding`).
    package func liveIndex(
        readers: ReaderPool, file: any SearchFileStorage, ownUser: UserId, plaintext: any SearchPlaintextSource,
        analyzer: any SearchAnalyzing, clock: any SearchReceiveClock, activity: Activity = .untracked
    ) -> SearchFileLiveIndex {
        SearchFileLiveIndex(
            readers: readers, file: file,
            drainer: SearchOutboxDrain(ownUser: ownUser, plaintext: plaintext, analyzer: analyzer, clock: clock),
            writer: SearchFileWriter(encoding: FabricTextEncoding(), analyzer: analyzer), progress: progress, shape: .standard,
            activity: activity)
    }
}

extension SearchFileLiveIndex {
    /// The handle replaced the file (`SearchFileHandle.onReplace`: a damaged file, or a key change's new file): the
    /// drain writes `file` from now on, from the commit `file` holds, redoing the outbox rows above it; the damage mark
    /// and what was durable in the old file are forgotten, and so is a finished move, which the new file proves again.
    package func reopen(_ file: any SearchFileStorage) async throws(StoreFailure) -> SearchWriteCounts {
        try await finishGenerationChange(file)
    }
}

/// The move's calls on the live index (`SearchMoveWriting`, `docs/research/search-spec-proposal.md#the-search-engine-contract`), for the
/// file whose salt is `salt`: the state from the file's rows and the store's `moved`, the first transaction, and one
/// batch at a time, each through the live index's one gate. After every batch and every read of the state it asks the
/// live index to mirror a finished move (`mirrorMoved(salt:)`), so the store says moved once a checkpoint made the
/// finish durable.
package struct SearchFileMoveWriter: SearchMoveWriting {
    /// The live index.
    let live: SearchFileLiveIndex
    /// The store's readers, for `moved`.
    let readers: ReaderPool
    /// The current file's salt.
    let salt: [UInt8]

    /// The move's writer over `live`, for the file of `salt`.
    package init(live: SearchFileLiveIndex, readers: ReaderPool, salt: [UInt8]) {
        self.live = live
        self.readers = readers
        self.salt = salt
    }

    /// The file's rows, the salt, and whether the store's `moved` names it.
    package func moveState() async throws(StoreFailure) -> SearchMoveState {
        _ = try await live.mirrorMoved(salt: salt)
        let rows = try await live.moveRows()
        let moved = try await readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(StoreMovedQuery.value, SearchStateKey.moved.rawValue).first
        }.value == salt
        var conversations: [RoomId: SearchMoveProgress] = [:]
        for (room, row) in rows {
            conversations[room] = SearchMoveProgress(
                below: row.below.flatMap { try? EventNid($0) }, done: row.done > 0, toMove: Int(row.toMove), moved: Int(row.moved))
        }
        return SearchMoveState(salt: salt, conversations: conversations, moved: moved)
    }

    /// The first transaction: each conversation's row at its start, and the seeded use facts.
    package func beginMove(_ conversations: [SearchMoveStart], uses: [SearchMoveUse]) async throws(StoreFailure) {
        try await live.beginMove(
            conversations.map { SearchFileMoveStart(room: $0.room, toMove: Int64($0.toMove), below: $0.below.value) },
            uses: uses.map(Self.use))
    }

    /// One batch, then the mirror of a finished move.
    package func writeBatch(_ batch: SearchMoveBatch) async throws(StoreFailure) -> SearchMoveBatchWork {
        let work = try await live.writeMoveBatch(
            conversation: batch.conversation, events: batch.events, below: batch.below?.value, done: batch.done,
            uses: batch.uses.map(Self.use))
        _ = try await live.mirrorMoved(salt: salt)
        return SearchMoveBatchWork(written: Int(work.written), unchanged: Int(work.unchanged), statementSteps: work.readerSteps)
    }

    /// The writer's use event of a seeded fact.
    static func use(_ fact: SearchMoveUse) -> UseEvent {
        switch fact {
        case .opened(let room, let atMs): .openedConversation(room, atMs: atMs)
        case .sent(let room, let atMs): .sent(room, atMs: atMs)
        }
    }
}

/// The store's `SearchStateKey.moved` (a salt, as bytes).
enum StoreMovedQuery: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The salt.
    typealias Row = [UInt8]

    /// The SQL; a seek on the primary key.
    var sql: StaticString { "SELECT value FROM search_state WHERE key = ? AND typeof(value) = 'blob'" }
    /// The search module.
    var module: SchemaModuleID { .search }
}
