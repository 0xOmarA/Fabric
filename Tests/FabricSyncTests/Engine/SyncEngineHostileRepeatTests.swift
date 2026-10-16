import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Live batches that end by repeating events the stream already delivered, the way the fault-matrix sweep's `hostile`
/// profile builds them (PLAN W13.1; DC 6.4 "Item isolation", DC 7.3 step 2): the batch's new events reach the live end
/// of the room that keeps the repeated inert event, as of any other room (the sweep's catch-up presentation test saw one
/// room of 300 keep its preview because its new message went below that event).
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct SyncEngineHostileRepeatTests {
    /// The skeleton's timeline holds a message and then an event whose content is not an object (identity readable:
    /// kept inert); the next batch repeats that message, carries a new message twice, junk items and the inert event
    /// again at its end. The new message is placed in main once, after the inert event: placed after the repeated
    /// message it would sit below the room's newest event, which the room list's preview and the notification
    /// horizon read.
    @Test func newMessageBetweenRepeatedEventsReachesTheLiveEnd() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = SyntheticSync.baseState(room: Self.room, creator: Self.me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: Self.me)]
        let first = [SyntheticSync.message("$first", sender: Self.me, body: "first")] + Self.spliced
        let second =
            [SyntheticSync.message("$first", sender: Self.me, body: "first")]
            + [SyntheticSync.message("$new", sender: Self.me, body: "new"), SyntheticSync.message("$new", sender: Self.me, body: "new")] + Self.spliced
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: first)])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [SyntheticSync.room(Self.room, state: [], timeline: second)])))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let room = Self.room

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s2" }
        let main = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(MainEventsQuery.ofRoom, room) }

        // Assert
        #expect(main.suffix(3) == ["$first", "$inert", "$new"])
    }

    /// A batch holds one message from another user and the items `hostile` splices after it: the room's notification
    /// count is one, since an event whose content is not an object, and one whose sender is no user ID, never count.
    @Test func splicedMalformedEventsNeverCount() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let state = SyntheticSync.baseState(room: Self.room, creator: Self.me, encrypted: false) + [SyntheticSync.ownJoin(of: Self.room, user: Self.me)]
        let timeline = [SyntheticSync.message("$from-bob", sender: "@bob:example.org", body: "hello")] + Self.spliced
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1", joined: [SyntheticSync.room(Self.room, state: state, timeline: timeline)])))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s1")))
        let room = try RoomId(Self.room)

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.token(in: snapshot) == "s1" }
        let counts = try await local.read { snapshot throws(StoreFailure) in try UnreadRead.counts(of: room, account: LocalEngine.me, in: snapshot) }

        // Assert
        guard case .counted(let counted) = counts else {
            Issue.record("the room has no counts: \(counts)")
            return
        }
        #expect(counted.total.notify.value == 1)
    }

    /// The room.
    private static let room = "!hostile:example.org"
    /// The account's user.
    private static let me = LocalEngine.me.rawValue
    /// What `hostile` appends to every timeline: items that are no events, an event without an ID, an event whose
    /// content is not an object and one whose sender is too long.
    private static let spliced = [
        "42", "null", #""not an event""#, #"{"content":{},"sender":"@malformed:example.org"}"#,
        #"{"event_id":"$inert","type":"m.room.message","sender":"@malformed:example.org","origin_server_ts":1,"content":"not an object"}"#,
        #"{"event_id":"$long","type":"m.room.message","sender":"@\#(String(repeating: "x", count: 300)):example.org","origin_server_ts":1,"content":{"msgtype":"m.text","body":"poison"}}"#,
    ]

    /// The stored streaming token, or none.
    private static func token(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> String? {
        guard case .stored(let record) = try snapshot.streamPosition(), case .streaming(let token) = record.phase else {
            return nil
        }
        return token.rawValue
    }
}

/// The event IDs of a room's main sequence, oldest first.
private enum MainEventsQuery: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// One event ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString {
        """
        SELECT er.event_id FROM timeline_sequence AS ts
        JOIN timeline_item AS ti ON ti.sequence_id = ts.sequence_id
        JOIN event_ref AS er ON er.event_nid = ti.event_nid
        WHERE ts.room_nid = (SELECT room_nid FROM room_ref WHERE room_id = ?1) AND ts.role = 1
        ORDER BY ti.order_key
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
