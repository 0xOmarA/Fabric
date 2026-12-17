import FabricCore
import FabricSQLite
@testable import FabricSearch
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The person's use facts as the first page reads them (`UseFacts.read`, R7 and R8): from the attached search file's
/// use rows and the store's own list of direct conversations, in one snapshot of the store with the file attached.
@Suite(.scratchDirectory)
struct SearchFileUseFactsReadTests {
    /// Now, on this Mac's clock.
    static let now: Int64 = 1_700_000_000_000
    /// One day.
    static let day: Int64 = 86_400_000
    @Test func recentSendsAndValidDirectEntriesContributeToRanking() async throws {
        let store = try await SearchStore.make()
        let opened = try await SearchFileOpening.open(
            paths: store.location.paths, state: SearchStoreState(store), connect: Self.connect(store))
        let me = TestIDs.user("@me:fabric.test")
        let sentRecently = TestIDs.room("used-sent")
        let sentLongAgo = TestIDs.room("unused-sent")
        let direct = TestIDs.user("@direct:fabric.test")
        let invalidDirect = TestIDs.user("@invalid:fabric.test")
        let connection = try Self.connect(store)(opened.attachment)
        try connection.execute(
            """
            INSERT INTO search.use_conversation (room_id, last_sent_ms, openings, opened_days) VALUES
              ('\(sentRecently.rawValue)', \(Self.now - 29 * Self.day), x'', x''),
              ('\(sentLongAgo.rawValue)', \(Self.now - 31 * Self.day), x'', x'')
            """)
        connection.close()
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(writeDirectEntry, Parameters(direct.rawValue, "!dm:fabric.test", Int64(1)), effect: .bookkeeping)
            try txn.execute(writeDirectEntry, Parameters(me.rawValue, "!self:fabric.test", Int64(1)), effect: .bookkeeping)
            try txn.execute(writeDirectEntry, Parameters(invalidDirect.rawValue, "not a room", Int64(3)), effect: .bookkeeping)
        }
        let readers = try ReaderPool(
            store: store.location, connections: try ReaderCount(1), profile: .host, sealing: FixedKeys(), searchFile: opened.attachment)

        let facts = try await readers.read { snapshot throws(StoreFailure) in try UseFacts.read(me: me, at: Self.now, in: snapshot) }.value

        #expect(facts.me == me)
        #expect(facts.usedConversations == [sentRecently])
        #expect(facts.people == [direct])
        await store.close()
    }

    /// The writer's connection as the opening tests make it: a scratch main beside the store, the file attached.
    static func connect(_ store: SearchStore) -> @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection {
        let main = store.location.paths.directory.appending(path: "use-facts-main.sqlite")
        return { attachment throws(StoreFailure) in try SearchFileScratch.writer(main, search: attachment) }
    }
}
