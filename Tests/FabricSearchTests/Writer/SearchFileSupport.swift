import CryptoKit
import FabricCore
import FabricJSON
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestStore
import Foundation
import Synchronization
import Testing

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

/// Counts of search records and outbox entries.
enum TestSearchSQL {
    /// The tests' reads of the search file.
    /// Every record in key order.
    static let records: some StoreQuery<NoBindings, StoredRecord> = SearchFileModule.query(
        "SELECT doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis FROM search_record ORDER BY doc_id"
    )

    /// The outbox rows in the account store.
    /// The message (or the removed conversation) of every row, in the order written.
    /// The event ID, or the room ID of a conversation's removal.
    static let outbox: some StoreQuery<NoBindings, String> = SearchModule.query(
        "SELECT coalesce(event_id, room_id) FROM search_outbox ORDER BY seq"
    )
}

/// The FTS5 rows that hold a token.
/// Rowids whose column matches the query.
/// An FTS5 query.
private let searchFileMatch: some StoreQuery<String, Int64> = SearchFileModule.query(
    "SELECT rowid FROM search_text WHERE search_text MATCH ? ORDER BY rowid"
)

/// One `search_meta` value.
/// Binds the key.
private let searchFileMeta: some StoreQuery<String, Int64> = SearchFileModule.query("SELECT value FROM search_meta WHERE key = ?")

/// An account store whose registry runs `SearchFileStage`, with a sealed search file beside it and the live index over
/// both, opened and recovered as the account runtime would.
struct SearchFileHarness {
    let store: SearchStore
    let file: SearchFileConnection
    let attachment: SearchFileAttachment
    let live: SearchFileLiveIndex
    /// The analyser.
    let analyzer: SearchAnalyzer
    /// What the recovery at open found and did.
    let recovery: SearchFileRecovery
    /// The test VFS's world over the search file's folder alone, when the harness was opened with one: its faults
    /// reach the search file and never the account store.
    let searchWorld: SQLiteTestWorld?

    /// What the recovery at open wrote.
    var recovered: SearchWriteCounts { recovery.counts }

    /// A new store and search file in a new scratch folder.
    static func make(
        named name: String = "search-file", receiveLimit: ServerInstant = SearchStore.receiveLimit,
        shape: SearchDrainShape = .standard
    ) async throws -> SearchFileHarness {
        let created = try await SearchStore.make(named: name)
        let root = created.root
        await created.close()
        return try await open(root: root, receiveLimit: receiveLimit, shape: shape)
    }

    /// The store and search file in `root`, opened again (a relaunch) with fresh progress; recovery runs before
    /// anything else.
    static func open(
        root: URL, plaintext: TestPlaintext = TestPlaintext(),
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
        let attachment = Self.attachment(in: folder)
        let file = try Self.connection(for: attachment, policy: fileCheckpoints)
        let analyzer = SearchAnalyzer(forms: TableWordForms.standard)
        let drainer = SearchOutboxDrain(
            ownUser: SearchStore.alice, plaintext: plaintext, analyzer: analyzer, clock: FixedSearchReceiveClock(receiveLimit))
        let live = SearchFileLiveIndex(
            readers: readers, file: file, drainer: drainer,
            progress: progress, shape: shape)
        let recovery = try await live.recover()
        _ = await file.checkpointer.settled()
        return SearchFileHarness(
            store: store, file: file, attachment: attachment, live: live, analyzer: analyzer, recovery: recovery, searchWorld: searchWorld)
    }

    var fileURL: URL { attachment.file }

    static func attachment(in folder: URL, named name: String = "search.sqlite") -> SearchFileAttachment {
        let key = PageKey(key: SymmetricKey(data: [UInt8](repeating: 8, count: 32)), generation: 1)
        return SearchFileAttachment(file: folder.appending(path: name), key: key, sealedBefore: 0)
    }

    static func connection(for attachment: SearchFileAttachment, policy: CheckpointPolicy = .manual) throws -> SearchFileConnection {
        let main = attachment.file.appendingPathExtension("main")
        return try SearchFileScratch.searchConnection(
            wrapping: SearchFileScratch.writer(main, search: attachment), store: main, search: attachment, policy: policy)
    }

    /// Mirror the owner's second drain after a checkpoint, so it learns what is durable.
    func checkpoint() async throws {
        await file.checkpointer.searchPassNow()
        _ = try await live.drain()
    }

    /// The next counted call of the search file's world.
    func nextSearchOrdinal() throws -> SQLiteIOOrdinal {
        let world = try #require(searchWorld)
        return try #require(SQLiteIOOrdinal((world.ledger.lastOrdinal?.value ?? 0) + 1))
    }

    /// Every record.
    func records() async throws -> [StoredRecord] {
        try await file.read { txn throws(StoreFailure) in try txn.query(TestSearchSQL.records, NoBindings()) }
    }

    /// The record of `event`, if any.
    func record(_ event: TestEvent) async throws -> StoredRecord? {
        try await records().first { $0.event == event.id.rawValue }
    }

    /// The event IDs whose text column holds the word token `word`.
    func events(withWord word: String, mark: TokenMark = .word) async throws -> [String] {
        try await events(matching: "t : \"\(IndexToken(position: 0, mark: mark, text: word).stored)\"")
    }

    /// The event IDs whose field column holds `field`.
    func events(withField field: FieldToken) async throws -> [String] {
        try await events(matching: "f : \"\(field.stored)\"")
    }

    /// The event IDs of the FTS5 rows `query` matches; a row without a record shows as `orphan:<rowid>`.
    private func events(matching query: String) async throws -> [String] {
        let records = try await self.records()
        let rowids = try await file.read { txn throws(StoreFailure) in try txn.query(searchFileMatch, query) }
        return rowids.map { rowid in records.first { $0.key == rowid }?.event ?? "orphan:\(rowid)" }
    }

    /// Read the real postings through FTS5's vocabulary table.
    func indexDump() async throws -> [Int64: [String: Set<String>]] {
        let instances = try await file.write { txn throws(StoreFailure) in
            try txn.execute(vocabularyTable, NoBindings())
            return try txn.query(vocabularyInstances, NoBindings())
        }
        var dump: [Int64: [String: Set<String>]] = [:]
        for instance in instances {
            dump[instance.rowid, default: [:]][instance.column, default: []].insert(instance.term)
        }
        return dump
    }

    /// One integer of the search file's `search_meta`, if written.
    func metaInteger(_ key: String) async throws -> Int64? {
        try await file.read { txn throws(StoreFailure) in try txn.query(searchFileMeta, key).first }
    }

    /// The account store's outbox rows (event IDs, or room IDs of conversation removals).
    func outbox() async throws -> [String] {
        try await store.read { txn throws(StoreFailure) in try txn.query(TestSearchSQL.outbox, NoBindings()) }
    }

    func appliedCommit() async throws -> Int64 {
        try await file.read { txn throws(StoreFailure) in
            try txn.query(searchFileMeta, SearchMetaKey.appliedCommit.rawValue).first
        } ?? 0
    }

    /// Applies what the last commits left in the outbox.
    @discardableResult
    func drain() async throws -> SearchWriteCounts {
        let counts = try await live.drain()
        try await checkpoint()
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
                TestTimelineSQL.writeEffectiveVersion, Parameters(editRef.nid, SearchStore.version(edit.raw, decryption: payload.encoded())),
                effect: .changes([.decryption: [.event(room, edit.id)], .relations: [.event(room, edit.id)]]))
            guard try txn.query(redactionProbe, target.nid).first == 1 else {
                return
            }
            try txn.execute(
                TestTimelineSQL.writeEffectiveEdit,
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
                TestTimelineSQL.insertEventIfAbsent,
                Parameters(editRef.nid, roomNid, sender, edit.type, edit.timestamp, Int64(1), edit.raw, Int64(edit.raw.count)),
                effect: .changes([.timeline: [.room(room), .event(room, edit.id)]]))
            try txn.execute(
                TestTimelineSQL.writeEffectiveVersion, Parameters(editRef.nid, SearchStore.version(edit.raw, decryption: payload.encoded())),
                effect: .changes([.relations: [.event(room, edit.id)]]))
            guard case .interned(let target) = try txn.lookup(original.id) else {
                return
            }
            try txn.execute(
                TestTimelineSQL.writeEffectiveEdit,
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
                    TestTimelineSQL.insertEventIfAbsent,
                    Parameters(reference.nid, roomNid, sender, event.type, event.timestamp, Int64(1), event.raw, Int64(event.raw.count)),
                    effect: .changes([.timeline: [.room(room), .event(room, event.id)]]))
                try txn.execute(
                    TestTimelineSQL.writeEffectiveVersion, Parameters(reference.nid, SearchStore.version(event.raw, decryption: [])),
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
                jobMarkWrite, Parameters("compaction", Array(room.rawValue.utf8)), effect: .changes([.membership: [.room(room)]]))
        }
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
                    TestTimelineSQL.insertEventIfAbsent,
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
                TestTimelineSQL.insertEventIfAbsent,
                Parameters(
                    reference.nid, roomNid, sender, original.type, original.timestamp, Int64(1), original.raw, Int64(original.raw.count)),
                effect: .changes([.timeline: [.room(room), .event(room, original.id)]]))
            guard case .interned(let editRef) = try txn.lookup(edit.id) else {
                return
            }
            try txn.execute(
                TestTimelineSQL.writeEffectiveEdit,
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
/// Creates it once per connection.
private let vocabularyTable: some StoreStatement<NoBindings> = SearchFileModule.statement(
    "CREATE VIRTUAL TABLE IF NOT EXISTS temp.search_vocabulary USING fts5vocab(search, search_text, instance)"
)

/// One token instance of the index.
struct VocabularyInstance: SQLRowDecodable, Sendable {
    /// The FTS5 rowid.
    let rowid: Int64
    /// `t` or `f`.
    let column: String
    let term: String

    /// Decodes `doc, col, term`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        rowid = try row.int64(0)
        column = try row.text(1)
        term = try row.text(2)
    }
}

/// Every token instance.
private let vocabularyInstances: some StoreQuery<NoBindings, VocabularyInstance> = SearchFileModule.query(
    "SELECT doc, col, term FROM temp.search_vocabulary"
)

/// An event's `redaction` code (1: not redacted).
private let redactionProbe: some StoreQuery<EventNid, Int64> = SyncModule.query("SELECT redaction FROM event WHERE event_nid = ?")

/// A compaction job's mark (FabricWork's `job_mark`).
/// Binds the job and the item.
private let jobMarkWrite: some StoreStatement<Parameters<String, [UInt8]>> = SearchModule.statement(
    "INSERT OR IGNORE INTO job_mark (job, item, priority) VALUES (?, ?, 0)"
)

/// A statement that changes nothing, for a write whose only effect is its marks.
/// The statement.
private let markOnly: some StoreStatement<NoBindings> = CoreModule.statement(
    "UPDATE store_meta SET commit_seq = commit_seq WHERE id = -1"
)
