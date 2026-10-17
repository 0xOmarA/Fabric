import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The own join of a server that sends neither `unsigned.prev_content` nor `unsigned.replaces_state` (the sweep's
/// `spec-minimum`, BB CR-W13-4), applied by the sync engine: DC still classifies it as the transition (DC 9.1), so the
/// own-join term of the read position covers the pre-join history its batch carries (DC 11.3) and no pre-join message
/// counts as unread.
@Suite(.scratchDirectory, .timeLimit(.minutes(1)))
struct OwnJoinWithoutUnsignedTests {
    /// The room is an invite; the next batch lists it under `join` with a legacy `state` block (the state at its
    /// timeline's start) that holds the own invite, and a limited timeline of two messages, the user's join without
    /// unsigned fields and one message: the join is the transition, and only the message after it counts.
    @Test func legacyStateBlockOwnInviteClassifiesTheBatchsJoin() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.invite(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(Self.legacyJoin(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))

        // Act
        try await local.sync { snapshot throws(StoreFailure) in try Self.unread(in: snapshot) != nil }
        let unread = try await local.read { snapshot throws(StoreFailure) in try Self.unread(in: snapshot) }

        // Assert
        #expect(unread == 1)
    }

    /// The room.
    private static let room = "!bare:example.org"
    /// The account's user.
    private static let me = LocalEngine.me.rawValue
    /// The inviter.
    private static let bob = "@bob:example.org"

    /// A first response that holds the room as an invite from Bob.
    private static func invite(nextBatch: String) -> [UInt8] {
        let own = #"{"type":"m.room.member","state_key":"\#(me)","sender":"\#(bob)","content":{"membership":"invite"}}"#
        let create = #"{"type":"m.room.create","state_key":"","sender":"\#(bob)","content":{"room_version":"11"}}"#
        return Array(#"{"next_batch":"\#(nextBatch)","rooms":{"invite":{"\#(room)":{"invite_state":{"events":[\#(own),\#(create)]}}}}}"#.utf8)
    }

    /// The room under `join`, legacy shape: `state` holds the room's state at the timeline's start with the own invite,
    /// the limited timeline two messages, the own join (no `unsigned`) and a message.
    private static func legacyJoin(nextBatch: String) -> [UInt8] {
        let invite = SyntheticSync.state("$bare-invite", type: "m.room.member", key: me, sender: bob, content: #"{"membership":"invite"}"#)
        let bobJoin = SyntheticSync.state("$bare-bob", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join"}"#)
        let state = (SyntheticSync.baseState(room: room, creator: bob, encrypted: false) + [bobJoin, invite]).joined(separator: ",")
        let join = SyntheticSync.state("$bare-join", type: "m.room.member", key: me, sender: me, content: #"{"membership":"join"}"#)
        let timeline = [
            SyntheticSync.message("$bare-0", sender: bob, body: "before 0"), SyntheticSync.message("$bare-1", sender: bob, body: "before 1"), join,
            SyntheticSync.message("$bare-2", sender: bob, body: "after"),
        ].joined(separator: ",")
        let room = #""\#(room)":{"state":{"events":[\#(state)]},"timeline":{"events":[\#(timeline)],"limited":true,"prev_batch":"p_bare"}}"#
        return Array(#"{"next_batch":"\#(nextBatch)","rooms":{"join":{\#(room)}}}"#.utf8)
    }

    /// The room's main unread count, `nil` before it is counted.
    private static func unread(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Int64? {
        try snapshot.query(MainUnreadQuery.ofRoom, room).first
    }
}

/// Reads a room's main-timeline unread count (`room_unread`, `thread` 2 is the main timeline).
private enum MainUnreadQuery: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT u.unread FROM room_unread AS u JOIN room_ref AS r ON r.room_nid = u.room_nid WHERE r.room_id = ?1 AND u.thread = 2"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
