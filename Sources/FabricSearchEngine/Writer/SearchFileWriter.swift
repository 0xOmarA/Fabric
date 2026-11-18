package import FabricCore
package import FabricStore
internal import Foundation

/// A transaction that can run the writer's statements on the search file: the file's own connection
/// (`DatabaseTransaction`) now, the account store's transaction once it attaches the file (search engine options 4.4).
package protocol SearchFileTransaction: ~Copyable {
    /// Runs one statement.
    mutating func execute<S: StoreStatement>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure)
    /// Runs a query.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
}

/// The search file's own connection.
extension DatabaseTransaction: SearchFileTransaction {}

/// How a record's tokens and field tokens become `search_text`'s two columns. The app's is `SearchTextColumns`, which
/// the FTS5 bridge's tokenizer `fabric` reads back exactly (`FabricTextEncoding`); tests on a plain file whose
/// `search_text` uses a built-in tokenizer pass their own.
package protocol SearchTokenEncoding: Sendable {
    /// Column `t`: the text's tokens, positions dense from 0.
    func textColumn(_ tokens: [IndexToken]) throws(StoreFailure) -> String
    /// Column `f`: the field tokens.
    func fieldColumn(_ fields: [FieldToken]) -> String
}

/// The app's encoding: `SearchTextColumns`, for the tokenizer `fabric`.
package struct FabricTextEncoding: SearchTokenEncoding {
    /// The encoding.
    package init() {}

    /// `SearchTextColumns.text`; tokens the bridge refuses (a gap in positions, an empty token, a separator inside
    /// one) are an analyser's fault, never stored half-written.
    package func textColumn(_ tokens: [IndexToken]) throws(StoreFailure) -> String {
        do {
            return try SearchTextColumns.text(tokens)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "search_text column refused: \(error)"))
        }
    }

    /// `SearchTextColumns.fields`.
    package func fieldColumn(_ fields: [FieldToken]) -> String {
        SearchTextColumns.fields(fields)
    }
}

/// One change the writer makes to the search file.
package enum SearchFileChange: Sendable, Equatable {
    /// Write a record and its tokens, unless its content version and analysis are stored already.
    case upsert(AnalyzedRecord)
    /// Remove a message's record and tokens (redaction, a message that lost its text).
    case remove(EventId)
    /// Set a message's kinds and rewrite its field tokens.
    case kinds(SearchMessageKinds, of: EventId)
    /// Record one use of a conversation or a person.
    case use(UseEvent)
    /// Remove every record of a conversation (left or forgotten).
    case removeConversation(RoomId)
    /// Remove everything: records, tokens, the meta values, use facts and recent searches (sign-out).
    case clearAll
}

/// The changes of one search-file transaction, collected through `SearchIndexWriting` and applied by
/// `SearchFileWriter.apply(_:in:)` inside the transaction that owns the file. Collecting first keeps the writing
/// interface free of the transaction, which cannot be copied, and lets every caller (the live path, the outbox's redo,
/// the batch path) count and apply changes the same way.
package struct SearchFileChangeSet: SearchIndexWriting, Sendable, Equatable {
    /// The changes in order.
    package private(set) var changes: [SearchFileChange] = []

    /// An empty set.
    package init() {}

    /// Writes records and their tokens.
    package mutating func upsert(_ records: [AnalyzedRecord]) throws(StoreFailure) {
        changes += records.map(SearchFileChange.upsert)
    }

    /// Removes the records and tokens of `events`.
    package mutating func remove(_ events: [EventId]) throws(StoreFailure) {
        changes += events.map(SearchFileChange.remove)
    }

    /// Sets a record's kinds.
    package mutating func setKinds(_ kinds: SearchMessageKinds, of event: EventId) throws(StoreFailure) {
        changes.append(.kinds(kinds, of: event))
    }

    /// Records one use.
    package mutating func recordUse(_ use: UseEvent) throws(StoreFailure) {
        changes.append(.use(use))
    }

    /// Removes every record of `room`.
    package mutating func removeConversation(_ room: RoomId) {
        changes.append(.removeConversation(room))
    }

    /// Removes everything (sign-out).
    package mutating func clearAll() {
        changes.append(.clearAll)
    }

    /// Appends another set's changes.
    package mutating func append(contentsOf other: SearchFileChangeSet) {
        changes += other.changes
    }

    /// Whether there is nothing to write.
    package var isEmpty: Bool { changes.isEmpty }
}

/// What the writer did, without any content: what a test and a log line read (`SearchWriterCounters`).
package struct SearchWriteCounts: Sendable, Hashable {
    /// New records written.
    package var written: Int64 = 0
    /// Records whose content was replaced (an edit, a late decryption, a new analysis).
    package var replaced: Int64 = 0
    /// Records removed (redaction, lost text, a conversation removed, sign-out).
    package var removed: Int64 = 0
    /// Records whose kinds alone changed.
    package var kindsChanged: Int64 = 0
    /// Upserts that found the same content stored already.
    package var unchanged: Int64 = 0
    /// Outbox rows applied again at open, after a crash lost the search file's commit.
    package var redone: Int64 = 0
    /// Messages examined that are encrypted and have no key yet.
    package var waitingForKey: Int64 = 0
    /// Uses recorded.
    package var uses: Int64 = 0

    /// Nothing done.
    package init() {}

    /// Adds `other`'s counts.
    package mutating func add(_ other: SearchWriteCounts) {
        written += other.written
        replaced += other.replaced
        removed += other.removed
        kindsChanged += other.kindsChanged
        unchanged += other.unchanged
        redone += other.redone
        waitingForKey += other.waitingForKey
        uses += other.uses
    }

    /// The counts as one log line's public numbers (no content, no identifier).
    package var line: String {
        "written \(written) replaced \(replaced) removed \(removed) kinds \(kindsChanged) unchanged \(unchanged) "
            + "redone \(redone) waitingForKey \(waitingForKey) uses \(uses)"
    }
}

/// Applies change sets to the search file (search engine options 4.4): the one place that writes `search_record`,
/// `search_text` and the use tables.
///
/// A record keeps its key for life: an edit or a late decryption replaces its content and tokens under the key it got
/// when first written, so a result's position in time never moves. A new record takes the lowest free key of its
/// millisecond (DC 14.3). An upsert whose content version and analysis are stored already changes nothing, so applying
/// the same change twice (the outbox's redo, an event delivered twice) leaves the file as once.
package struct SearchFileWriter: Sendable {
    /// How tokens become column text.
    let encoding: any SearchTokenEncoding
    /// The analyser, for rewriting a record's tokens when only its kinds change (`search_text` is contentless: a row
    /// is rewritten whole).
    let analyzer: any SearchAnalyzing

    /// How many earlier milliseconds a new key may move to when its own is full (65,536 records in one millisecond).
    static let fallbackMilliseconds = 64
    /// Most records one statement of a conversation's removal reads.
    static let removalChunk: Int64 = 512
    /// Most openings kept per conversation and person (R12; the lead's exception to Law 14, 2026-11-16).
    static let openingsKept = 10
    /// Most distinct local days kept per conversation (R7: opened on at least 3 of the last 14 days).
    static let daysKept = 14

    /// A writer encoding tokens with `encoding` and re-analysing with `analyzer`.
    package init(encoding: any SearchTokenEncoding, analyzer: any SearchAnalyzing) {
        self.encoding = encoding
        self.analyzer = analyzer
    }

    /// Applies `set` in `txn` and returns what it did; the caller adds the counts once the transaction commits.
    package func apply<Transaction: SearchFileTransaction & ~Copyable>(
        _ set: SearchFileChangeSet, in txn: inout Transaction
    ) throws(StoreFailure) -> SearchWriteCounts {
        var counts = SearchWriteCounts()
        for change in set.changes {
            switch change {
            case .upsert(let analyzed):
                try upsert(analyzed, counts: &counts, in: &txn)
            case .remove(let event):
                try remove(event, counts: &counts, in: &txn)
            case .kinds(let kinds, let event):
                try setKinds(kinds, of: event, counts: &counts, in: &txn)
            case .use(let use):
                try record(use, in: &txn)
                counts.uses += 1
            case .removeConversation(let room):
                try removeConversation(room, counts: &counts, in: &txn)
            case .clearAll:
                try clearAll(counts: &counts, in: &txn)
            }
        }
        return counts
    }

    /// Records `commit` as the last account-store commit whose changes the file holds (the outbox's check, 4.4).
    package func markApplied<Transaction: SearchFileTransaction & ~Copyable>(
        _ commit: Int64, in txn: inout Transaction
    ) throws(StoreFailure) {
        try txn.execute(SearchMetaStatement.set, .integer(.appliedCommit, commit))
    }

    /// The last account-store commit the file holds, 0 for a new file.
    package static func appliedCommit<Transaction: SearchFileTransaction & ~Copyable>(
        in txn: borrowing Transaction
    ) throws(StoreFailure) -> Int64 {
        try txn.query(SearchMetaIntegerQuery.value, SearchMetaKey.appliedCommit.rawValue).first ?? 0
    }

    // MARK: - Records

    /// Writes one record: new, replaced, or left as it is.
    private func upsert<Transaction: SearchFileTransaction & ~Copyable>(
        _ analyzed: AnalyzedRecord, counts: inout SearchWriteCounts, in txn: inout Transaction
    ) throws(StoreFailure) {
        let record = analyzed.record
        let analysis = analyzed.revision.fabric
        if let stored = try txn.query(RecordByEventQuery.byEvent, record.event).first {
            guard stored.contentVersion != record.contentVersion || stored.analysis != analysis else {
                if stored.kinds != record.kinds {
                    try rewriteRow(of: record, key: stored.key, tokens: analyzed.tokens, in: &txn)
                    try txn.execute(RecordWrite.kinds, .kinds(record.kinds, key: stored.key))
                    counts.kindsChanged += 1
                } else {
                    counts.unchanged += 1
                }
                return
            }
            try rewriteRow(of: record, key: stored.key, tokens: analyzed.tokens, in: &txn)
            try txn.execute(RecordWrite.replace, .replace(record, key: stored.key, text: Self.stored(record.text), analysis: analysis))
            counts.replaced += 1
            return
        }
        guard let key = try freeKey(near: record.key, for: record.event, in: txn) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "search_record.doc_id: no free key near the message time"))
        }
        try txn.execute(RecordWrite.insert, .insert(record, key: key, text: Self.stored(record.text), analysis: analysis))
        try txn.execute(TextIndexWrite.insert, try Self.row(key, tokens: analyzed.tokens, record: record, encoding: encoding))
        counts.written += 1
    }

    /// Replaces the FTS5 row at `key` with `tokens` and `record`'s field tokens.
    private func rewriteRow<Transaction: SearchFileTransaction & ~Copyable>(
        of record: SearchRecord, key: SearchDocKey, tokens: [IndexToken], in txn: inout Transaction
    ) throws(StoreFailure) {
        try txn.execute(TextIndexWrite.delete, .key(key))
        try txn.execute(TextIndexWrite.insert, try Self.row(key, tokens: tokens, record: record, encoding: encoding))
    }

    /// Removes one record and its row, if stored.
    private func remove<Transaction: SearchFileTransaction & ~Copyable>(
        _ event: EventId, counts: inout SearchWriteCounts, in txn: inout Transaction
    ) throws(StoreFailure) {
        guard let stored = try txn.query(RecordByEventQuery.byEvent, event).first else {
            return
        }
        try txn.execute(TextIndexWrite.delete, .key(stored.key))
        try txn.execute(RecordDelete.byKey, .key(stored.key))
        counts.removed += 1
    }

    /// Sets a stored record's kinds and rewrites its row with its text analysed again (which decides `cut` again);
    /// nothing for an unknown event or unchanged kinds, `cut` aside.
    private func setKinds<Transaction: SearchFileTransaction & ~Copyable>(
        _ kinds: SearchMessageKinds, of event: EventId, counts: inout SearchWriteCounts, in txn: inout Transaction
    ) throws(StoreFailure) {
        guard let stored = try txn.query(FullRecordQuery.byEvent, .event(event)).first?.record,
            stored.kinds.subtracting(Self.analysisKinds) != kinds.subtracting(Self.analysisKinds)
        else {
            return
        }
        let record = Self.analysed(
            SearchRecord(
                key: stored.key, event: stored.event, room: stored.room, sender: stored.sender, threadRoot: stored.threadRoot,
                kinds: kinds, contentVersion: stored.contentVersion, text: stored.text),
            by: analyzer, revision: analyzer.revision)
        try rewriteRow(of: record.record, key: stored.key, tokens: record.tokens, in: &txn)
        try txn.execute(RecordWrite.kinds, .kinds(record.record.kinds, key: stored.key))
        try txn.execute(RecordWrite.analysis, .analysis(analyzer.revision.fabric, key: stored.key))
        counts.kindsChanged += 1
    }

    /// Removes every record of `room`, a chunk of keys at a time inside the one transaction.
    private func removeConversation<Transaction: SearchFileTransaction & ~Copyable>(
        _ room: RoomId, counts: inout SearchWriteCounts, in txn: inout Transaction
    ) throws(StoreFailure) {
        while true {
            let keys = try txn.query(RoomRecordKeysQuery.ofRoom, Parameters(room, Self.removalChunk))
            guard !keys.isEmpty else {
                return
            }
            for raw in keys {
                let key = SearchDocKey(rawValue: raw)
                try txn.execute(TextIndexWrite.delete, .key(key))
                try txn.execute(RecordDelete.byKey, .key(key))
                counts.removed += 1
            }
        }
    }

    /// Empties every table of the file and gives every freed page back to the file system (`incremental_vacuum`), so
    /// no text stays in free pages inside the file; the log's frames go at the next checkpoint and the last close.
    private func clearAll<Transaction: SearchFileTransaction & ~Copyable>(
        counts: inout SearchWriteCounts, in txn: inout Transaction
    ) throws(StoreFailure) {
        let records = try txn.query(RecordCountQuery.all, NoBindings()).first ?? 0
        try txn.execute(TextIndexWrite.deleteAll, .none)
        try txn.execute(RecordDelete.all, .none)
        try txn.execute(SearchMetaStatement.clear, .none)
        try txn.execute(UseWrite.clearConversations, .none)
        try txn.execute(UseWrite.clearPeople, .none)
        try txn.execute(UseWrite.clearRecentSearches, .none)
        try txn.execute(FreePagesRelease.all, NoBindings())
        counts.removed += records
    }

    /// The key of `event` in `wanted`'s millisecond: the tie is a function of the event alone (`tie(of:)`), so a file
    /// written live and one the move rebuilds give every message the same key whatever order its messages arrived in.
    /// Only when two messages of one millisecond share their tie (about 1 in 65,536 for a pair) does the second take
    /// the next free tie upward, wrapping; a millisecond with no free tie gives way to the earlier one.
    private func freeKey<Transaction: SearchFileTransaction & ~Copyable>(
        near wanted: SearchDocKey, for event: EventId, in txn: borrowing Transaction
    ) throws(StoreFailure) -> SearchDocKey? {
        let tie = Self.tie(of: event)
        var milliseconds = wanted.milliseconds
        for _ in 0...Self.fallbackMilliseconds where milliseconds >= 0 {
            let first = SearchDocKey(rawValue: milliseconds << 16)
            let preferred = SearchDocKey(rawValue: (milliseconds << 16) | tie)
            let last = SearchDocKey(rawValue: (milliseconds << 16) | SearchDocKey.tieLimit)
            if try txn.query(RecordKeyQuery.taken, .key(preferred)).isEmpty {
                return preferred
            }
            if let gap = try txn.query(RecordKeyQuery.firstGap, .range(preferred, last)).first {
                return SearchDocKey(rawValue: gap)
            }
            if try txn.query(RecordKeyQuery.taken, .key(first)).isEmpty {
                return first
            }
            if let gap = try txn.query(RecordKeyQuery.firstGap, .range(first, preferred)).first {
                return SearchDocKey(rawValue: gap)
            }
            milliseconds -= 1
        }
        return nil
    }

    /// The tie of `event`'s key: the first 16 bits of SHA-256 of its ID (`SearchModule.keptKey(of:)`'s first bytes).
    static func tie(of event: EventId) -> Int64 {
        let digest = SearchModule.keptKey(of: event)
        return (Int64(digest[0]) << 8) | Int64(digest[1])
    }

    // MARK: - Use facts

    /// Records one use: an opening is added to the item's ten newest; a send or a reply raises its last time.
    private func record<Transaction: SearchFileTransaction & ~Copyable>(
        _ use: UseEvent, in txn: inout Transaction
    ) throws(StoreFailure) {
        switch use {
        case .openedConversation(let room, let atMs):
            let stored = try txn.query(ConversationOpeningsQuery.byRoom, room.rawValue).first
            let openings = try OpeningTimes(stored: stored?.openings ?? []).adding(atMs, keeping: Self.openingsKept)
            let days = try OpeningTimes(stored: stored?.days ?? []).addingDay(of: atMs, offsetMs: localOffsetMs(atMs), keeping: Self.daysKept)
            try txn.execute(
                UseWrite.conversationOpenings,
                .conversation(room, .conversationOpenings(openings.bytes, days: days.bytes, newest: openings.times.first)))
        case .openedPerson(let user, let atMs):
            let stored = try txn.query(OpeningsQuery.person, user.rawValue).first ?? []
            let openings = try OpeningTimes(stored: stored).adding(atMs, keeping: Self.openingsKept)
            try txn.execute(UseWrite.personOpenings, .person(user, .openings(openings.bytes, newest: openings.times.first)))
        case .sent(let room, let atMs):
            try txn.execute(UseWrite.conversationSent, .conversation(room, .time(atMs)))
        case .replied(let user, let atMs):
            try txn.execute(UseWrite.personReplied, .person(user, .time(atMs)))
        }
    }

    // MARK: - Columns

    /// The FTS5 row of `record` at `key`.
    static func row(_ key: SearchDocKey, tokens: [IndexToken], record: SearchRecord, encoding: any SearchTokenEncoding)
        throws(StoreFailure) -> TextIndexBindings
    {
        .row(key, text: try encoding.textColumn(tokens), fields: encoding.fieldColumn(fields(of: record)))
    }

    /// The field tokens of a record: its conversation, its sender, each kind and its thread.
    package static func fields(of record: SearchRecord) -> [FieldToken] {
        var fields: [FieldToken] = [.conversation(record.room), .sender(record.sender)]
        fields += record.kinds.kinds.map(FieldToken.kind)
        if let root = record.threadRoot {
            fields.append(.thread(root))
        }
        return fields
    }

    /// The kinds the analysis decides rather than the plan: `cut`, when the analyser stopped before the end of the text
    /// or shortened a token (`AnalyzedDocument.cut`), so the results page can count the messages it cannot search to
    /// their end.
    static let analysisKinds = SearchMessageKinds([.cut])

    /// `record` analysed by `analyzer`: its tokens, and the kind `cut` set exactly when the analyser cut its text.
    static func analysed(_ record: SearchRecord, by analyzer: any SearchAnalyzing, revision: AnalyzerRevision) -> AnalyzedRecord {
        let document = analyzer.analyzedDocument(record.text)
        let kinds = document.cut.isEmpty ? record.kinds.subtracting(analysisKinds) : record.kinds.union(analysisKinds)
        let marked = SearchRecord(
            key: record.key, event: record.event, room: record.room, sender: record.sender, threadRoot: record.threadRoot,
            kinds: kinds, contentVersion: record.contentVersion, text: record.text)
        return AnalyzedRecord(record: marked, tokens: document.tokens, revision: revision)
    }

    /// The text as `search_record.text` stores it, in clear inside the sealed file (search engine options 4.3).
    static func stored(_ text: UserText) -> String {
        SearchTextAccess.characters(of: text)
    }
}

/// The number of records, for the sign-out count.
enum RecordCountQuery: StoreQuery {
    /// Every record.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM search_record" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// Gives every free page back to the file system (the file is created with `auto_vacuum = INCREMENTAL`, DC 2.8.1), so
/// the sign-out's clearing leaves no freed page, zeroed or not, inside the file.
enum FreePagesRelease: StoreStatement {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "PRAGMA incremental_vacuum" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// Integers in `search_meta`: eight big-endian bytes.
enum SearchMetaValue {
    /// The bytes of `value`.
    static func bytes(of value: Int64) -> [UInt8] {
        (0..<8).reversed().map { UInt8(truncatingIfNeeded: value >> (Int64($0) * 8)) }
    }

    /// The integer of eight bytes; anything else reads as 0, which only makes the outbox redo what it holds.
    static func integer(_ bytes: [UInt8]) -> Int64 {
        guard bytes.count == 8 else {
            return 0
        }
        return bytes.reduce(Int64(0)) { ($0 << 8) | Int64($1) }
    }
}

/// The openings of one conversation or person: up to ten local ms, newest first, eight big-endian bytes each
/// (`use_conversation.openings`, `use_person.openings`).
package struct OpeningTimes: Sendable, Equatable {
    /// Newest first.
    package let times: [Int64]

    /// Decodes stored bytes; a length that is not a multiple of eight is a damaged row.
    init(stored: [UInt8]) throws(StoreFailure) {
        guard stored.count % 8 == 0 else {
            throw .corruptRow(RowLocation(module: .searchFile, column: "openings", defect: .outOfRange))
        }
        times = stride(from: 0, to: stored.count, by: 8).map { start in
            stored[start..<start + 8].reduce(Int64(0)) { ($0 << 8) | Int64($1) }
        }
    }

    /// Times as given.
    init(times: [Int64]) {
        self.times = times
    }

    /// The set of local day numbers (days since 1970 in this Mac's time zone at `ms`) with `ms`'s day added once,
    /// newest first, at most `limit` kept (`use_conversation.opened_days`).
    func addingDay(of ms: Int64, offsetMs: Int64, keeping limit: Int) -> OpeningTimes {
        let day = (ms + offsetMs).quotientRoundingDown(by: 86_400_000)
        return OpeningTimes(times: Array(Set(times + [day]).sorted(by: >).prefix(limit)))
    }

    /// The set with `time` added, newest first, at most `limit` kept.
    func adding(_ time: Int64, keeping limit: Int) -> OpeningTimes {
        OpeningTimes(times: Array((times + [time]).sorted(by: >).prefix(limit)))
    }

    /// The stored bytes.
    var bytes: [UInt8] {
        times.flatMap(SearchMetaValue.bytes)
    }
}

/// This Mac's time zone offset at `ms`, for the day an opening counts on (local days, R7).
func localOffsetMs(_ ms: Int64) -> Int64 {
    Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: Double(ms) / 1_000))) * 1_000
}

/// Integer division as day numbers need it.
extension Int64 {
    /// The quotient rounded toward minus infinity.
    func quotientRoundingDown(by divisor: Int64) -> Int64 {
        let quotient = self / divisor
        return (self % divisor != 0 && (self < 0) != (divisor < 0)) ? quotient - 1 : quotient
    }
}
