import FabricCore
import FabricStore
import FabricTestScratchTesting
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// `with:` resolved from the account store and the search file: a direct conversation with the person (from
/// `m.direct`) or a thread they wrote in (a reply of theirs, or a message of theirs that has replies).
@Suite(.scratchDirectory)
struct WithResolutionTests {
    /// `with:@cat` finds the direct conversation with Cat, the thread Cat replied in (its root and its replies), and
    /// the thread Cat started; not a conversation Cat never wrote in. Mistake caught: `with:` read as `from:`, or the
    /// direct conversations read from the wrong person's entry.
    @Test func withFindsTheDirectConversationAndTheThreadsThePersonWroteIn() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let catRoom = TestIDs.room("withcat")
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(DirectEntryWrite.insert, Parameters(ReaderFixture.cat.rawValue, catRoom.rawValue, DirectEntryValidity.valid.rawValue), effect: .bookkeeping)
            try txn.execute(DirectEntryWrite.insert, Parameters(ReaderFixture.ann.rawValue, ReaderFixture.daily.rawValue, DirectEntryValidity.valid.rawValue), effect: .bookkeeping)
        }
        let fixture = try ReaderFixture()
        let root = TestIDs.event("root")
        let started = TestIDs.event("started")
        try fixture.file.add("plan root by bob", at: ReaderFixture.ago(days: 6), room: ReaderFixture.quiet, sender: ReaderFixture.bob, kinds: [.thread], event: root)
        try fixture.file.add("plan reply by cat", at: ReaderFixture.ago(days: 5), room: ReaderFixture.quiet, sender: ReaderFixture.cat, kinds: [.thread], thread: root)
        try fixture.file.add("plan started by cat", at: ReaderFixture.ago(days: 4), room: ReaderFixture.other, sender: ReaderFixture.cat, kinds: [.thread], event: started)
        try fixture.file.add("plan reply by bob", at: ReaderFixture.ago(days: 3), room: ReaderFixture.other, sender: ReaderFixture.bob, kinds: [.thread], thread: started)
        try fixture.add("plan in the direct conversation", daysAgo: 2, room: catRoom, sender: ReaderFixture.me)
        try fixture.add("plan elsewhere", daysAgo: 1, room: ReaderFixture.daily, sender: ReaderFixture.bob)
        let structured = Q.all(Q.require(.term("plan", beginning: false)), Q.require(.with(ReaderFixture.cat)))
        let people = StoredWithResolution.people(in: structured)

        // Act
        let direct = try await store.read { snapshot throws(StoreFailure) in
            try StoredWithResolution.directConversations(of: people, in: snapshot)
        }
        let resolution = StoredWithResolution(direct: direct, threads: try StoredWithResolution.threadRoots(of: people, in: fixture.file))
        let query = try EngineQueryBuilder(analyzer: StandInAnalyzer(), with: resolution).query(structured, sort: .newest, scope: .account)
        let reader = SearchFileReader(store: fixture.file, authority: StoreAgrees(), clock: StillClock(now: ReaderFixture.now), words: StandInAnalyzer())
        let page = try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: ReaderFixture.noUse)

        // Assert
        #expect(people == [ReaderFixture.cat])
        #expect(resolution.directConversations(with: ReaderFixture.cat) == [TestIDs.room("withcat")])
        #expect(resolution.threads(writtenBy: ReaderFixture.cat) == [root, started])
        #expect(page.texts == ["plan in the direct conversation", "plan reply by bob", "plan started by cat", "plan reply by cat", "plan root by bob"])
        await store.close()
    }
}

/// Writes one `m.direct` entry.
enum DirectEntryWrite: StoreStatement {
    /// One entry.
    case insert

    /// The user, the room, the validity.
    typealias Bindings = Parameters<String, String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO direct_entry (user_key, room_key, validity) VALUES (?, ?, ?)" }
    /// The sync module's table.
    var module: SchemaModuleID { .sync }
}
