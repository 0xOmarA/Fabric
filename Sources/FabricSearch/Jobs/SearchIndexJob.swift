internal import FabricCore
package import FabricE2EE
package import FabricStore
package import FabricWork
internal import Synchronization
internal import os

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
    package init(plaintext: any EventPlaintextSource, clock: any SearchReceiveClock, chunk: SearchIndexChunk = .standard) {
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

    /// Repairs have priority over normal marks so a broken directory cannot block its own rebuild.
    package static func requestRebuild(of target: SearchRebuildTarget, in txn: inout WriteTransaction) throws(StoreFailure) {
        try JobMarks.add(job: name, item: [target.rawValue], priority: MarkPriority(-1), in: &txn)
    }

    package static func requestedRebuilds(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Set<SearchRebuildTarget> {
        let marks = try JobMarks.next(job: name, limit: 2, in: snapshot)
        return Set(marks.compactMap { $0.item.count == 1 ? SearchRebuildTarget(rawValue: $0.item[0]) : nil })
    }

    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<SearchIndexPlan> {
        let repairs = try Self.requestedRebuilds(in: snapshot)
        if !repairs.isEmpty {
            return .chunk(SearchIndexPlan(work: .repair(repairs)))
        }
        let limit = Int64(chunk.documents)
        let pending = try snapshot.query(SearchTableSQL.nextPending, limit).map(\.event)
        if !pending.isEmpty {
            return .chunk(try plan(pending, in: snapshot))
        }
        let marks = try JobMarks.next(job: Self.name, limit: Self.marksPerChunk, in: snapshot)
        if !marks.isEmpty {
            return .chunk(SearchIndexPlan(work: .marks(marks.map(\.item))))
        }
        let upgrade = try snapshot.query(SearchTableSQL.nextUpgrade, limit).map(\.event)
        return upgrade.isEmpty ? .drained : .chunk(try plan(upgrade, in: snapshot))
    }

    private func plan(_ events: [EventNid], in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchIndexPlan {
        var items: [PlannedDocument] = []
        for event in events {
            items.append(PlannedDocument(
                event: event, version: try snapshot.query(EventSQL.contentVersion, event).first,
                classification: try classifier.classify(event, in: snapshot)))
        }
        return SearchIndexPlan(work: .documents(key: try snapshot.derivedKey(.searchIndex), items: items))
    }

    @concurrent
    package func compute(_ plan: SearchIndexPlan) async throws(JobFailure) -> SearchIndexPlan {
        guard case .documents(let key, var items) = plan.work else { return plan }
        for index in items.indices {
            if case .indexable(_, let text, _) = items[index].classification {
                items[index].decision = .hint(RecoveryHint.make(text, key: key))
            }
        }
        return SearchIndexPlan(work: .documents(key: key, items: items))
    }

    /// A broken directory mark rolls back on its own and queues a repair for the next chunk.
    package func commit(_ output: SearchIndexPlan, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        let outcome: JobOutcome
        switch output.work {
        case .repair(let targets):
            for target in targets {
                try JobMarks.remove(job: Self.name, item: [target.rawValue], in: &txn)
                switch target {
                case .directories: try DirectoryRebuild.rebuildAll(in: &txn)
                case .messageIndex: try SearchRebuild.rebuildAll(in: &txn)
                }
            }
            outcome = .progressed(processed: targets.count)
        case .documents(_, let items):
            outcome = try commitDocuments(items, in: &txn)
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
                try Self.requestRebuild(of: mark.rebuildTarget, in: &txn)
                return .progressed(processed: done)
            }
            done += 1
        }
        return .progressed(processed: done)
    }

    private func commitDocuments(_ items: [PlannedDocument], in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        var deltas: [RoomNid: CoverageCounts] = [:]
        var applied = 0
        let limit = clock.receiveLimit()
        for item in items {
            let old = try StoredStanding.read(item.event, in: txn)
            switch old {
            case .pending: break
            case .document(let document, _) where document.legacy: break
            default:
                applied += 1
                continue
            }
            guard try txn.query(EventSQL.contentVersion, item.event).first == item.version else {
                continue
            }
            let container: RoomNid
            if let counted = item.classification.counted {
                container = counted.room
            } else if case .document(let document, _) = old {
                container = document.room
            } else if let room = try ContainerRoom.of(item.event, in: txn) {
                container = room
            } else {
                try txn.execute(SearchTableSQL.deletePending, item.event, effect: .bookkeeping)
                applied += 1
                continue
            }
            let standing = try IndexTransition(event: item.event, container: container, old: old).apply(
                item.classification, decision: item.decision, receiveLimit: limit, deltas: &deltas, in: &txn)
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

/// Single-byte repair marks retain priority over directory and reconciliation marks after restart.
package enum SearchRebuildTarget: UInt8, Sendable {
    case messageIndex = 5
    case directories = 6
}

enum PlannedWork: Sendable {
    case repair(Set<SearchRebuildTarget>)
    /// Pending and pre-upgrade coverage rows, with their account key.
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
    var decision: IndexingDecision = .deferred(.retry)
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
