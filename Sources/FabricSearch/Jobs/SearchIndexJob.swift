package import FabricCore
package import FabricStore
package import FabricWork
internal import os
internal import Synchronization

/// The `searchIndex` back-fill job (DC 14.4, 5.5: `appOnly`, priority 3): drains `search_pending` in chunks of
/// 200 events (`SearchIndexChunk.standard`; a test composes a smaller one), then the job's work marks (room
/// reconciles, people-directory refreshes, and the room-directory recomputation after a directory rebuild).
///
/// A document chunk reads plaintext and effective content in a snapshot (`prepareChunk`), tokenises and hashes off
/// the writer (`compute`, `@concurrent`), and commits each row whose `content_version` is still the one it read;
/// a row that changed meanwhile is left for the next chunk (backbone 6.3), and a chunk whose rows all changed
/// commits nothing (`discardedStale`). Events waiting for keys are not drained here: EI's `decryption` mark
/// brings them back to the projection (C96).
package struct SearchIndexJob: DeferredJob {
    /// The chunk's planned work.
    package typealias Plan = SearchIndexPlan
    /// The chunk's computed work.
    package typealias Output = SearchIndexPlan

    /// `searchIndex`.
    package static let name = JobName("searchIndex")
    /// The app only: the agent never indexes history (backbone 10.3).
    package static let drainPolicy = DrainPolicy.appOnly
    /// Level 3.
    package static let priority = JobPriority.elevated
    /// Work marks per chunk.
    static let marksPerChunk = 4

    let classifier: SearchClassifier
    /// How many pending rows one chunk takes.
    let chunk: SearchIndexChunk
    /// The clock that bounds document timestamps.
    let clock: any SearchReceiveClock
    /// Counts committed chunks for the `search.inIndexChunk(k)` crash point.
    private let chunks = ChunkCounter()

    /// The job for one account's store; `chunk` is production's 200 documents unless a test needs more chunks from a
    /// small corpus.
    package init(plaintext: any SearchPlaintextSource, clock: any SearchReceiveClock, chunk: SearchIndexChunk = .standard) {
        classifier = SearchClassifier(plaintext: plaintext)
        self.clock = clock
        self.chunk = chunk
    }

    /// Adds the mark that reconciles `room`'s documents with its events from the start.
    static func markReconcile(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: SearchWorkMark.reconcile(room, step: .start).item, priority: MarkPriority(1), in: &txn)
    }

    /// Adds the mark that refreshes `user`'s people-directory row.
    static func markPerson(_ user: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: SearchWorkMark.person(user).item, priority: MarkPriority(0), in: &txn)
    }

    /// Adds the mark that refreshes the people-directory rows of every member of `room`.
    static func markRoomPeople(_ room: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: SearchWorkMark.roomPeople(room, after: nil).item, priority: MarkPriority(0), in: &txn)
    }

    /// Adds the mark that recomputes the room-directory rows of the known rooms after `after`.
    static func markDirectoryRooms(after: RoomNid?, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: SearchWorkMark.directoryRooms(after: after).item, priority: MarkPriority(0), in: &txn)
    }

    /// The next pending rows with their classification, else the next work marks; nothing while a rebuild request
    /// waits, so the verification job's rebuild runs before any further write into the damaged FTS5 table.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<SearchIndexPlan> {
        guard try SearchVerificationJob.requestedRebuilds(in: snapshot).isEmpty else {
            return .drained
        }
        let pending = try snapshot.query(SearchTableSQL.nextPending, Int64(chunk.documents))
        if !pending.isEmpty {
            let key = try snapshot.derivedKey(.searchIndex)
            var items: [PlannedDocument] = []
            for row in pending {
                let classification = try classifier.classify(row.event, in: snapshot)
                let room: RoomId? =
                    switch try classification.counted.map({ counted throws(StoreFailure) in try snapshot.identifier(of: counted.room) }) {
                    case .interned(let id)?: id
                    case .notInterned?, nil: nil
                    }
                items.append(
                    PlannedDocument(
                        event: row.event, version: try snapshot.query(EventSQL.contentVersion, row.event).first,
                        classification: classification, room: room, tokens: nil))
            }
            return .chunk(SearchIndexPlan(work: .documents(key: key, items: items)))
        }
        let marks = try JobMarks.next(job: Self.name, limit: Self.marksPerChunk, in: snapshot)
        guard !marks.isEmpty else {
            return .drained
        }
        return .chunk(SearchIndexPlan(work: .marks(marks.map(\.item))))
    }

    /// Tokenises and hashes the chunk's indexable documents off the writer.
    package func compute(_ plan: SearchIndexPlan) async throws(JobFailure) -> SearchIndexPlan {
        await Self.tokenize(plan)
    }

    /// Commits the rows still current, or works through the marks.
    ///
    /// A document chunk is written inside a savepoint, and so is each mark. When a statement on an FTS5 table
    /// fails with `SQLITE_CORRUPT_VTAB` (D15), the savepoint rolls back, the rows or the mark stay as they were,
    /// and the rebuild of the tables that work writes is requested in this transaction (DC 14.8): the message
    /// index for documents and reconciles, the directories for people and room-row marks. `prepareChunk` then
    /// yields to the rebuild, so the job neither fails into a backoff nor retries the damaged table, and damage
    /// in one family never rebuilds the other.
    ///
    /// The `search.inIndexChunk(k)` crash point (DC 20.3) is reached after the chunk's writes and before its
    /// commit, so a kill there leaves an interrupted write for SQLite to roll back.
    package func commit(_ output: SearchIndexPlan, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let outcome: JobOutcome
        switch output.work {
        case .documents(_, let items):
            do throws(StoreFailure) {
                outcome = try txn.isolated(.account) { inner throws(StoreFailure) in
                    try commitDocuments(items, in: &inner)
                }
            } catch .corruptProjection(SearchIndex.name) {
                Log.search.error("search index damaged while back-filling; rebuild requested")
                try SearchVerificationJob.requestRebuild(of: .messageIndex, in: &txn)
                outcome = .progressed(processed: 0)
            }
        case .marks(let items):
            outcome = try commitMarks(items, in: &txn)
        }
        try SearchCrashSite.reach(CrashPoint("search.inIndexChunk", index: chunks.next()))
        return outcome
    }

    /// Works through the marks, each in its own savepoint; stops at the first one that meets FTS5 damage, leaves
    /// it in place and requests the rebuild of its tables.
    private func commitMarks(_ items: [[UInt8]], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        var done = 0
        for item in items {
            guard let mark = SearchWorkMark(item: item) else {
                try JobMarks.remove(job: Self.name, item: item, in: &txn)
                done += 1
                continue
            }
            do throws(StoreFailure) {
                try txn.isolated(.account) { inner throws(StoreFailure) in
                    // An open directory may already have read the membership commit that queued this work.
                    let effect: StatementEffect = mark.rebuildTarget == .directories ? .changes([.peopleDirectory: [.account]]) : .bookkeeping
                    try JobMarks.remove(job: Self.name, item: item, effect: effect, in: &inner)
                    try work(mark, in: &inner)
                }
            } catch .corruptProjection(SearchIndex.name) {
                Log.search.error("search tables damaged while working through marks; rebuild requested")
                try SearchVerificationJob.requestRebuild(of: mark.rebuildTarget, in: &txn)
                return .progressed(processed: done)
            }
            done += 1
        }
        return .progressed(processed: done)
    }

    /// The tokens of every indexable item, computed on the global concurrent executor.
    @concurrent private static func tokenize(_ plan: SearchIndexPlan) async -> SearchIndexPlan {
        guard case .documents(let key, let items) = plan.work else {
            return plan
        }
        let blind = BlindTokenizer(key: key)
        let tokenized = items.map { item in
            guard case .indexable(_, let text, _) = item.classification, let room = item.room else {
                return item
            }
            return item.with(tokens: DocumentTokens.column(of: text, room: room, blind: blind))
        }
        return SearchIndexPlan(work: .documents(key: key, items: tokenized))
    }

    /// Applies each planned document whose content version is unchanged and whose pending row still exists.
    private func commitDocuments(_ items: [PlannedDocument], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        var deltas: [RoomNid: CoverageCounts] = [:]
        var applied = 0
        let limit = clock.receiveLimit()
        for item in items {
            let old = try StoredStanding.read(item.event, in: txn)
            guard case .pending = old else {
                applied += 1
                continue
            }
            guard try txn.query(EventSQL.contentVersion, item.event).first == item.version else {
                continue
            }
            let decision: IndexingDecision =
                switch (item.classification, item.tokens) {
                case (.indexable, .some(let tokens)): .tokens(tokens)
                case (.indexable, .none): .deferred(.retry)
                case (.notCounted, _), (.unindexable, _), (.waiting, _): .deferred(.retry)
                }
            let fallback = try ContainerRoom.of(item.event, in: txn)
            guard let container = item.classification.counted?.room ?? fallback else {
                try txn.execute(SearchTableSQL.deletePending, item.event, effect: .bookkeeping)
                applied += 1
                continue
            }
            let standing = try IndexTransition(event: item.event, container: container, old: old, fullText: .intact).apply(
                item.classification, decision: decision, receiveLimit: limit, deltas: &deltas, in: &txn)
            if standing == .pending {
                try txn.execute(SearchTableSQL.recordAttempt, item.event, effect: .bookkeeping)
            }
            applied += 1
        }
        try CoverageUpdate.apply(deltas.filter { !$0.value.isZero }, reachRooms: [], in: &txn)
        return applied == 0 ? .discardedStale : .progressed(processed: applied)
    }

    /// Works through one mark.
    private func work(_ mark: SearchWorkMark, in txn: inout WriteTransaction) throws(StoreFailure) {
        switch mark {
        case .reconcile(let room, let step):
            if let next = try RoomReconcile(classifier: classifier, receiveLimit: clock.receiveLimit()).chunk(room, from: step, in: &txn) {
                try JobMarks.add(job: Self.name, item: SearchWorkMark.reconcile(room, step: next).item, priority: MarkPriority(1), in: &txn)
            }
        case .person(let user):
            try PeopleDirectory.refresh(user, in: &txn)
        case .roomPeople(let room, let after):
            if let next = try PeopleDirectory.refreshMembers(of: room, after: after, in: &txn) {
                try JobMarks.add(job: Self.name, item: SearchWorkMark.roomPeople(room, after: next).item, priority: MarkPriority(0), in: &txn)
            }
        case .directoryRooms(let after):
            if let next = try DirectoryRebuild.chunk(after: after, in: &txn) {
                try Self.markDirectoryRooms(after: next, in: &txn)
            }
        }
    }
}

/// A chunk's work: pending documents or work marks.
package struct SearchIndexPlan: Sendable {
    let work: PlannedWork
}

/// The two kinds of chunk.
enum PlannedWork: Sendable {
    /// Pending documents, with the key their tokens are hashed under.
    case documents(key: DerivedKey, items: [PlannedDocument])
    /// Work marks, as stored.
    case marks([[UInt8]])
}

/// One pending event as the snapshot classified it.
struct PlannedDocument: Sendable {
    let event: EventNid
    /// The content version the snapshot read; nil when the event has no effective content.
    let version: [UInt8]?
    /// The classification the snapshot computed.
    let classification: SearchClassification
    /// The event's room ID, for the room token of an indexable document.
    let room: RoomId?
    /// The computed `tokens` column of an indexable document.
    let tokens: String?

    /// The same item with its tokens.
    func with(tokens: String) -> PlannedDocument {
        PlannedDocument(event: event, version: version, classification: classification, room: room, tokens: tokens)
    }
}

/// Reads the container room of an event whose classification names none.
enum ContainerRoom {
    /// The container, or nil when the event is not interned any more.
    static func of(_ event: EventNid, in txn: borrowing WriteTransaction) throws(StoreFailure) -> RoomNid? {
        guard case .interned(let id) = try txn.identifier(of: event), case .interned(let reference) = try txn.lookup(id) else {
            return nil
        }
        return reference.container
    }
}

/// Counts chunks committed in this process, the occurrence index of `search.inIndexChunk(k)`.
final class ChunkCounter: Sendable {
    /// The next index.
    private let value = Mutex(0)

    /// A fresh counter.
    init() {}

    /// The current index, then advances.
    func next() -> Int {
        value.withLock { value in
            defer { value &+= 1 }
            return value
        }
    }
}

/// Crash points of the search jobs (DC 20.3: `search.inIndexChunk`).
enum SearchCrashSite {
    /// Reaches `point`; an armed `fail` rule throws a `storeInvariant` constraint naming the point, which rolls the
    /// chunk's transaction back like any failure, and an armed `terminate` rule kills the process.
    static func reach(_ point: CrashPoint) throws(StoreFailure) {
        guard case .fail = point.reach() else {
            return
        }
        throw .constraint(ConstraintName(kind: .storeInvariant, detail: "injected failure at \(point.text)"))
    }
}

/// How many pending documents one chunk of the `searchIndex` back-fill indexes: a count, so a corpus splits into the
/// same chunks on every machine and in every run, and at least one, so every chunk makes progress.
package struct SearchIndexChunk: Sendable, Equatable {
    /// Production's chunk (DC 14.4): 200 documents, sized for the 50 ms budget of a job chunk.
    package static let standard = SearchIndexChunk(documents: 200)

    /// The documents per chunk, at least 1.
    package let documents: Int

    /// A chunk of `documents` documents, raised to 1 when smaller.
    package init(documents: Int) {
        self.documents = max(documents, 1)
    }
}
