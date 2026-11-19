import FabricCore
import FabricSQLite
@testable import FabricSearchEngine
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The writer on the search file as the app opens it, not a stand-in: the account's sealed `search.sqlite`
/// (`SearchFileOpening`), attached to a store connection of the writer's own (`SearchFileConnection`, `BEGIN DEFERRED`),
/// the real `SearchFileModule` with the FTS5 bridge's tokenizer `fabric`, the bridge's token columns
/// (`FabricTextEncoding`), the parts as the owner builds them (`SearchFileWriterParts`), and the checkpointer that follows
/// the sealed file's log, here after every commit. The analyser is the reader's stand-in, so what the writer indexes is
/// read back with the reader's own match plan (`MatchPlan`): the same words, forms and field tokens the results page
/// will ask for.
@Suite(.scratchDirectory)
struct SearchFileRealFileTests {
    /// The conversation.
    static let room = TestIDs.room("real-file")
    /// Another conversation.
    static let other = TestIDs.room("real-file-other")

    /// What the writer indexes is what the reader's plan finds, through the bridge, on the sealed attached file: a word
    /// and its form ("search" finds "searching", never "research"), an edited message by its new words only, nothing of
    /// a redacted one, and a conversation filter by the field token. Fails if the writer's columns or field tokens
    /// differ from what the reader's expression matches (the deliberate mistake: no field tokens written, so `in:` finds
    /// nothing), or if the writer writes an edit's or a redaction's old words.
    @Test func whatTheWriterIndexesIsWhatTheReadersPlanFinds() async throws {
        // Arrange
        let file = try await RealSearchFile.make()
        let searching = TestEvent.text("real-searching", "searching the archive", at: 1_700_000_000_000)
        let research = TestEvent.text("real-research", "research notes", at: 1_700_000_001_000)
        let edited = TestEvent.text("real-edited", "draft wording", at: 1_700_000_002_000)
        let edit = TestEvent.edit("real-edit", of: edited, body: "final wording", at: 1_700_000_003_000)
        let redacted = TestEvent.text("real-redacted", "withdrawn archive", at: 1_700_000_004_000)
        let elsewhere = TestEvent.text("real-elsewhere", "the archive elsewhere", at: 1_700_000_005_000)
        try await file.store.store([searching, research, edited, redacted], in: Self.room)
        try await file.store.store([elsewhere], in: Self.other)
        try await file.store.edit(edited, with: edit, in: Self.room)
        try await file.store.redact(redacted, in: Self.room)

        // Act
        _ = try await file.live.drain()
        let search = try file.matching(Q.words("search"))
        let archive = try file.matching(Q.words("archive"))
        let final = try file.matching(Q.words("final"))
        let draft = try file.matching(Q.words("draft"))
        let withdrawn = try file.matching(Q.words("withdrawn"))
        let archiveHere = try file.matching(Q.all(Q.require(.term("archive", beginning: false)), Q.require(.conversation([Self.room]))))

        // Assert
        #expect(search == [searching.id.rawValue])
        #expect(archive == [searching.id.rawValue, elsewhere.id.rawValue])
        #expect(final == [edited.id.rawValue])
        #expect(draft.isEmpty)
        #expect(withdrawn.isEmpty)
        #expect(archiveHere == [searching.id.rawValue])
        await file.close()
    }

    /// The outbox goes only as far as the sealed file's own checkpointer made durable, and the store's mirror of the
    /// applied commit follows it, with nothing written by hand: after a pass, a drain with nothing left to write learns
    /// the file's `checkpointedCommit`, the next store commit deletes every row up to it, and the store's
    /// `appliedCommit` then equals the file's. Fails if only a drain that writes learns the checkpoint (the deliberate
    /// mistake: no `learnCheckpoint()` at the end of a drain), which keeps the last batch's rows, and the eviction that
    /// waits on them, until more messages arrive.
    @Test func theOutboxFollowsTheSealedFilesCheckpoints() async throws {
        // Arrange
        let file = try await RealSearchFile.make()
        let first = TestEvent.text("real-first", "first message", at: 1_700_000_000_000)
        let second = TestEvent.text("real-second", "second message", at: 1_700_000_001_000)
        try await file.store.store([first], in: Self.room)
        _ = try await file.live.drain()
        _ = await file.connection.checkpointer.settled()

        // Act
        try await file.store.store([second], in: Self.room)
        _ = try await file.live.drain()
        _ = await file.connection.checkpointer.settled()
        _ = try await file.live.drain()
        try await file.store.store([TestEvent.text("real-third", "third message", at: 1_700_000_002_000)], in: Self.room)
        let outbox = try await file.store.read { txn throws(StoreFailure) in try txn.query(OutboxProbe.rows, NoBindings()) }
        let storeSeen = try await file.store.read { txn throws(StoreFailure) in
            try txn.query(StoreStateProbe.value, SearchStateKey.appliedCommit.rawValue).first
        }
        let checkpointed = try await file.connection.read { txn throws(StoreFailure) in
            try txn.query(SearchMetaIntegerQuery.value, SearchMetaKey.checkpointedCommit.rawValue).first
        }

        // Assert
        #expect(!outbox.contains(first.id.rawValue))
        #expect(!outbox.contains(second.id.rawValue))
        #expect(checkpointed != nil)
        #expect(storeSeen == checkpointed)
        await file.close()
    }

    /// With automatic checkpoints off, the last batch is committed before the checkpoint and the stamp. Resume the
    /// move from those rows with no new messages. One step must checkpoint the real file and commit the stamp.
    @Test func theMoveFinishesOnTheRealFile() async throws {
        // Arrange
        let file = try await RealSearchFile.make(policy: .manual)
        let messages = (0..<40).map { TestEvent.text("real-move-\($0)", "moved message \($0)", at: 1_700_000_000_000 + Int64($0)) }
        try await file.store.store(messages, in: Self.room)
        let salt = file.opened.identity.salt
        let writer = SearchFileMoveWriter(live: file.live, readers: file.store.readers, salt: salt, store: SearchStoreState(file.store))
        let move = SearchMove(readers: file.store.readers, writer: writer, me: SearchStore.alice)
        try #require(try await move.step(first: []) == .begun(conversations: 1))
        guard case .walked(let batch, _) = try await move.step(first: []), batch.done else {
            Issue.record("the last batch did not finish the walk")
            return
        }
        let before = try await writer.moveState()
        let beforeCheckpoint = await file.connection.checkpointer.settled()

        // Act
        let resumed = SearchMove(readers: file.store.readers, writer: writer, me: SearchStore.alice)
        let finish = try await resumed.step(first: [])
        let after = try await writer.moveState()
        let afterCheckpoint = await file.connection.checkpointer.settled()

        // Assert
        #expect(before.conversations[Self.room]?.moved == 40)
        #expect(!before.moved)
        #expect(beforeCheckpoint.searchCheckpointedMoveBatch == nil)
        #expect(finish == .finished)
        #expect(afterCheckpoint.searchCheckpointedMoveBatch == 1)
        #expect(try await file.recordCount() == 40)
        #expect(after.moved)
        await file.close()
    }

    /// Sign-out on the sealed attached file: no record and no use fact stay, and every page the clearing freed is given
    /// back, through the connection's own `search.`-qualified pragma. Fails if sign-out does not release the free pages
    /// of the attached file (the deliberate mistake: the release left out), which leaves the cleared pages inside it.
    @Test func signOutEmptiesTheSealedFile() async throws {
        // Arrange
        let file = try await RealSearchFile.make()
        let messages = (0..<200).map { TestEvent.text("real-out-\($0)", "message to clear \($0) " + String(repeating: "padding ", count: 40), at: 1_700_000_000_000 + Int64($0)) }
        try await file.store.store(messages, in: Self.room)
        _ = try await file.live.drain()
        try await file.live.recordUse(.openedConversation(Self.room, atMs: 1_700_000_000_000))
        let pagesBefore = try file.pragma("page_count")

        // Act
        try await file.live.signOut()
        _ = await file.connection.checkpointer.settled()

        // Assert
        let uses = try await file.connection.read { txn throws(StoreFailure) in try txn.query(RealFileProbe.uses, NoBindings()).first }
        #expect(try await file.recordCount() == 0)
        #expect(uses == 0)
        #expect(try file.pragma("freelist_count") == 0)
        #expect(try file.pragma("page_count") < pagesBefore)
        await file.close()
    }
}

/// The account's store and its real search file, the writer's parts over both, as the owner will wire them.
struct RealSearchFile {
    /// The store, its writer holding the parts' stage.
    let store: SearchStore
    /// The opened search file.
    let opened: SearchFileOpening.Opened
    /// The writer's connection, `search` attached for writing.
    let connection: SearchFileConnection
    /// The live index.
    let live: SearchFileLiveIndex
    /// The analyser, the reader's stand-in.
    let analyzer = StandInAnalyzer()

    /// A new store in a new scratch folder, its search file created and opened, the live index recovered.
    static func make(policy: CheckpointPolicy? = nil) async throws -> RealSearchFile {
        let created = try await SearchStore.make(named: "real-search-file")
        let root = created.root
        await created.close()
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let parts = SearchFileWriterParts()
        let registry = try ProjectionRegistry([parts.stage])
        let lease = try await FileLeaseAcquirer(modules: try SearchStore.modules(), build: BuildIdentity.buildNumber)
            .acquire(location, as: .app, wait: .immediate)
        let keys = FixedKeys()
        let writer = try FencedWriter(store: location, lease: lease, registry: registry, sealing: keys, feed: ChangeFeed(), checkpoints: .standard)
        let readers = try ReaderPool(store: location, connections: ReaderCount(2), profile: .host, sealing: keys)
        let plaintext = TestPlaintext()
        let store = SearchStore(root: root, location: location, writer: writer, readers: readers, registry: registry, plaintext: plaintext)
        let connect: @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection = { attachment throws(StoreFailure) in
            try writer.searchConnection(attachment, profile: .host, census: .standalone())
        }
        let opened = try await SearchFileOpening.open(paths: location.paths, state: SearchStoreState(store), connect: connect)
        // The owner's grant, as `FencedWriter.searchFileConnection` gives it (a scratch grant may not write a file named
        // as an account store, so its checkpointer would never pass).
        let connection = try SearchFileConnection(
            try connect(opened.attachment), store: location.paths.store, attachment: opened.attachment, grant: writer.grant,
            profile: .host, census: .standalone(), policy: policy ?? .passive(after: try CheckpointThreshold(frames: 1)))
        let live = parts.liveIndex(
            readers: readers, file: connection, ownUser: SearchStore.alice, plaintext: plaintext, analyzer: StandInAnalyzer(),
            clock: FixedSearchReceiveClock(SearchStore.receiveLimit))
        _ = try await live.recover()
        return RealSearchFile(store: store, opened: opened, connection: connection, live: live)
    }

    /// The events whose records the reader's plan of `query` matches, read on a reader of the store with the file
    /// attached, as the results page will read them.
    func matching(_ query: StructuredQuery) throws -> Set<String> {
        let engine = try EngineQueryBuilder(analyzer: analyzer, with: FixedWith()).query(query, sort: .relevance, scope: .account)
        guard let plan = MatchPlan(engine) else {
            return []
        }
        let reader = try SearchFileScratch.reader(store.location.paths.store, search: opened.attachment)
        defer { reader.close() }
        let select = try reader.prepareUncached(
            """
            SELECT search_record.event_id FROM search.search_text JOIN search.search_record ON search_record.doc_id = search_text.rowid
            WHERE search_text MATCH ?1
            """)
        try select.bind(.text(plan.expression), at: 1)
        var events = Set<String>()
        while try select.step() == .row {
            if case .text(let event) = select.column(at: 0) {
                events.insert(event)
            }
        }
        return events
    }

    /// One integer pragma of the search file, read on a reader of the store with the file attached.
    func pragma(_ name: String) throws -> Int64 {
        let reader = try SearchFileScratch.reader(store.location.paths.store, search: opened.attachment)
        defer { reader.close() }
        let select = try reader.prepareUncached("PRAGMA search.\(name)")
        guard try select.step() == .row, case .integer(let value) = select.column(at: 0) else {
            return -1
        }
        return value
    }

    /// How many records the file holds.
    func recordCount() async throws -> Int64 {
        try await connection.read { txn throws(StoreFailure) in try txn.query(RealFileProbe.records, NoBindings()).first ?? -1 }
    }

    /// Closes the connection and the store.
    func close() async {
        await connection.close()
        await store.close()
    }
}

/// Counts the attached file's records.
enum RealFileProbe: StoreQuery {
    /// `search_record`'s rows.
    case records
    /// `use_conversation`'s and `use_person`'s rows.
    case uses

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .records: "SELECT count(*) FROM search.search_record"
        case .uses: "SELECT (SELECT count(*) FROM search.use_conversation) + (SELECT count(*) FROM search.use_person)"
        }
    }
    /// The search file.
    var module: SchemaModuleID { .searchFile }
}
