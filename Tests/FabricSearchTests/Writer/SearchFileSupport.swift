import FabricCore
import FabricJSON
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestStore
import Foundation
import Synchronization
import Testing

/// The search file's schema as `SearchFileModule` declares it, with FTS5's own `unicode61` tokenizer in place of
/// `fabric`, which the FTS5 bridge (`search-store-v3`) registers and which has not landed: a plain file the writer's
/// tests write. `StandInSchemaTests` holds it equal to the real schema but for the tokenizer.
enum StandInSearchFileModule: SchemaModule {
    /// The real module's id.
    static let id = SchemaModuleID.searchFile
    /// The real module's version.
    static let currentVersion = SearchFileModule.currentVersion
    /// Every build.
    static let minReaderBuild = BuildFloor.anyBuild
    /// Every build.
    static let minWriterBuild = BuildFloor.anyBuild
    /// The real creation with `tokenize='unicode61'`.
    static let creation: [StaticString] = [
        """
        CREATE TABLE search_record (
          doc_id          INTEGER PRIMARY KEY,   -- SearchDocKey: clamped time in ms << 16 | tie; search_text's rowid
          event_id        TEXT    NOT NULL UNIQUE,
          room_id         TEXT    NOT NULL,
          sender_id       TEXT    NOT NULL,
          thread_root_id  TEXT,                  -- present iff the message is in a thread
          kinds           INTEGER NOT NULL,      -- SearchMessageKinds
          content_version BLOB    NOT NULL,      -- event_effective.content_version indexed
          text            TEXT    NOT NULL,      -- effective plain text
          analysis        INTEGER NOT NULL       -- AnalyzerRevision.fabric that cut the text
        ) STRICT
        """,
        "CREATE INDEX search_record_room ON search_record (room_id, doc_id)",
        """
        CREATE VIRTUAL TABLE search_text USING fts5(
          t, f, content='', contentless_delete=1, detail=full, tokenize='unicode61', prefix='3'
        )
        """,
        """
        CREATE TABLE search_meta (
          key   TEXT PRIMARY KEY,                -- SearchMetaKey
          value ANY  NOT NULL                    -- INTEGER (sealedWrites, appliedCommit, analyzer, built) or BLOB
        ) STRICT, WITHOUT ROWID
        """,
        """
        CREATE TABLE use_conversation (
          room_id      TEXT PRIMARY KEY,
          last_sent_ms INTEGER,                  -- origin_server_ts of this person's last message there
          openings     BLOB NOT NULL,            -- OpeningTimes: up to ten local ms, newest first (R12)
          opened_days  BLOB NOT NULL,            -- OpeningDays: the distinct local days of the last 14 it was opened on (R7)
          last_opened  INTEGER                   -- local ms of the newest opening, NULL if never opened
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX use_conversation_recent ON use_conversation (last_opened) WHERE last_opened IS NOT NULL",
        """
        CREATE TABLE use_person (
          user_id         TEXT PRIMARY KEY,
          direct          INTEGER NOT NULL,      -- 1 when a direct conversation with them exists
          last_replied_ms INTEGER,               -- origin_server_ts of this person's last reply to them
          openings        BLOB NOT NULL,         -- OpeningTimes
          last_opened     INTEGER                -- local ms of the newest opening, NULL if never opened
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX use_person_recent ON use_person (last_opened) WHERE last_opened IS NOT NULL",
        """
        CREATE TABLE recent_search (
          text     TEXT    PRIMARY KEY,          -- the query as typed: the same text is kept once
          query    BLOB    NOT NULL,             -- the structured query, encoded
          last_run INTEGER NOT NULL              -- local ms of the last run; the writer keeps the newest five
        ) STRICT, WITHOUT ROWID
        """,
        "CREATE INDEX recent_search_newest ON recent_search (last_run)",
        """
        CREATE TABLE move_conversation (
          room_id     TEXT    PRIMARY KEY,       -- a conversation of the store when the move started (its starting set):
                                                 -- one row each, all written in the move's first transaction on a new
                                                 -- file; a conversation with no row was first seen later, so is moved
          below_event INTEGER,                   -- the store's event number the walk continues below; at the start, one
                                                 -- past the newest event of the move's first snapshot (S0)
          to_move     INTEGER NOT NULL CHECK (to_move >= 0),            -- its walk events below that, counted at the start
          moved       INTEGER NOT NULL DEFAULT 0 CHECK (moved >= 0),    -- its walk events the batches handed over
          done        INTEGER NOT NULL DEFAULT 0 CHECK (done >= 0)      -- 0 until the walk found nothing below its position;
                                                 -- then the search_meta.moveBatch of the batch that found it, so the
                                                 -- store mirrors it once checkpointedMoveBatch reaches that batch
        ) STRICT, WITHOUT ROWID
        """,
    ]
    /// No steps.
    static let steps: [MigrationStep] = []
}

/// Each token as the lowercase hex of its stored form (mark prefix and text), separated by spaces, so `unicode61`
/// keeps every token whole and a test finds a token by its hex. Positions and colocation are the bridge's; these tests
/// prove which tokens a record has, not where.
struct HexTokenEncoding: SearchTokenEncoding {
    /// Column `t`.
    func textColumn(_ tokens: [IndexToken]) -> String {
        tokens.map { Self.hex($0.stored) }.joined(separator: " ")
    }

    /// Column `f`.
    func fieldColumn(_ fields: [FieldToken]) -> String {
        fields.map { Self.hex($0.stored) }.joined(separator: " ")
    }

    /// The hex of `text`'s UTF-8.
    static func hex(_ text: String) -> String {
        let digits = Array("0123456789abcdef")
        return String(text.utf8.flatMap { [digits[Int($0 >> 4)], digits[Int($0 & 0x0F)]] })
    }
}

/// An analyser standing in for `search-analyzer`: the text lowercased and cut at every character that is not a letter
/// or a digit, one `word` token per word; for a word ending in `ing` or `s` also a `form` token without it. Its
/// revision is fixed per instance, so a test can change it.
struct WriterStandInAnalyzer: SearchAnalyzing {
    /// The revision.
    let revision: AnalyzerRevision
    /// The most words analysed; the rest is cut (`DocumentCut.tooManyWords`), as the analyser's limits cut.
    let wordCap: Int

    /// An analyser of `revision` that cuts past `wordCap` words.
    init(revision: AnalyzerRevision = AnalyzerRevision(fabric: 1, systemBuild: "test-build-1"), wordCap: Int = Int.max) {
        self.revision = revision
        self.wordCap = wordCap
    }

    /// The tokens of the first `wordCap` words, cut when there were more.
    func analyzedDocument(_ text: UserText) -> AnalyzedDocument {
        let words = text.revealForDisplay().split { !$0.isLetter && !$0.isNumber }
        guard words.count > wordCap else {
            return AnalyzedDocument(tokens: document(text), cut: [])
        }
        let kept = UserText(words.prefix(wordCap).joined(separator: " "))
        return AnalyzedDocument(tokens: document(kept), cut: [.tooManyWords])
    }

    /// The endings a form drops: `ing` and `s` under `test-build-1`, only `ing` under any other build (the system's
    /// word data changed with the build).
    var suffixes: [String] {
        revision.systemBuild == "test-build-1" ? ["ing", "s"] : ["ing"]
    }

    /// The words and their forms.
    func document(_ text: UserText) -> [IndexToken] {
        let words = text.revealForDisplay().lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var tokens: [IndexToken] = []
        for (index, word) in words.enumerated() {
            let position = Int32(index)
            tokens.append(IndexToken(position: position, mark: .word, text: word))
            for suffix in suffixes where word.count > suffix.count + 2 && word.hasSuffix(suffix) {
                tokens.append(IndexToken(position: position, mark: .form, text: String(word.dropLast(suffix.count))))
            }
        }
        return tokens
    }

    /// The typed word as one alternative.
    func term(_ typed: UserText, beginning: Bool) -> AnalyzedTerm {
        let token = IndexToken(position: 0, mark: .word, text: typed.revealForDisplay().lowercased())
        return AnalyzedTerm(alternatives: [TermAlternative(token: token, beginning: beginning, grade: .folded)], parts: [])
    }
}

/// A search record as a test reads it back.
struct StoredRecord: SQLRowDecodable, Sendable, Equatable {
    /// `doc_id`.
    let key: Int64
    /// `event_id`.
    let event: String
    /// `room_id`.
    let room: String
    /// `sender_id`.
    let sender: String
    /// `thread_root_id`.
    let threadRoot: String?
    /// `kinds`.
    let kinds: SearchMessageKinds
    /// `content_version`.
    let version: [UInt8]
    /// `text`.
    let text: String
    /// `analysis`.
    let analysis: Int64

    /// Decodes the columns in table order.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.int64(0)
        event = try row.text(1)
        room = try row.text(2)
        sender = try row.text(3)
        threadRoot = try row.optionalText(4)
        kinds = SearchMessageKinds(rawValue: try row.int64(5))
        version = try row.blob(6)
        text = try row.text(7)
        analysis = try row.int64(8)
    }
}

/// The tests' reads of the search file.
enum SearchFileProbe: StoreQuery {
    /// Every record in key order.
    case records

    /// No parameters.
    typealias Bindings = NoBindings
    /// A record.
    typealias Row = StoredRecord

    /// The SQL.
    var sql: StaticString {
        "SELECT doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis FROM search_record ORDER BY doc_id"
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The FTS5 rows that hold a token.
enum SearchFileMatch: StoreQuery {
    /// Rowids whose column matches the query.
    case rowids

    /// An FTS5 query.
    typealias Bindings = String
    /// A rowid.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT rowid FROM search_text WHERE search_text MATCH ? ORDER BY rowid" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// One `search_meta` value.
enum SearchFileMeta: StoreQuery {
    /// By key.
    case value

    /// The key.
    typealias Bindings = String
    /// The integer.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT value FROM search_meta WHERE key = ?" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// The outbox rows in the account store.
enum OutboxProbe: StoreQuery {
    /// The message (or the removed conversation) of every row, in the order written.
    case rows

    /// No parameters.
    typealias Bindings = NoBindings
    /// The event ID, or the room ID of a conversation's removal.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT coalesce(event_id, room_id) FROM search_outbox ORDER BY seq" }
    /// The search module.
    var module: SchemaModuleID { .search }
}

/// An account store whose registry runs `SearchFileStage`, with a plain search file beside it and the live index over
/// both, opened and recovered as the account runtime would.
struct SearchFileHarness {
    /// The store, with the blind-index tests' helpers for storing, editing, redacting, decrypting and evicting.
    let store: SearchStore
    /// The search file.
    let file: SharedDatabase
    /// The live index.
    let live: SearchFileLiveIndex
    /// The analyser.
    let analyzer: WriterStandInAnalyzer
    /// What the recovery at open found and did.
    let recovery: SearchFileRecovery
    /// What the file holds, as the stage and the drain share it.
    let progress: SearchFileProgress
    /// A checkpoint pass of the search file after every commit, so the outbox's deletions follow at once.
    static let everyCommit: CheckpointPolicy = {
        guard let threshold = try? CheckpointThreshold(frames: 1) else {
            preconditionFailure("one frame is a positive threshold")
        }
        return .passive(after: threshold)
    }()
    /// The test VFS's world over the search file's folder alone, when the harness was opened with one: its faults
    /// reach the search file and never the account store.
    let searchWorld: SQLiteTestWorld?

    /// What the recovery at open wrote.
    var recovered: SearchWriteCounts { recovery.counts }

    /// A new store and search file in a new scratch folder.
    static func make(
        named name: String = "search-file", analyzer: WriterStandInAnalyzer = WriterStandInAnalyzer(), receiveLimit: ServerInstant = SearchStore.receiveLimit,
        shape: SearchDrainShape = .standard
    ) async throws -> SearchFileHarness {
        let created = try await SearchStore.make(named: name)
        let root = created.root
        await created.close()
        return try await open(root: root, analyzer: analyzer, receiveLimit: receiveLimit, shape: shape)
    }

    /// The store and search file in `root`, opened again (a relaunch) with fresh progress; recovery runs before
    /// anything else.
    static func open(
        root: URL, plaintext: TestPlaintext = TestPlaintext(), analyzer: WriterStandInAnalyzer = WriterStandInAnalyzer(),
        receiveLimit: ServerInstant = SearchStore.receiveLimit, checkpoints: CheckpointPolicy = .standard, faults: Bool = false,
        shape: SearchDrainShape = .standard, fileCheckpoints: CheckpointPolicy = .manual
    ) async throws -> SearchFileHarness {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let progress = SearchFileProgress()
        let registry = try ProjectionRegistry([SearchFileStage(progress: progress)])
        let lease = try await FileLeaseAcquirer(modules: try SearchStore.modules(), build: BuildIdentity.buildNumber)
            .acquire(location, as: .app, wait: .immediate)
        let keys = FixedKeys()
        let writer = try FencedWriter(
            store: location, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed(), checkpoints: checkpoints)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let store = SearchStore(root: root, location: location, writer: writer, readers: readers, registry: registry, plaintext: plaintext)
        let folder = root.appending(path: "search-file")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let searchWorld = faults ? try TestStorage.world(at: folder) : nil
        let file = try await SharedDatabase.open(
            folder.appending(path: "search.sqlite"), kind: .uiState, modules: try SchemaModuleSet([StandInSearchFileModule.self]),
            profile: ConnectionProfile(.app), checkpoints: fileCheckpoints, checkpointObserver: progress
        ).database
        let drainer = SearchOutboxDrain(
            ownUser: SearchStore.alice, plaintext: plaintext, analyzer: analyzer, clock: FixedSearchReceiveClock(receiveLimit))
        let live = SearchFileLiveIndex(
            readers: readers, file: file, drainer: drainer, writer: SearchFileWriter(encoding: HexTokenEncoding(), analyzer: analyzer),
            progress: progress, shape: shape)
        let recovery = try await live.recover()
        _ = await file.checkpointsSettled()
        return SearchFileHarness(
            store: store, file: file, live: live, analyzer: analyzer, recovery: recovery, progress: progress, searchWorld: searchWorld)
    }

    /// The search file.
    var fileURL: URL { file.url }

    /// The next counted call of the search file's world.
    func nextSearchOrdinal() throws -> SQLiteIOOrdinal {
        let world = try #require(searchWorld)
        return try #require(SQLiteIOOrdinal((world.ledger.lastOrdinal?.value ?? 0) + 1))
    }

    /// Every record.
    func records() async throws -> [StoredRecord] {
        try await file.read { txn throws(StoreFailure) in try txn.query(SearchFileProbe.records, NoBindings()) }
    }

    /// The record of `event`, if any.
    func record(_ event: TestEvent) async throws -> StoredRecord? {
        try await records().first { $0.event == event.id.rawValue }
    }

    /// The event IDs whose text column holds the word token `word`.
    func events(withWord word: String, mark: TokenMark = .word) async throws -> [String] {
        try await events(matching: "t : \"\(HexTokenEncoding.hex(IndexToken(position: 0, mark: mark, text: word).stored))\"")
    }

    /// The event IDs whose field column holds `field`.
    func events(withField field: FieldToken) async throws -> [String] {
        try await events(matching: "f : \"\(HexTokenEncoding.hex(field.stored))\"")
    }

    /// The event IDs of the FTS5 rows `query` matches; a row without a record shows as `orphan:<rowid>`.
    private func events(matching query: String) async throws -> [String] {
        let records = try await self.records()
        let rowids = try await file.read { txn throws(StoreFailure) in try txn.query(SearchFileMatch.rowids, query) }
        return rowids.map { rowid in records.first { $0.key == rowid }?.event ?? "orphan:\(rowid)" }
    }

    /// Every FTS5 row's tokens by rowid and column (`t` or `f`), from FTS5's own vocabulary table, decoded back from
    /// the hex encoding: what the index really holds, whatever the writer believes.
    func indexDump() async throws -> [Int64: [String: Set<String>]] {
        let instances = try await file.write { txn throws(StoreFailure) in
            try txn.execute(VocabularyTable.create, NoBindings())
            return try txn.query(VocabularyInstances.all, NoBindings())
        }
        var dump: [Int64: [String: Set<String>]] = [:]
        for instance in instances {
            dump[instance.rowid, default: [:]][instance.column, default: []].insert(Self.unhex(instance.term))
        }
        return dump
    }

    /// The text of hex `term`.
    static func unhex(_ term: String) -> String {
        let digits = Array(term.utf8)
        var bytes: [UInt8] = []
        var index = 0
        while index + 1 < digits.count {
            bytes.append(UInt8(Self.nibble(digits[index]) << 4 | Self.nibble(digits[index + 1])))
            index += 2
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// One hex digit's value.
    private static func nibble(_ digit: UInt8) -> UInt8 {
        digit >= 97 ? digit - 87 : digit - 48
    }

    /// The use facts of the tests' room and of Bob.
    func uses() async throws -> (
        conversationOpenings: [Int64], personOpenings: [Int64], lastSent: Int64?, lastReplied: Int64?, lastOpened: [Int64?]
    ) {
        let rows = try await file.read { txn throws(StoreFailure) in
            (try txn.query(UseProbe.conversations, NoBindings()).first, try txn.query(UseProbe.people, NoBindings()).first)
        }
        let times = { (bytes: [UInt8]) in
            stride(from: 0, to: bytes.count, by: 8).map { start in bytes[start..<start + 8].reduce(Int64(0)) { ($0 << 8) | Int64($1) } }
        }
        return (
            times(rows.0?.openings ?? []), times(rows.1?.openings ?? []), rows.0?.last, rows.1?.last,
            [rows.0?.lastOpened, rows.1?.lastOpened]
        )
    }

    /// The number of rows of every table of the search file, FTS5 rows included.
    func rowCounts() async throws -> [String: Int64] {
        let counts = try await file.read { txn throws(StoreFailure) in
            [
                "search_record": try txn.query(TableCount.records, NoBindings()).first ?? -1,
                "search_meta": try txn.query(TableCount.meta, NoBindings()).first ?? -1,
                "use_conversation": try txn.query(TableCount.conversations, NoBindings()).first ?? -1,
                "use_person": try txn.query(TableCount.people, NoBindings()).first ?? -1,
                "recent_search": try txn.query(TableCount.recent, NoBindings()).first ?? -1,
            ]
        }
        return counts.merging(["search_text": Int64(try await indexDump().count)]) { $1 }
    }

    /// One integer of the search file's `search_meta`, if written.
    func metaInteger(_ key: String) async throws -> Int64? {
        try await file.read { txn throws(StoreFailure) in try txn.query(SearchFileMeta.value, key).first }
    }

    /// The account store's outbox rows (event IDs, or room IDs of conversation removals).
    func outbox() async throws -> [String] {
        try await store.read { txn throws(StoreFailure) in try txn.query(OutboxProbe.rows, NoBindings()) }
    }

    /// The search file's applied commit.
    func appliedCommit() async throws -> Int64 {
        try await file.read { txn throws(StoreFailure) in
            try txn.query(SearchFileMeta.value, SearchMetaKey.appliedCommit.rawValue).first
        } ?? 0
    }

    /// Applies what the last commits left in the outbox.
    @discardableResult
    func drain() async throws -> SearchWriteCounts {
        let counts = try await live.drain()
        _ = await file.checkpointNow()
        return counts
    }

    /// Stores `events` in `room` and drains.
    @discardableResult
    func receive(_ events: [TestEvent], in room: RoomId) async throws -> SearchWriteCounts {
        try await store.store(events, in: room)
        return try await drain()
    }

    /// Decrypts `edit`, `original`'s stored winning edit, as EI and the relations index do: the edit's payload becomes
    /// readable (`decryption` marked at the edit), and the original's content version, which hashes its edit's
    /// decryption state (`EffectiveContentFormula`), changes with `relations` marked at the original. A redacted original
    /// keeps its redacted version.
    func decryptEdit(_ edit: TestEvent, of original: TestEvent, in room: RoomId, payload: JSONValue) async throws {
        let plaintext = store.plaintext
        try await store.write { txn throws(StoreFailure) in
            guard case .interned(let editRef) = try txn.lookup(edit.id), case .interned(let target) = try txn.lookup(original.id) else {
                return
            }
            plaintext.set(editRef.nid, type: "m.room.message", content: payload)
            try txn.execute(
                EffectiveVersionWrite.version, Parameters(editRef.nid, SearchStore.version(edit.raw, decryption: payload.encoded())),
                effect: .changes([.decryption: [.event(room, edit.id)], .relations: [.event(room, edit.id)]]))
            guard try txn.query(RedactionProbe.state, target.nid).first == 1 else {
                return
            }
            try txn.execute(
                EffectiveEditWrite.edit,
                Parameters(target.nid, editRef.nid, SearchStore.version(original.raw + edit.raw, decryption: payload.encoded())),
                effect: .changes([.relations: [.event(room, original.id)]]))
        }
    }

    /// Stores `edit` already readable (its key came first) as `original`'s winning edit, in one transaction.
    func storeDecryptedEdit(_ edit: TestEvent, of original: TestEvent, in room: RoomId, payload: JSONValue) async throws {
        let plaintext = store.plaintext
        try await store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let editRef = try txn.intern(edit.id, receivedIn: roomNid)
            let sender = try txn.intern(edit.sender)
            plaintext.set(editRef.nid, type: "m.room.message", content: payload)
            try txn.execute(
                EventInsert.ifAbsent,
                Parameters(editRef.nid, roomNid, sender, edit.type, edit.timestamp, Int64(1), edit.raw, Int64(edit.raw.count)),
                effect: .changes([.timeline: [.room(room), .event(room, edit.id)]]))
            try txn.execute(
                EffectiveVersionWrite.version, Parameters(editRef.nid, SearchStore.version(edit.raw, decryption: payload.encoded())),
                effect: .changes([.relations: [.event(room, edit.id)]]))
            guard case .interned(let target) = try txn.lookup(original.id) else {
                return
            }
            try txn.execute(
                EffectiveEditWrite.edit,
                Parameters(target.nid, editRef.nid, SearchStore.version(original.raw + edit.raw, decryption: payload.encoded())),
                effect: .changes([.relations: [.room(room), .event(room, original.id)]]))
        }
    }

    /// Stores `events` (each with its room) in one transaction as `SearchStore.store` does, runs the projections inside
    /// it and returns their statement steps: with only `SearchFileStage` registered, the writer's cost of the search
    /// file per transaction.
    func storeCountingStage(_ events: [(TestEvent, RoomId)]) async throws -> Int64 {
        try await store.write { txn throws(StoreFailure) in
            for (event, room) in events {
                let roomNid = try txn.intern(room)
                let reference = try txn.intern(event.id, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                try txn.execute(
                    EventInsert.ifAbsent,
                    Parameters(reference.nid, roomNid, sender, event.type, event.timestamp, Int64(1), event.raw, Int64(event.raw.count)),
                    effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
                try txn.execute(
                    EffectiveVersionWrite.version, Parameters(reference.nid, SearchStore.version(event.raw, decryption: [])),
                    effect: .changes([.relations: [.event(room, event.id)]]))
            }
            try txn.runProjections(Set(ProjectionStage.allCases), restrictedTo: .everything)
            return txn.projectionSteps
        }
    }

    /// Records the server's forget of `room` as the sync does (`ForgottenRooms.schedule`: the compaction job's mark keyed by
    /// the room ID), with `membership` marked at the room.
    func forget(_ room: RoomId) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                JobMarkWrite.insert, Parameters("compaction", Array(room.rawValue.utf8)), effect: .changes([.membership: [.room(room)]]))
        }
    }

    /// Evicts `event` and, with `releasingNumber`, drops its interned number as eviction does once nothing references it.
    func evict(_ event: TestEvent, in room: RoomId, releasingNumber: Bool) async throws {
        try await store.evict(event, in: room)
        guard releasingNumber else {
            return
        }
        try await store.write { txn throws(StoreFailure) in
            guard case .interned(let reference) = try txn.lookup(event.id) else {
                return
            }
            try txn.releaseEventReference(reference.nid)
        }
    }

    /// A redaction of `event` arrives after eviction took its row: the redaction is recorded and marked at the event, as
    /// the sync marks every redaction it applies.
    func redactGone(_ event: TestEvent, in room: RoomId) async throws {
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(MarkOnly.noop, NoBindings(), effect: .changes([.redactions: [.event(room, event.id)]]))
        }
    }

    /// Whether the store still interns `event`.
    func interned(_ event: TestEvent) async throws -> Bool {
        try await store.read { txn throws(StoreFailure) in try txn.lookup(event.id) } != .notInterned
    }

    /// Stores `edit` of the evicted `original` as the sync does: the edit's event and its effective row, and, the original
    /// being gone, the relations index marks the original's kept row replaced at the edit's version, in one transaction.
    func storeEdit(_ edit: TestEvent, ofEvicted original: TestEvent, in room: RoomId) async throws {
        try await store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let reference = try txn.intern(edit.id, receivedIn: roomNid)
            let sender = try txn.intern(edit.sender)
            try txn.execute(
                EventInsert.ifAbsent,
                Parameters(reference.nid, roomNid, sender, edit.type, edit.timestamp, Int64(1), edit.raw, Int64(edit.raw.count)),
                effect: .changes([.timeline: [.room(room), .event(room, edit.id)]]))
            try txn.execute(
                EffectiveVersionWrite.version, Parameters(reference.nid, SearchStore.version(edit.raw, decryption: [])),
                effect: .changes([.relations: [.event(room, edit.id)]]))
            try SearchKeptRows.replace(original.id, byEdit: edit.id, in: &txn)
        }
    }

    /// The search file's rebuild's reconciliation of `search_kept`, conversation by conversation, `chunk` keys a store
    /// transaction; returns the rows deleted.
    func reconcileKept(chunk: Int) async throws -> Int {
        var deleted = 0
        var room: RoomNid? = nil
        while true {
            let previous = room
            guard let next = try await store.write({ txn throws(StoreFailure) in
                try SearchKeptReconciliation.nextRoom(after: previous, in: txn)
            }) else {
                break
            }
            room = next
            let roomId = try await store.read { txn throws(StoreFailure) in try txn.identifier(of: next) }
            guard case .interned(let id) = roomId else {
                continue
            }
            let recorded = try await file.read { txn throws(StoreFailure) in try SearchKeptReconciliation.recordedKeys(of: id, in: txn) }
            var cursor: [UInt8]? = nil
            repeat {
                let from = cursor
                let step = try await store.write { txn throws(StoreFailure) in
                    try SearchKeptReconciliation.step(next, recorded: recorded, after: from, limit: chunk, in: &txn)
                }
                cursor = step.next
                deleted += step.deleted
            } while cursor != nil
        }
        return deleted
    }

    /// Delivers `events` again as the sync does for an event it holds already: the insert finds the row and changes
    /// nothing, and the timeline is marked at each event; the relations index leaves `event_effective` as it is.
    func redeliver(_ events: [TestEvent], in room: RoomId) async throws {
        try await store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            for event in events {
                let reference = try txn.intern(event.id, receivedIn: roomNid)
                let sender = try txn.intern(event.sender)
                try txn.execute(
                    EventInsert.ifAbsent,
                    Parameters(reference.nid, roomNid, sender, event.type, event.timestamp, Int64(1), event.raw, Int64(event.raw.count)),
                    effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
            }
        }
    }

    /// Stores `original` and makes the already stored `edit` its winning edit in the same transaction, as the relations
    /// index does when an original arrives after its edit.
    func receiveOriginal(_ original: TestEvent, editedBy edit: TestEvent, in room: RoomId) async throws {
        try await store.write { txn throws(StoreFailure) in
            let roomNid = try txn.intern(room)
            let reference = try txn.intern(original.id, receivedIn: roomNid)
            let sender = try txn.intern(original.sender)
            try txn.execute(
                EventInsert.ifAbsent,
                Parameters(
                    reference.nid, roomNid, sender, original.type, original.timestamp, Int64(1), original.raw, Int64(original.raw.count)),
                effect: .changes([.timeline: [.room(room), .event(room, original.id)]]))
            guard case .interned(let editRef) = try txn.lookup(edit.id) else {
                return
            }
            try txn.execute(
                EffectiveEditWrite.edit,
                Parameters(reference.nid, editRef.nid, SearchStore.version(original.raw + edit.raw, decryption: [])),
                effect: .changes([.relations: [.event(room, original.id)]]))
        }
    }

    /// Releases the writer and closes the search file.
    func close() async {
        await store.close()
        await file.close()
    }
}

/// A thread reply to `root`.
func threadReply(_ name: String, to root: TestEvent, body: String, at timestamp: Int64, sender: UserId = SearchStore.bob) -> TestEvent {
    TestEvent(
        id: TestIDs.event(name), type: "m.room.message", sender: sender, timestamp: timestamp,
        content: [
            "msgtype": "m.text", "body": .string(body),
            "m.relates_to": ["rel_type": "m.thread", "event_id": .string(root.id.rawValue)],
        ])
}

/// FTS5's vocabulary of `search_text`, one row per token instance (`detail=full`), in the connection's temporary
/// schema.
enum VocabularyTable: StoreStatement {
    /// Creates it once per connection.
    case create

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "CREATE VIRTUAL TABLE IF NOT EXISTS temp.search_vocabulary USING fts5vocab(main, search_text, instance)" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// One token instance of the index.
struct VocabularyInstance: SQLRowDecodable, Sendable {
    /// The FTS5 rowid.
    let rowid: Int64
    /// `t` or `f`.
    let column: String
    /// The stored term (hex).
    let term: String

    /// Decodes `doc, col, term`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        rowid = try row.int64(0)
        column = try row.text(1)
        term = try row.text(2)
    }
}

/// Every token instance.
enum VocabularyInstances: StoreQuery {
    /// All of them.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One instance.
    typealias Row = VocabularyInstance

    /// The SQL.
    var sql: StaticString { "SELECT doc, col, term FROM temp.search_vocabulary" }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// An event's `redaction` code (1: not redacted).
enum RedactionProbe: StoreQuery {
    /// By event.
    case state

    /// The event.
    typealias Bindings = EventNid
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT redaction FROM event WHERE event_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One use row as a test reads it.
struct UseRow: SQLRowDecodable, Sendable {
    /// The openings' bytes.
    let openings: [UInt8]
    /// The last send or reply.
    let last: Int64?
    /// `last_opened`.
    let lastOpened: Int64?

    /// Decodes `openings, last, last_opened`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        openings = try row.blob(0)
        last = try row.optionalInt64(1)
        lastOpened = try row.optionalInt64(2)
    }
}

/// The use tables' first rows.
enum UseProbe: StoreQuery {
    /// `use_conversation`.
    case conversations
    /// `use_person`.
    case people

    /// No parameters.
    typealias Bindings = NoBindings
    /// A row.
    typealias Row = UseRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .conversations: "SELECT openings, last_sent_ms, last_opened FROM use_conversation"
        case .people: "SELECT openings, last_replied_ms, last_opened FROM use_person"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// Row counts of the search file's tables.
enum TableCount: StoreQuery {
    /// `search_record`.
    case records
    /// `search_meta`.
    case meta
    /// `use_conversation`.
    case conversations
    /// `use_person`.
    case people
    /// `recent_search`.
    case recent

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .records: "SELECT count(*) FROM search_record"
        case .meta: "SELECT count(*) FROM search_meta"
        case .conversations: "SELECT count(*) FROM use_conversation"
        case .people: "SELECT count(*) FROM use_person"
        case .recent: "SELECT count(*) FROM recent_search"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}

/// A compaction job's mark (FabricWork's `job_mark`).
enum JobMarkWrite: StoreStatement {
    /// The insert.
    case insert

    /// The job and the item.
    typealias Bindings = Parameters<String, [UInt8]>

    /// The SQL.
    var sql: StaticString { "INSERT OR IGNORE INTO job_mark (job, item, priority) VALUES (?, ?, 0)" }
    /// The work module.
    var module: SchemaModuleID { .search }
}

/// A statement that changes nothing, for a write whose only effect is its marks.
enum MarkOnly: StoreStatement {
    /// The statement.
    case noop

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE store_meta SET commit_seq = commit_seq WHERE id = -1" }
    /// The core module.
    var module: SchemaModuleID { .core }
}
