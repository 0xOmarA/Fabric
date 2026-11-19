import FabricCore
import FabricSQLite
@testable import FabricSearchEngine
import FabricSearch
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
    /// Today's local day number at `now`.
    static let today = (now + Int64(TimeZone.current.secondsFromGMT(for: Date(timeIntervalSince1970: Double(now) / 1_000))) * 1_000)
        .quotientRoundingDown(by: day)

    /// Conversations written in within 30 days or opened on 3 of the last 14 local days (today and the 13 before) are
    /// used; one written in 31 days ago, or opened on 3 days of which one is 14 days back, is not. People replied to
    /// within 30 days or named by a valid `m.direct` entry are the person's; one replied to 40 days ago, one named by an
    /// invalid entry and the person themself are not. Fails if a window is off by a day (the deliberate mistake: a
    /// window of 15 days), if a conversation qualifies on its days in total rather than those in the window, or if an
    /// invalid direct entry counts.
    @Test func theWindowsAndTheDirectListDecide() async throws {
        // Arrange
        let store = try await SearchStore.make()
        let opened = try await SearchFileOpening.open(
            paths: store.location.paths, state: SearchStoreState(store), connect: Self.connect(store))
        let me = TestIDs.user("@me:fabric.test")
        let sentRecently = TestIDs.room("used-sent")
        let sentLongAgo = TestIDs.room("unused-sent")
        let openedOften = TestIDs.room("used-opened")
        let openedOnceTooEarly = TestIDs.room("unused-opened")
        let repliedRecently = TestIDs.user("@recent:fabric.test")
        let repliedLongAgo = TestIDs.user("@old:fabric.test")
        let direct = TestIDs.user("@direct:fabric.test")
        let invalidDirect = TestIDs.user("@invalid:fabric.test")
        let connection = try Self.connect(store)(opened.attachment)
        try Self.conversation(sentRecently, sent: Self.now - 29 * Self.day, days: [], on: connection)
        try Self.conversation(sentLongAgo, sent: Self.now - 31 * Self.day, days: [Self.today, Self.today - 1], on: connection)
        try Self.conversation(openedOften, sent: nil, days: [Self.today, Self.today - 6, Self.today - 13], on: connection)
        try Self.conversation(openedOnceTooEarly, sent: nil, days: [Self.today, Self.today - 6, Self.today - 14], on: connection)
        try Self.person(repliedRecently, replied: Self.now - 10 * Self.day, on: connection)
        try Self.person(repliedLongAgo, replied: Self.now - 40 * Self.day, on: connection)
        connection.close()
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(DirectEntryProbe.insert, Parameters(direct.rawValue, "!dm:fabric.test", Int64(1)), effect: .bookkeeping)
            try txn.execute(DirectEntryProbe.insert, Parameters(me.rawValue, "!self:fabric.test", Int64(1)), effect: .bookkeeping)
            try txn.execute(DirectEntryProbe.insert, Parameters(invalidDirect.rawValue, "not a room", Int64(3)), effect: .bookkeeping)
        }
        let readers = try ReaderPool(
            store: store.location, connections: try ReaderCount(1), profile: .host, sealing: FixedKeys(), searchFile: opened.attachment)

        // Act
        let facts = try await readers.read { snapshot throws(StoreFailure) in try UseFacts.read(me: me, at: Self.now, in: snapshot) }.value

        // Assert
        #expect(facts.me == me)
        #expect(facts.usedConversations == [sentRecently, openedOften])
        #expect(facts.people == [repliedRecently, direct])
        await store.close()
    }

    /// The writer's connection as the opening tests make it: a scratch main beside the store, the file attached.
    static func connect(_ store: SearchStore) -> @Sendable (SearchFileAttachment) throws(StoreFailure) -> SQLiteConnection {
        let main = store.location.paths.directory.appending(path: "use-facts-main.sqlite")
        return { attachment throws(StoreFailure) in try SearchFileScratch.writer(main, search: attachment) }
    }

    /// A `use_conversation` row with its last send and its days opened (newest first, as the writer keeps them).
    static func conversation(_ room: RoomId, sent: Int64?, days: [Int64], on connection: SQLiteConnection) throws {
        let blob = OpeningTimes(times: days.sorted(by: >)).bytes.map { String($0, radix: 16).leftPadded(to: 2) }.joined()
        let lastOpened = days.isEmpty ? "NULL" : String(Self.now)
        try connection.execute(
            """
            INSERT INTO search.use_conversation (room_id, last_sent_ms, openings, opened_days, last_opened)
            VALUES ('\(room.rawValue)', \(sent.map(String.init) ?? "NULL"), x'', x'\(blob)', \(lastOpened))
            """)
    }

    /// A `use_person` row with its last reply.
    static func person(_ user: UserId, replied: Int64, on connection: SQLiteConnection) throws {
        try connection.execute(
            """
            INSERT INTO search.use_person (user_id, direct, last_replied_ms, openings, last_opened)
            VALUES ('\(user.rawValue)', 0, \(replied), x'', NULL)
            """)
    }
}

/// Writes one `direct_entry` row, as the sync applies `m.direct`.
enum DirectEntryProbe: StoreStatement {
    /// One entry.
    case insert

    /// The user, the room and the validity.
    typealias Bindings = Parameters<String, String, Int64>

    /// The SQL.
    var sql: StaticString { "INSERT INTO direct_entry (user_key, room_key, validity) VALUES (?, ?, ?)" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

extension String {
    /// The string with leading zeros up to `width` characters.
    fileprivate func leftPadded(to width: Int) -> String {
        String(repeating: "0", count: max(0, width - count)) + self
    }
}
