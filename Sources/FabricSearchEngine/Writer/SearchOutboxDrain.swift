package import FabricCore
internal import FabricJSON
internal import FabricRichText
package import FabricSearch
package import FabricStore
internal import os
internal import Synchronization

/// The live path's second half (search engine options 4.4): the outbox rows above the search file's `appliedCommit`,
/// read from one store snapshot, each turned into the search-file change the message's state now calls for.
///
/// Every row is decided from what the store holds now, not from what the row says happened, so the order in which the
/// pieces of a message arrived does not matter: an edit stored before its original, a redaction before the edit, a key
/// after the redaction, the same event twice all end as the store's current state says. A message whose event row is
/// gone (evicted) keeps its record.
package struct SearchOutboxDrain: Sendable {
    /// The account's own user (`own`).
    let ownUser: UserId
    /// The classifier the blind index uses, for the effective text.
    let classifier: SearchClassifier
    /// The analyser.
    let analyzer: any SearchAnalyzing
    /// The homeserver clock that bounds document keys (DC 14.3).
    let clock: any SearchReceiveClock

    /// A drain for `ownUser`'s store.
    package init(
        ownUser: UserId, plaintext: any SearchPlaintextSource, analyzer: any SearchAnalyzing, clock: any SearchReceiveClock
    ) {
        self.ownUser = ownUser
        classifier = SearchClassifier(plaintext: plaintext)
        self.analyzer = analyzer
        self.clock = clock
    }

    /// The changes the outbox rows above `applied` call for, read in one snapshot, before analysis: the first
    /// `rowLimit` rows in commit order, extended to the end of the last commit they reach, so the applied commit always
    /// lands on a commit's end. When rows lie beyond that chunk and the newest commit holds at most `aheadLimit` rows
    /// (a live sync's batch, not a page of history) and is newer than `aheadDone`, its rows are planned first as well:
    /// a new message never waits behind history. They are planned again in order later, which changes nothing then.
    ///
    /// A search file that claims a commit the store has not made (an older store put back) is trusted for nothing:
    /// every row is redone.
    package func plan(
        after applied: Int64, rowLimit: Int, aheadLimit: Int, aheadDone: Int64, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> DrainPlan {
        let stepsBefore = snapshot.statementSteps
        let current = try snapshot.query(StoreCommitQuery.current, NoBindings()).first ?? 0
        let storeSeen = try snapshot.query(StoreSeenAppliedQuery.value, StoreSeenApplied.key).first ?? 0
        let floor = applied > current ? 0 : applied
        var rows = try snapshot.query(OutboxQuery.after, .after(floor, limit: Int64(rowLimit)))
        if rows.count == rowLimit, let last = rows.last {
            rows += try snapshot.query(OutboxQuery.restOfCommit, .rest(of: last.writtenCommit, after: last.seq))
        }
        let through = rows.last?.writtenCommit
        var ahead: [OutboxRow] = []
        var aheadCommit: Int64?
        if let through, let newest = try snapshot.query(OutboxNewestQuery.newest, NoBindings()).first,
            newest.commit > through, newest.commit > aheadDone, newest.rows <= aheadLimit
        {
            ahead = try snapshot.query(OutboxQuery.ofCommit, .commit(newest.commit))
            aheadCommit = newest.commit
        }
        var changes: [PlannedChange] = []
        var waiting: Int64 = 0
        var unresolved: Int64 = 0
        let receiveLimit = clock.receiveLimit()
        for row in ahead + rows {
            switch row.change {
            case .removal:
                guard let event = row.event else {
                    unresolved += 1
                    continue
                }
                changes.append(.remove(event))
            case .conversationRemoval:
                changes.append(.removeConversation(row.room))
            case .upsert:
                guard let event = row.event, case .interned(let reference) = try snapshot.lookup(event) else {
                    continue
                }
                switch try planUpsert(reference.nid, receiveLimit: receiveLimit, in: snapshot) {
                case .write(let record):
                    changes.append(.write(record))
                case .replaceText(let target, let text, let version):
                    changes.append(.replaceText(target, text: text, version: version))
                case .remove(let event):
                    changes.append(.remove(event))
                case .waitingForKey:
                    waiting += 1
                case .keep:
                    continue
                case .unresolved:
                    unresolved += 1
                }
            }
        }
        let verdict: SearchFileVerdict =
            if applied < storeSeen {
                .rebuild(.fileBehindStore)
            } else if applied > current {
                .rebuild(.fileAheadOfStore)
            } else {
                .consistent
            }
        return DrainPlan(
            changes: changes, rows: rows.count, aheadRows: ahead.count, through: through, aheadCommit: aheadCommit, waiting: waiting,
            unresolved: unresolved, verdict: verdict, readerSteps: snapshot.statementSteps &- stepsBefore)
    }

    /// The changes `events` call for, from what the store holds now (the move's and a rebuild's entry, search move
    /// section 2): each event planned as an outbox upsert row is (`planUpsert`), so an edit, a redaction or a key that
    /// came is decided from the store's present state. An event the store does not hold, or holds as no searchable
    /// message, is skipped (`skipped`), never an error.
    package func plan(
        events: [EventId], removingUnvouched: Bool = false, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> EventsPlan {
        let stepsBefore = snapshot.statementSteps
        let receiveLimit = clock.receiveLimit()
        var changes: [PlannedChange] = []
        var waiting: Int64 = 0
        var skipped: Int64 = 0
        for event in events {
            guard case .interned(let reference) = try snapshot.lookup(event) else {
                if removingUnvouched, try SearchKeptRows.fact(of: event, in: snapshot) == nil {
                    changes.append(.remove(event))
                } else {
                    skipped += 1
                }
                continue
            }
            switch try planUpsert(reference.nid, receiveLimit: receiveLimit, in: snapshot) {
            case .write(let record):
                changes.append(.write(record))
            case .replaceText(let target, let text, let version):
                changes.append(.replaceText(target, text: text, version: version))
            case .remove(let removed):
                changes.append(.remove(removed))
            case .waitingForKey:
                waiting += 1
            case .keep where removingUnvouched:
                if try SearchKeptRows.fact(of: event, in: snapshot) == nil {
                    changes.append(.remove(event))
                } else {
                    skipped += 1
                }
            case .keep, .unresolved:
                skipped += 1
            }
        }
        return EventsPlan(changes: changes, waiting: waiting, skipped: skipped, readerSteps: snapshot.statementSteps &- stepsBefore)
    }

    /// What one upsert row becomes.
    private func planUpsert(_ event: EventNid, receiveLimit: ServerInstant, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> UpsertOutcome
    {
        guard let facts = try snapshot.query(EventFactsQuery.byNid, event).first else {
            return .keep
        }
        guard case .interned(let eventId) = try snapshot.identifier(of: event) else {
            return .unresolved
        }
        if let target = Self.replacedTarget(facts.raw), try Self.holdsNoRow(of: target, in: snapshot) {
            return try editOfEvicted(target, edit: eventId, nid: event, facts: facts, in: snapshot)
        }
        switch try classifier.classify(event, in: snapshot) {
        case .waiting:
            return .waitingForKey
        case .notCounted, .unindexable:
            return .remove(eventId)
        case .indexable(let counted, let text, let kind):
            guard case .interned(let room) = try snapshot.identifier(of: counted.room),
                case .interned(let sender) = try snapshot.identifier(of: facts.sender)
            else {
                return .unresolved
            }
            let content = try self.content(of: event, facts: facts, in: snapshot)
            let threadRoot = Self.threadRoot(facts.raw)
            let record = SearchRecord(
                key: SearchDocKey.first(of: ClampedTimestamp(counted.originTimestamp, receivedBy: receiveLimit)), event: eventId,
                room: room, sender: sender, threadRoot: threadRoot,
                kinds: kinds(
                    text: text, kind: kind, sender: sender, threadRoot: threadRoot, msgtype: Self.msgtype(content), edited: facts.edited),
                contentVersion: counted.version, text: UserText(text))
            return .write(record)
        }
    }

    /// An edit whose original the store no longer holds (evicted): its new text replaces the record's under the version
    /// the store now keeps for the original (`SearchKeptRows.editVersion(of:)`, which the relations index wrote with the
    /// edit), so the record is vouched for again once the writer indexed it; waiting while the edit is not decrypted.
    private func editOfEvicted(
        _ target: EventId, edit: EventId, nid: EventNid, facts: EventFacts, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> UpsertOutcome {
        if facts.type == SearchClassifier.encryptedType,
            case .waiting = try snapshot.searchPlaintext(of: nid, from: classifier.plaintext)
        {
            return .waitingForKey
        }
        guard let newContent = try content(of: nid, facts: facts, in: snapshot)?["m.new_content"], newContent.kind == .object,
            case .text(let text, _) = SearchTextExtraction.text(type: "m.room.message", content: newContent, reply: .standalone)
        else {
            return .keep
        }
        return .replaceText(target, text: text, version: SearchKeptRows.editVersion(of: edit))
    }

    /// The original an edit replaces, from its cleartext `m.relates_to` (kept outside the encrypted payload, EI S7).
    static func replacedTarget(_ raw: [UInt8]) -> EventId? {
        guard let relation = try? JSONDocument.parse(raw).root["content"]?["m.relates_to"],
            (try? relation["rel_type"]?.string()) == "m.replace", let target = try? relation["event_id"]?.string()
        else {
            return nil
        }
        return try? EventId(target)
    }

    /// Whether the snapshot holds no event row of `event`.
    static func holdsNoRow(of event: EventId, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .interned(let reference) = try snapshot.lookup(event) else {
            return true
        }
        return try snapshot.query(EventFactsQuery.byNid, reference.nid).isEmpty
    }

    /// The kinds a message has when written: what its content, sender and thread say. Reactions, pins and saves come
    /// later through `setKinds`.
    private func kinds(text: String, kind: SearchDocumentKind, sender: UserId, threadRoot: EventId?, msgtype: String?, edited: Bool)
        -> SearchMessageKinds
    {
        var kinds: [SearchMessageKind] = []
        let lowered = text.lowercased()
        if lowered.contains("https://") || lowered.contains("http://") {
            kinds.append(.link)
        }
        switch msgtype {
        case "m.image": kinds.append(.image)
        case "m.file", "m.video", "m.audio": kinds.append(.file)
        default: break
        }
        if threadRoot != nil {
            kinds.append(.thread)
        }
        if sender == ownUser {
            kinds.append(.own)
        }
        if kind == .serverNotice {
            kinds.append(.serverNotice)
        }
        if edited {
            kinds.append(.edited)
        }
        return SearchMessageKinds(kinds)
    }

    /// The readable content object of the event: its own for a cleartext event, the decrypted payload's otherwise.
    private func content(of event: EventNid, facts: EventFacts, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> JSONView?
    {
        guard facts.type == SearchClassifier.encryptedType else {
            return try? JSONDocument.parse(facts.raw).root["content"]
        }
        guard case .decrypted(_, let content) = try snapshot.searchPlaintext(of: event, from: classifier.plaintext) else {
            return nil
        }
        return try? content.document().root
    }

    /// The `msgtype` of a content object.
    private static func msgtype(_ content: JSONView?) -> String? {
        try? content?["msgtype"]?.string()
    }

    /// The thread root the cleartext `m.relates_to` names (kept outside the encrypted payload, EI S7).
    static func threadRoot(_ raw: [UInt8]) -> EventId? {
        guard let relation = try? JSONDocument.parse(raw).root["content"]?["m.relates_to"],
            (try? relation["rel_type"]?.string()) == "m.thread", let root = try? relation["event_id"]?.string()
        else {
            return nil
        }
        return try? EventId(root)
    }
}

/// What `SearchOutboxDrain.plan(events:in:)` decided for a list of events.
package struct EventsPlan: Sendable, Equatable {
    /// The changes, in the list's order.
    package let changes: [PlannedChange]
    /// Encrypted messages without a key yet.
    package let waiting: Int64
    /// Events the store does not hold, or holds as no searchable message.
    package let skipped: Int64
    /// Statement steps the plan ran on the store's reader.
    package let readerSteps: Int64
}

/// One message's change as the plan decided it, before analysis.
package enum PlannedChange: Sendable, Equatable {
    /// Write this record (its tokens are cut after the snapshot, off the reader).
    case write(SearchRecord)
    /// Remove the message's record.
    case remove(EventId)
    /// Remove every record of the conversation (forgotten).
    case removeConversation(RoomId)
    /// Replace the text of the record of an evicted original, edited, under this version.
    case replaceText(EventId, text: String, version: [UInt8])
}

/// What the drain will write for the rows it read.
package struct DrainPlan: Sendable, Equatable {
    /// The changes: the newest commit's first when it was taken ahead, then the chunk's in commit order.
    package let changes: [PlannedChange]
    /// Outbox rows of the chunk.
    package let rows: Int
    /// Outbox rows of the newest commit taken ahead of the chunk.
    package let aheadRows: Int
    /// The chunk's last commit, nil when the outbox held nothing above the applied commit.
    package let through: Int64?
    /// The newest commit taken ahead, if one was.
    package let aheadCommit: Int64?
    /// Messages still waiting for a key.
    package let waiting: Int64
    /// Rows whose message's identifier the store no longer holds.
    package let unresolved: Int64
    /// What the store's copy of the applied commit and its own last commit say about the file.
    package let verdict: SearchFileVerdict
    /// Statement steps the plan ran on the store's reader.
    package let readerSteps: Int64
}

/// What the account store says of the search file it opens beside (the review of the sealed pages, finding 6).
package enum SearchFileVerdict: Sendable, Hashable {
    /// The file holds at least what the store saw it hold and nothing the store did not commit: the outbox makes it
    /// whole.
    case consistent
    /// The file cannot be made whole from the outbox: the move rebuilds it from the store (`search-move`).
    case rebuild(SearchFileMismatch)
}

/// Why a search file must be rebuilt.
package enum SearchFileMismatch: Sendable, Hashable {
    /// It holds less than the store saw it hold: the outbox rows of what it lost are gone (a file or page put back,
    /// a commit the file layer lost).
    case fileBehindStore
    /// It holds a commit the store never made (an older store put back): what it holds cannot be trusted.
    case fileAheadOfStore
    /// A page of it failed to open (`SearchFileFailure.isPageDamage`): it is closed to writes and must be rebuilt.
    case fileDamaged
}

/// What the recovery at open found and did.
package struct SearchFileRecovery: Sendable, Equatable {
    /// The store's verdict on the file.
    package let verdict: SearchFileVerdict
    /// What the redo wrote.
    package let counts: SearchWriteCounts
}

/// What one upsert row becomes.
private enum UpsertOutcome {
    /// Write this record.
    case write(SearchRecord)
    /// Replace the text of the evicted original's record (an edit of it) under this version.
    case replaceText(EventId, text: String, version: [UInt8])
    /// Remove the message's record (redacted since, or no text).
    case remove(EventId)
    /// Encrypted without a key.
    case waitingForKey
    /// The event row is gone: eviction keeps the record.
    case keep
    /// The store no longer holds an identifier the record needs.
    case unresolved
}

/// The facts of an event the drain reads besides the classifier's.
struct EventFacts: SQLRowDecodable, Sendable {
    /// The sender.
    let sender: UserNid
    /// The outer type.
    let type: String
    /// The stored bytes.
    let raw: [UInt8]
    /// Whether the relations index gave it a winning edit (readable or not).
    let edited: Bool

    /// Decodes `sender_nid, type, raw, edited`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        do {
            sender = try UserNid(try row.int64(0))
        } catch {
            throw row.failure(0, .outOfRange)
        }
        type = try row.text(1)
        raw = try row.blob(2)
        edited = try row.int64(3) != 0
    }
}

/// Reads an event's sender, type and bytes.
enum EventFactsQuery: StoreQuery {
    /// By event.
    case byNid

    /// The event.
    typealias Bindings = EventNid
    /// The facts.
    typealias Row = EventFacts

    /// The SQL.
    var sql: StaticString {
        """
        SELECT e.sender_nid, e.type, e.raw, f.edit_nid IS NOT NULL
        FROM event AS e LEFT JOIN event_effective AS f ON f.event_nid = e.event_nid WHERE e.event_nid = ?
        """
    }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per drained message.
    var heat: StatementHeat { .hot }
}

/// The writer's counters since the process started: what a test and a log line read, never content.
package final class SearchWriterCounters: Sendable {
    /// The counts and the drain's work.
    private let state = Mutex((SearchWriteCounts(), SearchDrainWork()))

    /// Zero counts.
    package init() {}

    /// Adds a committed transaction's counts and the work that made them.
    package func add(_ counts: SearchWriteCounts, work: SearchDrainWork) {
        state.withLock { state in
            state.0.add(counts)
            state.1.add(work)
        }
    }

    /// The counts now.
    package var counts: SearchWriteCounts {
        state.withLock { $0.0 }
    }

    /// The drain's work now.
    package var work: SearchDrainWork {
        state.withLock { $0.1 }
    }
}

/// The drain's counted work (docs/TESTING.md rule 4), for the batch path's figures per thousand messages: what the
/// history fetch's profile reads beside the store writer's own `projectionSteps`.
package struct SearchDrainWork: Sendable, Hashable {
    /// Chunks written, one search-file transaction each.
    package var chunks: Int64 = 0
    /// Outbox rows planned (in order and ahead).
    package var rows: Int64 = 0
    /// Messages analysed (one `SearchAnalyzing.document` each).
    package var analysed: Int64 = 0
    /// Messages not analysed because the file held them at that version already.
    package var skipped: Int64 = 0
    /// Statement steps on the store's reader.
    package var readerSteps: Int64 = 0

    /// No work.
    package init() {}

    /// Adds `other`.
    package mutating func add(_ other: SearchDrainWork) {
        chunks += other.chunks
        rows += other.rows
        analysed += other.analysed
        skipped += other.skipped
        readerSteps += other.readerSteps
    }
}

/// How the drain cuts its work.
package struct SearchDrainShape: Sendable, Hashable {
    /// Outbox rows per chunk (one search-file transaction), extended to the end of the last commit.
    package let rowsPerChunk: Int
    /// The largest newest commit taken ahead of a chunk: a live sync's batch (64 messages, the inline budget of
    /// DC 14.4), not a page of history (250).
    package let aheadLimit: Int
    /// Tasks that analyse one chunk at once.
    package let analysisLanes: Int

    /// A shape from its parts.
    package init(rowsPerChunk: Int, aheadLimit: Int, analysisLanes: Int) {
        self.rowsPerChunk = max(1, rowsPerChunk)
        self.aheadLimit = aheadLimit
        self.analysisLanes = max(1, analysisLanes)
    }

    /// 1,000 rows a chunk (search engine options 4.4), ahead up to 64, four lanes.
    package static let standard = SearchDrainShape(rowsPerChunk: 1_000, aheadLimit: 64, analysisLanes: 4)
}

/// The live path and the batch path over the search file's own connection (search engine options 4.4): after a store
/// commit that wrote outbox rows, `drain()` applies them in chunks; `recover()` first redoes what a crash left.
///
/// A page of history and a live message take the same way: the store's transaction leaves outbox rows (a read and a
/// write per message, no text work on the store's writer), and the drain classifies from a reader's snapshot, analyses
/// off every connection in `analysisLanes` tasks, and writes each chunk to the search file in one transaction, which
/// touches nothing in the store. A chunk is at most `rowsPerChunk` rows plus the rest of its last commit; the newest
/// small commit goes ahead of the chunk, so a new message waits for one chunk at most however much history is queued.
/// The history fetch keeps the queue short by waiting on `backlog()`.
///
/// Drains are serial: a call waits for the one before it to end, so no row is applied by two drains at once.
package actor SearchFileLiveIndex {
    /// The store's readers.
    let readers: ReaderPool
    /// The search file: the current generation's.
    private(set) var file: any SearchFileStorage
    /// The planner.
    let drainer: SearchOutboxDrain
    /// The writer.
    let writer: SearchFileWriter
    /// What the file holds, shared with the store's stage.
    let progress: SearchFileProgress
    /// How the work is cut.
    let shape: SearchDrainShape
    /// The counters.
    package nonisolated let counters: SearchWriterCounters
    /// The newest commit applied ahead of order.
    private var aheadDone: Int64 = 0
    /// Whether a page of the current file failed to open.
    private var damaged = false
    /// Whether a drain runs.
    private var busy = false
    /// Drains waiting for the one that runs.
    private var queued: [TrackedResumer<Void, Never>] = []
    /// Where the analysis lanes are counted (tests' manual clocks; `.untracked` in the app).
    let activity: Activity

    /// A live index over `file`, sharing `progress` with the `SearchFileStage` of the store `readers` read.
    package init(
        readers: ReaderPool, file: any SearchFileStorage, drainer: SearchOutboxDrain, writer: SearchFileWriter, progress: SearchFileProgress,
        shape: SearchDrainShape = .standard, counters: SearchWriterCounters = SearchWriterCounters(), activity: Activity = .untracked
    ) {
        self.activity = activity
        self.readers = readers
        self.file = file
        self.drainer = drainer
        self.writer = writer
        self.progress = progress
        self.shape = shape
        self.counters = counters
    }

    /// Redoes every outbox row the search file does not hold (after a crash between the two files' commits); each row
    /// applied counts as `redone`. Run once at open, before the store's writer commits anything.
    ///
    /// A verdict of `rebuild` is reported, not acted on: the outbox's rows are still applied, so nothing new is lost,
    /// and the move (`search-move`) rebuilds the file from the store.
    @discardableResult
    package func recover() async throws(StoreFailure) -> SearchFileRecovery {
        let (counts, verdict) = try await serially { () async throws(StoreFailure) in try await self.runAll(redo: true) }
        if case .rebuild = verdict {
            Log.search.error("search file does not match what the account store saw it hold; it must be rebuilt")
        }
        return SearchFileRecovery(verdict: verdict, counts: counts)
    }

    /// Applies every outbox row the commits so far wrote, chunk after chunk.
    @discardableResult
    package func drain() async throws(StoreFailure) -> SearchWriteCounts {
        try await serially { () async throws(StoreFailure) in try await self.runAll(redo: false).0 }
    }

    /// Applies one chunk (and the newest small commit ahead of it), for a caller that paces the work itself.
    @discardableResult
    package func step() async throws(StoreFailure) -> SearchDrainStep {
        try await serially { () async throws(StoreFailure) in try await self.guardedIterate(redo: false) }
    }

    /// Outbox rows the search file does not hold yet: what the history fetch waits on before its next page.
    package func backlog() async throws(StoreFailure) -> Int64 {
        let applied = try await appliedCommit()
        return try await readers.read { snapshot throws(StoreFailure) in
            try snapshot.query(OutboxCountQuery.after, applied).first ?? 0
        }.value
    }

    /// Starts a change of the search file's generation (a new key, or the whole file rebuilt beside the old one):
    /// applies what is pending, then keeps every outbox row after the commit the current file holds, and returns that
    /// commit. The new file is built from the current one at that commit or later; drains go on into the current file
    /// meanwhile and their rows stay in the outbox.
    package func beginGenerationChange() async throws(StoreFailure) -> Int64 {
        try await serially { () async throws(StoreFailure) in
            _ = try await self.runAll(redo: false)
            let snapshot = self.progress.applied ?? 0
            self.progress.retain(through: snapshot)
            return snapshot
        }
    }

    /// Makes `next`, the new generation's file, the one the drain writes: the drain continues from the commit `next`
    /// holds, so the rows kept since `beginGenerationChange()` are redone into it, each counted as `redone`. No drain
    /// runs between the swap and that redo.
    @discardableResult
    package func finishGenerationChange(_ next: any SearchFileStorage) async throws(StoreFailure) -> SearchWriteCounts {
        try await serially { () async throws(StoreFailure) in
            let applied = try await next.read { txn throws(StoreFailure) in try SearchFileWriter.appliedCommit(in: txn) }
            self.file = next
            self.aheadDone = 0
            self.damaged = false
            self.progress.replace(appliedBy: applied)
            return try await self.runAll(redo: true).0
        }
    }

    /// Records one use of a conversation or a person in the search file (R7, R8, R12). Uses are this Mac's own facts
    /// with nothing in the store to redo them from: one lost in a crash only weighs a ranking less.
    package func recordUse(_ use: UseEvent) async throws(StoreFailure) {
        try await serially { () async throws(StoreFailure) in
            var changes = SearchFileChangeSet()
            try changes.recordUse(use)
            let set = changes
            let writer = self.writer
            let counts = try await self.file.write { txn throws(StoreFailure) in try writer.apply(set, in: &txn) }
            self.counters.add(counts, work: SearchDrainWork())
        }
    }

    /// Sign-out: every record, token, use fact, recent search and meta value goes, the freed pages go back to the file
    /// system, and the log is truncated, so no byte of a message's text stays in the file or its log.
    package func signOut() async throws(StoreFailure) {
        try await serially { () async throws(StoreFailure) in
            var changes = SearchFileChangeSet()
            changes.clearAll()
            let set = changes
            let writer = self.writer
            let counts = try await self.file.write { txn throws(StoreFailure) in try writer.apply(set, in: &txn) }
            try await self.file.releaseFreePages()
            try await self.file.truncateLog()
            self.counters.add(counts, work: SearchDrainWork())
        }
    }

    /// Whether the stored tokens are the running analyser's (search engine options 4.6).
    package func formsState() async throws(StoreFailure) -> SearchFormsState {
        let revision = drainer.analyzer.revision
        return try await file.read { txn throws(StoreFailure) in try SearchFormsMeta.state(for: revision, in: txn) }
    }

    /// One chunk of the forms' rebuild: the newest `chunk` records below the cursor cut again in lanes and written with
    /// the cursor below them in one transaction; the last chunk records the running revision. Returns the state after.
    @discardableResult
    package func refreshForms(chunk: Int = 1_000) async throws(StoreFailure) -> SearchFormsState {
        try await serially { () async throws(StoreFailure) in
            let revision = self.drainer.analyzer.revision
            let file = self.file
            let read = try await file.read { txn throws(StoreFailure) -> (SearchFormsState, [SearchRecord]) in
                let state = try SearchFormsMeta.state(for: revision, in: txn)
                guard case .owed(let below) = state else {
                    return (state, [])
                }
                let rows = try txn.query(FullRecordQuery.staleBelow, .below(SearchDocKey(rawValue: below), limit: Int64(chunk)))
                return (state, rows.map(\.record))
            }
            guard case .owed = read.0 else {
                return .current
            }
            let analysed = await Self.analyse(
                read.1, analyzer: self.drainer.analyzer, lanes: self.shape.analysisLanes, activity: self.activity)
            let writer = self.writer
            let lowest = read.1.map(\.key.rawValue).min()
            return try await file.write { txn throws(StoreFailure) -> SearchFormsState in
                for record in analysed {
                    try writer.reanalyse(record.record, tokens: record.tokens, in: &txn)
                }
                guard let lowest else {
                    try SearchFormsMeta.finish(revision, in: &txn)
                    return .current
                }
                try SearchFormsMeta.advance(below: lowest, in: &txn)
                return .owed(below: lowest)
            }
        }
    }

    /// Runs `body` once every earlier drain has ended.
    private func serially<Value: Sendable>(_ body: () async throws(StoreFailure) -> Value) async throws(StoreFailure) -> Value {
        if busy {
            await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in queued.append(resumer) }
        } else {
            busy = true
        }
        defer {
            if queued.isEmpty {
                busy = false
            } else {
                _ = queued.removeFirst().resume(returning: ())
            }
        }
        return try await body()
    }

    /// Chunks until the outbox holds nothing above the applied commit; the verdict is the first chunk's.
    private func runAll(redo: Bool) async throws(StoreFailure) -> (SearchWriteCounts, SearchFileVerdict) {
        var total = SearchWriteCounts()
        var verdict: SearchFileVerdict?
        while true {
            let step = try await guardedIterate(redo: redo)
            total.add(step.counts)
            verdict = verdict ?? step.verdict
            guard step.rows > 0 else {
                try await learnCheckpoint()
                return (total, verdict ?? .consistent)
            }
        }
    }

    /// Learns what the file's checkpointer has made durable since the last write (`checkpointedCommit`), so a drain
    /// with nothing left to write still lets the stage delete the rows a pass made durable since, and raise the
    /// store's mirror of the applied commit (which eviction waits on); nothing on a damaged file, and a page that fails
    /// to open marks the file damaged, as a drain's own reads do.
    private func learnCheckpoint() async throws(StoreFailure) {
        guard !damaged else {
            return
        }
        do {
            let checkpointed = try await file.read { txn throws(StoreFailure) in
                try txn.query(SearchMetaIntegerQuery.value, SearchMetaKey.checkpointedCommit.rawValue).first
            }
            if let checkpointed {
                progress.learnDurable(checkpointed)
            }
        } catch let failure where SearchFileFailure.isPageDamage(failure) {
            recordDamage()
        }
    }

    /// The applied commit, read from the file the first time.
    private func appliedCommit() async throws(StoreFailure) -> Int64 {
        if let known = progress.applied {
            return known
        }
        return try await file.read { txn throws(StoreFailure) in try SearchFileWriter.appliedCommit(in: txn) }
    }

    /// `iterate`, unless the file is damaged: then nothing runs, nothing is retried, the outbox keeps every row for the
    /// rebuilt file, and the step says the file must be rebuilt. A page that fails to open on the way marks the file
    /// damaged instead of failing the drain, so no caller retries it.
    private func guardedIterate(redo: Bool) async throws(StoreFailure) -> SearchDrainStep {
        guard !damaged else {
            return SearchDrainStep(rows: 0, aheadRows: 0, counts: SearchWriteCounts(), verdict: .rebuild(.fileDamaged))
        }
        do {
            return try await iterate(redo: redo)
        } catch let failure where SearchFileFailure.isPageDamage(failure) {
            recordDamage()
            return SearchDrainStep(rows: 0, aheadRows: 0, counts: SearchWriteCounts(), verdict: .rebuild(.fileDamaged))
        }
    }

    /// Marks the current file damaged: drains stop touching it until a new generation's file replaces it.
    func recordDamage() {
        if !damaged {
            Log.search.fault("search file damaged (a page failed to open); writes stop until it is rebuilt")
        }
        damaged = true
    }

    /// Whether the current file is damaged and waits for its rebuild (`search-move`).
    package var isDamaged: Bool { damaged }

    /// One chunk: plan from a snapshot, skip what the file holds already, analyse the rest in lanes, write the chunk
    /// with its applied commit in one search-file transaction, and only then let the stage delete the rows.
    private func iterate(redo: Bool) async throws(StoreFailure) -> SearchDrainStep {
        let applied = try await appliedCommit()
        let drainer = self.drainer
        let shape = self.shape
        let aheadDone = self.aheadDone
        let plan = try await readers.read { snapshot throws(StoreFailure) in
            try drainer.plan(after: applied, rowLimit: shape.rowsPerChunk, aheadLimit: shape.aheadLimit, aheadDone: aheadDone, in: snapshot)
        }.value
        let file = self.file
        let prepared = try await prepare(plan.changes)
        let changes = prepared.changes
        let skipped = prepared.skipped
        let analysed = prepared.analysed
        let writer = self.writer
        let set = changes
        var counts = try await file.write { txn throws(StoreFailure) in
            let counts = try writer.apply(set, in: &txn)
            if let through = plan.through {
                try writer.markApplied(through, in: &txn)
            }
            return counts
        }
        counts.unchanged += skipped
        counts.waitingForKey += plan.waiting
        if redo {
            counts.redone += Int64(plan.rows)
        }
        progress.advance(to: plan.through ?? applied)
        if let ahead = plan.aheadCommit {
            self.aheadDone = max(self.aheadDone, ahead)
        }
        var work = SearchDrainWork()
        work.chunks = plan.rows + plan.aheadRows > 0 ? 1 : 0
        work.rows = Int64(plan.rows + plan.aheadRows)
        work.analysed = Int64(analysed)
        work.skipped = skipped
        work.readerSteps = plan.readerSteps
        counters.add(counts, work: work)
        if plan.rows > 0 {
            Log.search.info(
                "search file: \(plan.rows, privacy: .public) outbox rows (\(plan.aheadRows, privacy: .public) ahead), written \(counts.written, privacy: .public) replaced \(counts.replaced, privacy: .public) removed \(counts.removed, privacy: .public) unchanged \(counts.unchanged, privacy: .public) redone \(counts.redone, privacy: .public) waiting \(counts.waitingForKey, privacy: .public) unresolved \(plan.unresolved, privacy: .public)"
            )
        }
        return SearchDrainStep(rows: plan.rows, aheadRows: plan.aheadRows, counts: counts, verdict: plan.verdict)
    }

    /// The change set of `planned`: the edits of evicted originals built on the records the file holds, the records the
    /// file holds at their version skipped (`skipped`), the rest analysed in lanes; also learns the file's checkpointed
    /// commit.
    private func prepare(_ planned: [PlannedChange]) async throws(StoreFailure) -> PreparedChanges {
        let drainer = self.drainer
        let shape = self.shape
        let file = self.file
        let replacements = planned.compactMap { change -> (EventId, String, [UInt8])? in
            if case .replaceText(let target, let text, let version) = change { (target, text, version) } else { nil }
        }
        let originals = try await file.read { txn throws(StoreFailure) in
            var originals: [EventId: SearchRecord] = [:]
            for (target, _, _) in replacements {
                if let stored = try txn.query(FullRecordQuery.byEvent, .event(target)).first?.record {
                    originals[target] = stored
                }
            }
            return originals
        }
        let edited = replacements.compactMap { target, text, version -> SearchRecord? in
            guard let original = originals[target] else {
                return nil
            }
            return SearchRecord(
                key: original.key, event: original.event, room: original.room, sender: original.sender,
                threadRoot: original.threadRoot, kinds: original.kinds.union(SearchMessageKinds([.edited])), contentVersion: version,
                text: UserText(text))
        }
        let writes = planned.compactMap { change -> SearchRecord? in
            if case .write(let record) = change { record } else { nil }
        } + edited
        let revision = drainer.analyzer.revision
        let (held, checkpointed) = try await file.read { txn throws(StoreFailure) in
            let checkpointed = try txn.query(SearchMetaIntegerQuery.value, SearchMetaKey.checkpointedCommit.rawValue).first
            var held = Set<EventId>()
            for record in writes {
                guard let stored = try txn.query(RecordByEventQuery.byEvent, record.event).first else {
                    continue
                }
                if stored.contentVersion == record.contentVersion && stored.analysis == revision.fabric
                    && stored.kinds.subtracting(SearchFileWriter.analysisKinds) == record.kinds.subtracting(SearchFileWriter.analysisKinds)
                {
                    held.insert(record.event)
                }
            }
            return (held, checkpointed)
        }
        if let checkpointed {
            progress.learnDurable(checkpointed)
        }
        let analysed = await Self.analyse(
            writes.filter { !held.contains($0.event) }, analyzer: drainer.analyzer, lanes: shape.analysisLanes, activity: activity)
        let byEvent = Dictionary(analysed.map { ($0.record.event, $0) }, uniquingKeysWith: { _, last in last })
        var changes = SearchFileChangeSet()
        var skipped: Int64 = 0
        for change in planned {
            switch change {
            case .write(let record):
                if let analysedRecord = byEvent[record.event] {
                    try changes.upsert([analysedRecord])
                } else {
                    skipped += 1
                }
            case .remove(let event):
                try changes.remove([event])
            case .removeConversation(let room):
                changes.removeConversation(room)
            case .replaceText(let target, _, _):
                if let analysedRecord = byEvent[target] {
                    try changes.upsert([analysedRecord])
                } else {
                    skipped += 1
                }
            }
        }
        return PreparedChanges(changes: changes, skipped: skipped, analysed: analysed.count)
    }

    /// Proves the last batch is durable before recording the current file's salt in the account store. Requests a
    /// checkpoint when the automatic pass has not reached the last batch. False leaves the finish for another step.
    package func finishMove(salt: SearchFileSalt, store: any SearchFileStateWriting) async throws(StoreFailure) -> Bool {
        try await serially { () async throws(StoreFailure) in
            let file = self.file
            let lastBatch = try await file.read { txn throws(StoreFailure) -> Int64? in
                let rows = try txn.query(MoveRowsQuery.all, NoBindings())
                guard rows.allSatisfy({ $0.done > 0 }) else {
                    return nil
                }
                return rows.map(\.done).max()
            }
            guard let lastBatch else {
                return false
            }
            if try await Self.checkpointedMoveBatch(in: file) < lastBatch {
                await file.checkpointMove()
                guard try await Self.checkpointedMoveBatch(in: file) >= lastBatch else {
                    return false
                }
            }
            return try await store.writeSearchState { txn throws(StoreFailure) in
                try SearchMoveMirror.recordMoved(salt, in: &txn)
            }
        }
    }

    /// The highest batch the checkpointer copied into the database file.
    private static func checkpointedMoveBatch(in file: any SearchFileStorage) async throws(StoreFailure) -> Int64 {
        try await file.read { txn throws(StoreFailure) in
            try txn.query(SearchMetaIntegerQuery.value, SearchMetaKey.checkpointedMoveBatch.rawValue).first ?? 0
        }
    }

    /// Where the move stands in the current file: one row per conversation it began (search move section 2).
    package func moveRows() async throws(StoreFailure) -> [RoomId: SearchFileMoveRow] {
        try await file.read { txn throws(StoreFailure) in
            var rows: [RoomId: SearchFileMoveRow] = [:]
            for row in try txn.query(MoveRowsQuery.all, NoBindings()) {
                rows[row.room] = SearchFileMoveRow(below: row.below, toMove: row.toMove, moved: row.moved, done: row.done)
            }
            return rows
        }
    }

    /// The move's first transaction on this file: a row per conversation (nothing walked yet) and the use facts the store
    /// already knows, through the shared gate.
    package func beginMove(_ conversations: [SearchFileMoveStart], uses: [UseEvent]) async throws(StoreFailure) {
        try await serially { () async throws(StoreFailure) in
            guard !self.damaged else {
                throw .io(code: SearchFileFailure.pageDamageCode)
            }
            var changes = SearchFileChangeSet()
            for use in uses {
                try changes.recordUse(use)
            }
            let set = changes
            let writer = self.writer
            let counts = try await self.guardedWrite { txn throws(StoreFailure) in
                for start in conversations {
                    try txn.execute(MoveConversationWrite.start, .start(start.room, below: start.below, toMove: start.toMove))
                }
                return try writer.apply(set, in: &txn)
            }
            self.counters.add(counts, work: SearchDrainWork())
        }
    }

    /// One batch of a conversation's walk (search move section 2), through the shared gate so no drain writes the file
    /// between its plan and its commit: `events` planned from the store's present state (`SearchOutboxDrain.plan(events:)`),
    /// analysed, and written with `uses`, the conversation's `move_conversation` row (`below`, `done`) and the file's move
    /// batch number (`search_meta.moveBatch`, the mark a checkpoint makes durable) in ONE search-file transaction. A
    /// damaged page fails the call with `io(code: 8202)` and marks the file damaged.
    package func writeMoveBatch(
        conversation: RoomId, events: [EventId], below: Int64?, done: Bool, uses: [UseEvent]
    ) async throws(StoreFailure) -> SearchFileMoveWork {
        try await serially { () async throws(StoreFailure) in
            guard !self.damaged else {
                throw .io(code: SearchFileFailure.pageDamageCode)
            }
            let drainer = self.drainer
            let plan = try await self.readers.read { snapshot throws(StoreFailure) in try drainer.plan(events: events, in: snapshot) }.value
            let prepared = try await self.prepare(plan.changes)
            var changes = prepared.changes
            for use in uses {
                try changes.recordUse(use)
            }
            let set = changes
            let writer = self.writer
            let counts = try await self.guardedWrite { txn throws(StoreFailure) in
                let counts = try writer.apply(set, in: &txn)
                try txn.execute(MoveBatchCount.raise, NoBindings())
                try txn.execute(
                    MoveConversationWrite.batch,
                    .batch(conversation, below: below, walked: Int64(events.count), last: done))
                return counts
            }
            var work = SearchDrainWork()
            work.chunks = 1
            work.rows = Int64(events.count)
            work.analysed = Int64(prepared.analysed)
            work.skipped = prepared.skipped
            work.readerSteps = plan.readerSteps
            self.counters.add(counts, work: work)
            return SearchFileMoveWork(
                written: counts.written + counts.replaced, unchanged: counts.unchanged + prepared.skipped, skipped: plan.skipped,
                waiting: plan.waiting, readerSteps: plan.readerSteps)
        }
    }

    /// The reader refused these hits (search seam section 5, `refused([RefusedSearchHit])`): each is planned again from the
    /// store's present state (written again at its current text, or removed when redacted, edited away or no longer
    /// readable), and the record of one with neither an event row nor a kept row (`search_kept`) is removed, since the
    /// store no longer vouches for it. Through the drain's gate, one search-file transaction.
    package func repair(refused events: [EventId]) async throws(StoreFailure) -> SearchWriteCounts {
        try await serially { () async throws(StoreFailure) in
            guard !self.damaged else {
                throw .io(code: SearchFileFailure.pageDamageCode)
            }
            let drainer = self.drainer
            let plan = try await self.readers.read { snapshot throws(StoreFailure) in
                try drainer.plan(events: events, removingUnvouched: true, in: snapshot)
            }.value
            let prepared = try await self.prepare(plan.changes)
            let set = prepared.changes
            let writer = self.writer
            var counts = try await self.guardedWrite { txn throws(StoreFailure) in try writer.apply(set, in: &txn) }
            counts.unchanged += prepared.skipped
            counts.waitingForKey += plan.waiting
            self.counters.add(counts, work: SearchDrainWork())
            return counts
        }
    }

    /// A write of the current file; a page that fails to open marks the file damaged and fails with `io(code: 8202)`.
    private func guardedWrite<Value: Sendable>(
        _ body: @Sendable (inout DatabaseTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        do {
            return try await file.write(body)
        } catch let failure where SearchFileFailure.isPageDamage(failure) {
            recordDamage()
            throw failure
        }
    }

    /// The tokens of `records`, cut in up to `lanes` tasks off the actor (the analyser and the system tagger are the
    /// batch path's cost, search engine options 3.4), in the records' order.
    private nonisolated static func analyse(
        _ records: [SearchRecord], analyzer: any SearchAnalyzing, lanes: Int, activity: Activity
    ) async -> [AnalyzedRecord] {
        let revision = analyzer.revision
        let one: @Sendable (SearchRecord) -> AnalyzedRecord = { record in
            SearchFileWriter.analysed(record, by: analyzer, revision: revision)
        }
        guard lanes > 1, records.count >= 2 * lanes else {
            return records.map(one)
        }
        let size = (records.count + lanes - 1) / lanes
        let slices = stride(from: 0, to: records.count, by: size).map { Array(records[$0..<min($0 + size, records.count)]) }
        return await withTrackedTaskGroup(in: activity, of: (Int, [AnalyzedRecord]).self) { group in
            for (index, slice) in slices.enumerated() {
                group.addTask("search.analyse") { (index, slice.map(one)) }
            }
            var results = [[AnalyzedRecord]](repeating: [], count: slices.count)
            while let (index, analysed) = await group.next() {
                results[index] = analysed
            }
            return results.flatMap { $0 }
        }
    }
}

/// How the writer reads a failure of the search file.
package enum SearchFileFailure {
    /// `SQLITE_IOERR_DATA` (10 | 32 << 8): the sealed-page layer could not open a page (a flipped bit, a page moved or
    /// put back), reaching the store as `StoreFailure.io(code: 8202)`. The layer then closes the file to writes for
    /// every connection until it is registered again, so this means "damaged: rebuild it", never "try again".
    package static let pageDamageCode: Int32 = 8202

    /// Whether `failure` is a damaged page of the search file.
    package static func isPageDamage(_ failure: StoreFailure) -> Bool {
        if case .io(let code) = failure {
            code == pageDamageCode
        } else {
            false
        }
    }
}

/// The change set a drain chunk or a move batch writes, and what preparing it found.
struct PreparedChanges: Sendable {
    /// The changes.
    let changes: SearchFileChangeSet
    /// Messages the file holds at their version already.
    let skipped: Int64
    /// Messages analysed.
    let analysed: Int
}

/// One `move_conversation` row as the move reads it (version 2).
package struct SearchFileMoveRow: Sendable, Hashable {
    /// The store's event number the walk continues below; nil before it started.
    package let below: Int64?
    /// Its walk events (the move's event types, at or below the store's top when the move began), counted by the
    /// move when it began.
    package let toMove: Int64
    /// Its walk events the batches handed over, whatever each became (written, unchanged, skipped), so it reaches
    /// `toMove` as the walk ends (agreed with the move's author, 2026-11-18).
    package let moved: Int64
    /// 0 until the walk found nothing below its position; then the move batch (`search_meta.moveBatch`) that found it,
    /// which the store mirrors as moved once `checkpointedMoveBatch` reaches it.
    package let done: Int64

    /// Whether the conversation is moved for good: its walk ended in a batch a checkpoint made durable
    /// (`checkpointed`, the file's `checkpointedMoveBatch`), so no power cut can take it back.
    package func isMoved(checkpointed: Int64) -> Bool {
        done > 0 && done <= checkpointed
    }
}

/// A conversation of the move's starting set.
package struct SearchFileMoveStart: Sendable, Hashable {
    /// The conversation.
    package let room: RoomId
    /// Its walk events, counted by the move when it began.
    package let toMove: Int64
    /// Where its walk starts: one past the newest event of the move's begin snapshot, so the walk never takes an event
    /// newer than the start (the live drain's); nil walks from the top.
    package let below: Int64?

    /// A start from its parts.
    package init(room: RoomId, toMove: Int64, below: Int64? = nil) {
        self.room = room
        self.toMove = toMove
        self.below = below
    }
}

/// What one move batch did and cost.
package struct SearchFileMoveWork: Sendable, Hashable {
    /// Records written or replaced.
    package let written: Int64
    /// Events whose record was already current.
    package let unchanged: Int64
    /// Events the store does not hold, or holds as no searchable message.
    package let skipped: Int64
    /// Encrypted messages without a key yet.
    package let waiting: Int64
    /// Statement steps of the batch's plan on the store's reader.
    package let readerSteps: Int64
}

/// What one chunk of the drain did.
package struct SearchDrainStep: Sendable, Equatable {
    /// Outbox rows of the chunk, in order.
    package let rows: Int
    /// Outbox rows of the newest commit taken ahead.
    package let aheadRows: Int
    /// What it wrote.
    package let counts: SearchWriteCounts
    /// The store's verdict on the file.
    package let verdict: SearchFileVerdict
}
