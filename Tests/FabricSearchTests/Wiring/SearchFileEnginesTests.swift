import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing
@testable import FabricSearchEngine
@testable import FabricSearchWiring

/// The search file's engine behind the seam (`FabricSearchWiring`, `docs/research/search-spec-proposal.md#the-search-engine-contract`), over a real sealed
/// file attached to a real account store: what the gate learns from the file's move rows, what a page answers from the
/// file, and that a cursor of another file or none is told apart from a failure.
@Suite(.scratchDirectory)
struct SearchFileEnginesTests {
    /// The shipped seam reads its account's sealed spelling vocabulary and suppresses it for a conversation grant.
    @Test func spellingUsesTheSealedFilesWrittenWords() async throws {
        // Arrange
        let file = try await OpenedSearchFile.make()
        let room = TestIDs.room("observing")
        try await file.store.setRoom(room, own: .joined)
        try await file.store.store([TestEvent.text("word", "the observatory opens tonight", at: 1_000)], in: room)
        let connection = try file.handle.writerConnection()
        let live = SearchFileWriterParts().liveIndex(
            readers: file.store.readers, file: connection, ownUser: SearchStore.alice, plaintext: file.store.plaintext,
            analyzer: SearchAnalyzer(forms: SystemWordForms()), clock: FixedSearchReceiveClock(SearchStore.receiveLimit))
        _ = try await live.recover()
        let move = SearchMove(
            readers: file.store.readers,
            writer: SearchFileMoveWriter(live: live, readers: file.handle.file.readers, salt: file.salt, store: SearchStoreState(file.store)),
            me: SearchStore.alice)
        try #require(try await move.step(first: [room]) == .begun(conversations: 1))
        _ = try await move.step(first: [room])
        try #require(try await move.step(first: [room]) == .finished)
        let search = MessageSearchEngines(choice: .shipped, searchFile: SearchFileEngines(now: { 1_735_689_600_000 })).account(file.parts)

        // Act
        let found = try await search.corrections(of: UserText("obsevatory"), visible: .everything)
        let restricted = try await search.corrections(of: UserText("obsevatory"), visible: .only([room]))
        await connection.close()
        await file.close()

        // Assert
        #expect(found == [SearchSuggestedWord(word: UserText("observatory"), messages: 1, distance: 1)])
        #expect(restricted.isEmpty)
    }

    /// The gate covers nothing before the move's first transaction, a conversation only once its row is done, and the
    /// whole account only once every row is done; with no file in this process it covers nothing.
    @Test func theGateFollowsTheFilesMoveRows() async throws {
        // Arrange
        let file = try await OpenedSearchFile.make()
        let done = TestIDs.room("done")
        let walking = TestIDs.room("walking")
        let search = SearchFileEngines(now: { 1_735_689_600_000 }).account(file.parts)
        let noFile = SearchFileEngines(now: { 1_735_689_600_000 }).account(file.parts(withFile: false))

        // Act
        let beforeMove = await search.covers(.account, visible: .everything)
        try file.execute(
            "INSERT INTO search.move_conversation (room_id, below_event, to_move, moved, done) VALUES ('\(done.rawValue)', NULL, 4, 4, 7), ('\(walking.rawValue)', 90, 9, 2, 0)")
        let doneOne = await search.covers(.rooms(SearchRooms(single: done)), visible: .everything)
        let walkingOne = await search.covers(.rooms(SearchRooms(single: walking)), visible: .everything)
        let account = await search.covers(.account, visible: .everything)
        let seenDoneOnly = await search.covers(.account, visible: .only([done]))
        let withoutFile = await noFile.covers(.rooms(SearchRooms(single: done)), visible: .everything)
        await file.close()

        // Assert
        #expect([beforeMove, doneOne, walkingOne, account, seenDoneOnly, withoutFile] == [false, true, false, false, true, false])
    }

    /// A138: while the file is still being built, "Still preparing search: N%" counts every message the file holds,
    /// those the live path wrote as well as the walk's, out of those and the walk still to move. Here the walk has only
    /// begun (1,000 to move, none moved) and the live path has written 300 messages: the page says 300 of 1,300. Fails
    /// if the share counts only the walk's own events (0 of 1,000 on develop 898f831fb6, "0%" over a page of results).
    @Test func thePreparingShareCountsEveryMessageTheFileHolds() async throws {
        // Arrange
        let file = try await OpenedSearchFile.make()
        let walking = TestIDs.room("walking")
        let pager = SearchFileEngines(now: { 1_735_689_600_000 }).account(file.parts).pager()
        try file.execute("INSERT INTO search.move_conversation (room_id, below_event, to_move, moved, done) VALUES ('\(walking.rawValue)', 900, 1000, 0, 0)")
        let records = (0..<300).map { index in
            "(\(index + 1), '$live-\(index):example.org', '\(walking.rawValue)', '@bob:example.org', NULL, 0, x'00', 'live message \(index)', 0)"
        }
        try file.execute(
            "INSERT INTO search.search_record (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis) VALUES "
                + records.joined(separator: ", "))

        // Act
        let outcome = try await pager.page(Self.request("pricing", sort: .newest))
        await file.close()

        // Assert
        guard case .page(let answer) = outcome else {
            Issue.record("the page was superseded")
            return
        }
        #expect(answer.coverage.preparing == SearchPreparing(searchable: 300, total: 1_300))
    }

    /// A page of an empty file is the file's answer, in the order asked, with no hits and no next page; a page asked
    /// with no file in this process is a failure to answer, and a next page of another file's cursor is expired.
    @Test func aPageIsTheFilesAnswerAndAForeignCursorExpires() async throws {
        // Arrange
        let file = try await OpenedSearchFile.make()
        let engines = SearchFileEngines(now: { 1_735_689_600_000 })
        let pager = engines.account(file.parts).pager()
        let noFile = engines.account(file.parts(withFile: false)).pager()
        let other = MessagePageCursor(engine: .searchFile, snapshot: MessagePageMoment(file: [1, 2, 3], mark: 0), token: [0] + Array(repeating: 0, count: 16))

        // Act
        let outcome = try await pager.page(Self.request("pricing", sort: .oldest))
        let withoutFile = await Self.failure { () async throws(SearchFailure) -> MessagePageOutcome in
            try await noFile.page(Self.request("pricing", sort: .relevance))
        }
        let foreign = await Self.failure { () async throws(SearchFailure) -> MessagePageOutcome in
            try await pager.page(Self.request("pricing", sort: .relevance, after: other))
        }
        await file.close()

        // Assert
        guard case .page(let answer) = outcome else {
            Issue.record("the file's first page was superseded")
            return
        }
        #expect(answer.answeredBy == .searchFile)
        #expect(answer.sort == .oldest)
        #expect(answer.hits.isEmpty)
        #expect(answer.next == nil)
        #expect(answer.snapshot.file == file.salt.bytes)
        guard case .indexDamaged? = withoutFile, case .cursorExpired? = foreign else {
            Issue.record("no file and a foreign cursor were not told apart: \(String(describing: withoutFile)), \(String(describing: foreign))")
            return
        }
    }

    /// The whole path on a real file: a conversation the move writes into the file through the writer's live index is
    /// covered by the gate, and a search of it through the seam is the file's answer, with every matching message once,
    /// newest first, none withheld, and no other. Fails if the move's batches, the gate's rows, the store's word on the
    /// hits or the page's read through the seam broke between the writer and the reader. The account's membership of the
    /// conversation is recorded as the state writer records it: the store vouches for a hit only in a conversation the
    /// account is in or has left, so without it every hit is withheld.
    @Test func aConversationMovedIntoTheFileIsSearchedThroughTheSeam() async throws {
        // Arrange
        let file = try await OpenedSearchFile.make()
        let room = TestIDs.room("moved")
        let events = (0..<40).map { TestEvent.text("moved-\($0)", $0 % 2 == 0 ? "pricing plan \($0)" : "lunch at noon \($0)", at: Int64(1_000 + $0)) }
        try await file.store.setRoom(room, own: .joined)
        try await file.store.store(events, in: room, perTransaction: 40)
        let live = SearchFileWriterParts().liveIndex(
            readers: file.store.readers, file: try file.handle.writerConnection(), ownUser: SearchStore.alice, plaintext: file.store.plaintext,
            analyzer: SearchAnalyzer(forms: SystemWordForms()), clock: FixedSearchReceiveClock(SearchStore.receiveLimit))
        _ = try await live.recover()
        let move = SearchMove(
            readers: file.store.readers,
            writer: SearchFileMoveWriter(live: live, readers: file.handle.file.readers, salt: file.salt, store: SearchStoreState(file.store)),
            me: SearchStore.alice)
        let search = MessageSearchEngines(choice: .searchFile, searchFile: SearchFileEngines(now: { 1_735_689_600_000 })).account(file.parts)

        // Act
        let before = await search.answering(.rooms(SearchRooms(single: room)), visible: .everything)
        try #require(try await move.step(first: [room]) == .begun(conversations: 1))
        _ = try await move.step(first: [room])
        try #require(try await move.step(first: [room]) == .finished)
        let after = await search.answering(.rooms(SearchRooms(single: room)), visible: .everything)
        let outcome = try await search.pager().page(Self.request("pricing", sort: .newest))
        await file.close()

        // Assert
        #expect(before == .blindIndex)
        #expect(after == .searchFile)
        guard case .page(let answer) = outcome else {
            Issue.record("the page was superseded")
            return
        }
        #expect(answer.answeredBy == .searchFile)
        #expect(answer.withheld == 0)
        let pricing = events.enumerated().filter { $0.offset % 2 == 0 }.map(\.element.id)
        #expect(answer.hits.map(\.event) == pricing.reversed())
    }

    /// The reader's continuation survives the cursor's bytes both ways, and bytes the wiring did not write are no cursor.
    @Test func theReadersCursorSurvivesItsBytes() {
        // Arrange
        let token = WiredCursor.encode(.afterKey(KeyCursor(after: SearchDocKey(rawValue: 123_456_789), asOf: -5)))
        let ranked = WiredCursor.encode(.ranked(RankedCursor(rankedAt: 77, shown: [SearchDocKey(rawValue: 3), SearchDocKey(rawValue: Int64.max)])))

        // Act
        let back = [WiredCursor.decode(token), WiredCursor.decode(ranked)]
        let junk = [WiredCursor.decode([]), WiredCursor.decode([9] + token.dropFirst()), WiredCursor.decode(Array(token.dropLast()))]

        // Assert
        #expect(back == [.afterKey(KeyCursor(after: SearchDocKey(rawValue: 123_456_789), asOf: -5)),
            .ranked(RankedCursor(rankedAt: 77, shown: [SearchDocKey(rawValue: 3), SearchDocKey(rawValue: Int64.max)]))])
        #expect(junk.allSatisfy { $0 == nil })
    }

    /// Mistake: a search answered from a search file that is behind what the store already holds (the lead's decision
    /// of 2026-11-23 09:32; row H24 on build 58 searched 190 ms after the sync that carried the message, before the
    /// file had written it, and the open page never showed it). The real owner runs with its drain held back (it hears
    /// of no store commit), a message is stored, and a search through the seam finds it at once.
    @Test func aSearchWaitsForTheWritesTheStoreAlreadyHolds() async throws {
        // Arrange
        let engines = SearchFileEngines(now: { 1_735_689_600_000 })
        let owner = WiredFileOwner(user: SearchStore.alice, engines: engines)
        let file = try await OpenedSearchFile.make(stages: [owner.stage])
        let room = TestIDs.room("arriving")
        try await file.store.setRoom(room, own: .joined)
        let work = SearchFileOwnerWork(
            handle: file.handle, readers: file.store.readers, storeState: SearchStoreState(file.store), plaintext: file.store.plaintext,
            clock: FixedSearchReceiveClock(SearchStore.receiveLimit), commits: ChangeFeed().subscribeToEveryCommit(), world: HeldMoveWorld(),
            activity: .untracked)
        let running = Task { await owner.run(work) }
        await file.handle.untilCatchesUp()
        try await file.store.store([TestEvent.text("arrived", "the lapwing nests by the pond", at: 2_000)], in: room)
        let pending = try await file.store.read { txn throws(StoreFailure) in try txn.query(OutboxProbe.rows, NoBindings()) }

        // Act
        let outcome = try await engines.account(file.parts).pager().page(Self.request("lapwing", sort: .newest))
        running.cancel()
        await running.value
        await file.close()

        // Assert
        #expect(pending == [TestIDs.event("arrived").rawValue])
        guard case .page(let answer) = outcome else {
            Issue.record("the page was superseded")
            return
        }
        #expect(answer.hits.map(\.event) == [TestIDs.event("arrived")])
    }

    /// A first page of `text` under `sort`, or the page after `after`.
    static func request(_ text: String, sort: SearchSort, after: MessagePageCursor? = nil) -> MessagePageRequest {
        let parsed = SearchQueryParser.parse(text, dates: QueryDateContext(now: Date(timeIntervalSince1970: 1_735_689_600), timeZone: .gmt))
        let structured = ResolvedSearchQuery(query: parsed, people: [:], conversations: [:]).structured ?? StructuredQuery(requirements: [])
        return MessagePageRequest(typed: UserText(text), query: structured, sort: sort, scope: .account, visible: .everything, after: after, sequence: 1)
    }

    /// The failure of `body`, nil when it answered.
    static func failure(_ body: () async throws(SearchFailure) -> MessagePageOutcome) async -> SearchFailure? {
        do throws(SearchFailure) {
            _ = try await body()
            return nil
        } catch {
            return error
        }
    }
}

/// A move world whose conditions hold the move until the task is cancelled: the search file is written by the live path
/// alone.
struct HeldMoveWorld: SearchMoveWorld {
    /// A serious thermal state, which holds the move.
    func conditions() async -> SearchMoveConditions {
        SearchMoveConditions(power: .thermallyLimited, sinceInput: nil, searching: false)
    }

    /// Returns only when the task is cancelled.
    func conditionsChange() async {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        for await _ in stream {}
        continuation.finish()
    }

    /// Returns at once.
    func sleep(for duration: Duration) async {}

    /// None.
    func openConversations() async -> [RoomId] { [] }
}

/// A search store with its search file opened and attached to readers, and the handle the owner would hold.
struct OpenedSearchFile {
    /// The store.
    let store: SearchStore
    /// The file as opened.
    let opened: SearchFileOpening.Opened
    /// The owner's handle.
    let handle: SearchFileHandle

    /// The file's salt.
    var salt: SearchFileSalt { opened.identity.salt }

    /// A writing connection of the store in `paths` with a file attached as `search`, created if missing.
    static func connect(_ paths: AccountPaths) -> @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection {
        let main = paths.directory.appending(path: "wiring-main.sqlite")
        return { attachment throws(StoreFailure) in try SearchFileScratch.writer(main, search: attachment) }
    }

    /// A fresh store with its file created, its commits run through `stages` alone.
    static func make(stages: [any Projection]) async throws -> OpenedSearchFile {
        let created = try await SearchStore.make()
        let root = created.root
        await created.close()
        return try await make(store: try await SearchStore.open(root: root, stages: stages))
    }

    /// A fresh store with its file created.
    static func make(extra: [any SchemaModule.Type] = []) async throws -> OpenedSearchFile {
        try await make(store: try await SearchStore.make(extra: extra))
    }

    /// `store` with its file created.
    static func make(store: SearchStore) async throws -> OpenedSearchFile {
        let connect = Self.connect(store.location.paths)
        let opened = try await SearchFileOpening.open(paths: store.location.paths, state: SearchStoreState(store), connect: connect)
        let readers = try ReaderPool(
            store: store.location, connections: try ReaderCount(1), profile: .host, sealing: FixedKeys(), searchFile: opened.attachment)
        let file = SearchFileHandle.File(attachment: opened.attachment, identity: opened.identity, readers: readers)
        let main = store.location.paths.directory.appending(path: "wiring-main.sqlite")
        let handle = SearchFileHandle(
            file: file,
            connect: { attachment, onSearchCheckpoint throws(StoreFailure) in
                try SearchFileScratch.searchConnection(
                    wrapping: try SearchFileScratch.writer(main, search: attachment), store: main, search: attachment, policy: .standard,
                    onSearchCheckpoint: onSearchCheckpoint)
            },
            renew: { _ in file })
        return OpenedSearchFile(store: store, opened: opened, handle: handle)
    }

    /// The account's parts, with the owner's file or without one.
    func parts(withFile: Bool = true, user: UserId = SearchStore.alice) -> AccountSearchParts {
        let handle = withFile ? handle : nil
        return AccountSearchParts(
            account: store.location.account, user: user, readers: store.readers, damage: RecordingDamage(), searchFile: { handle })
    }

    /// The parts with the file.
    var parts: AccountSearchParts { parts(withFile: true) }

    /// Runs `sql` on a writing connection with the file attached as `search`.
    func execute(_ sql: String) throws {
        let connection = try Self.connect(store.location.paths)(opened.attachment)
        defer { connection.close() }
        try connection.execute(sql)
    }

    /// Closes the store.
    func close() async {
        await store.close()
    }
}
