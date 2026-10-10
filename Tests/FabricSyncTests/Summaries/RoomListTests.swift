import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The room list built by the summary and list-order projections (DC 10.1, 10.4, 10.5). Weaker oracle: the
/// expected rows follow the design's rules; the server-side counterpart of these scenarios is W6.1's sync
/// tests.
@Suite(.scratchDirectory)
struct RoomListTests {
    /// C88 unit variant: rooms with a custom join rule, a member event whose state key is not a user ID, a
    /// name event without content, no create event, and a room whose stored name event is damaged all keep
    /// their list rows; the damaged room shows a degraded row named by its ID and every other room its name.
    @Test func customJoinRuleInvalidMxidMissingContentNoCreateKeepList() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = ["custom", "ghost", "nocontent", "nocreate", "damaged"].map(RoomID.make)
        let nameless = try RoomEvents.decode(
            #"{"event_id":"$nocontent_name","type":"m.room.name","state_key":"","sender":"@alice:example.org","origin_server_ts":1}"#,
            in: rooms[2])

        // Act
        try await fixture.join(
            rooms[0],
            state: try SummaryState.room(
                rooms[0],
                extra: [
                    try SummaryState.event("m.room.join_rules", "", #"{"join_rule":"org.example.custom"}"#, in: rooms[0]),
                    try SummaryState.event("m.room.name", "", #"{"name":"Custom"}"#, in: rooms[0]),
                ]))
        try await fixture.join(
            rooms[1],
            state: try SummaryState.room(
                rooms[1], members: [TestMember("not-a-user", "join", name: "Ghost"), TestMember("@bob:example.org", "join", name: "Bob")]))
        try await fixture.join(
            rooms[2],
            state: try SummaryState.room(
                rooms[2], extra: [nameless, try SummaryState.event("m.room.canonical_alias", "", ##"{"alias":"#keep:example.org"}"##, in: rooms[2])]))
        try await fixture.state(
            rooms[3],
            try [
                SummaryState.member(TestMember("@me:example.org", "join"), in: rooms[3]),
                SummaryState.event("m.room.name", "", #"{"name":"No create"}"#, in: rooms[3]),
            ])
        try await fixture.join(rooms[4], state: try SummaryState.room(rooms[4], extra: [try SummaryState.event("m.room.name", "", #"{"name":"Damaged"}"#, in: rooms[4])]))
        try await fixture.damageState(rooms[4], type: "m.room.name")
        let rows = try await fixture.list()
        let names = try rows.map { try $0.displayName.decoded() }

        // Assert
        #expect(Set(rows.map(\.room)) == Set(rooms))
        #expect(names.contains(.named(UserText("Custom"))))
        #expect(names.contains(.heroes([UserText("Bob")], others: 0)))
        #expect(names.contains(.alias(try RoomAlias("#keep:example.org"))))
        #expect(names.contains(.named(UserText("No create"))))
        #expect(names.contains(.roomId(rooms[4])))
        #expect(rows.filter { $0.health == .degraded }.map(\.room) == [rooms[4]])
    }

    /// The activity key moves a room up only when a sync segment places a candidate in it: a page of older
    /// messages, a topic change and a reaction leave the order as it was (DC 10.4).
    @Test func activityOrderUnaffectedByTopicReactionAndPagination() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let first = RoomID.make("first")
        let second = RoomID.make("second")
        try await fixture.join(first, state: try SummaryState.room(first))
        try await fixture.join(second, state: try SummaryState.room(second))
        try await fixture.deliver([.message("s1", "older", sender: SummaryFixture.bob)], in: second)
        try await fixture.deliver([.message("f1", "newer", sender: SummaryFixture.bob)], in: first)

        // Act
        try await fixture.deliver([.message("s0", "paged", sender: SummaryFixture.bob)], in: second, origin: .pagination)
        try await fixture.deliver(
            [
                TestEvent("s2", type: "m.room.topic", sender: SummaryFixture.bob, stateKey: "", content: ["topic": "t"]),
                .reaction("s3", to: "s1", key: "👍", sender: SummaryFixture.bob),
            ], in: second)
        let unchanged = try await fixture.list().map(\.room)
        try await fixture.deliver([.message("s4", "newest", sender: SummaryFixture.bob)], in: second)
        let moved = try await fixture.list().map(\.room)

        // Assert
        #expect(unchanged == [first, second])
        #expect(moved == [second, first])
    }

    /// Invites, favourites, ordinary rooms, low priority and server notices take their sections in that
    /// order; a room with several tags takes the first; a direct room is flagged direct; a predecessor whose
    /// successor the user joined leaves the list.
    @Test func sectionsDirectnessAndUpgradesFollowTheListRules() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = ["favourite", "plain", "low", "notices", "invite", "dm", "old", "new"].map(RoomID.make)
        for room in rooms where room != rooms[4] && room != rooms[6] && room != rooms[7] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.join(
            rooms[6],
            state: try SummaryState.room(
                rooms[6], extra: [try SummaryState.event("m.room.tombstone", "", #"{"body":"moved","replacement_room":"\#(rooms[7].rawValue)"}"#, in: rooms[6])]))

        // Act
        try await fixture.setTags(rooms[0], content: #"{"tags":{"m.lowpriority":{},"m.favourite":{"order":0.5}}}"#)
        try await fixture.setTags(rooms[2], content: #"{"tags":{"m.server_notice":{},"m.lowpriority":{}}}"#)
        try await fixture.setTags(rooms[3], content: #"{"tags":{"m.server_notice":{}}}"#)
        try await fixture.invite(
            rooms[4], stripped: [#"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#])
        try await fixture.setDirect(rooms[5], user: SummaryFixture.bob)
        try await fixture.join(rooms[7], state: try SummaryState.room(rooms[7], predecessor: rooms[6]))
        let rows = try await fixture.list()
        let direct = try await fixture.summary(rooms[5])?.directness

        // Assert
        #expect(rows.map(\.section) == [.invites, .favourites, .rooms, .rooms, .rooms, .lowPriority, .serverNotices])
        #expect(rows.map(\.room).first == rooms[4])
        #expect(rows.map(\.room)[1] == rooms[0])
        #expect(Set(rows.map(\.room)[2...4]) == [rooms[1], rooms[5], rooms[7]])
        #expect(rows.map(\.room)[5...] == [rooms[2], rooms[3]])
        #expect(direct == .direct)
    }

    /// While `m.invite_permission_config` blocks invitations, a stored invite leaves the list; lifting the block
    /// brings it back, and a joined room stays listed throughout (DC 9.2, `invite_permission.md`).
    @Test func blockedInvitationsLeaveTheListAndReturnWhenAllowed() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let invite = RoomID.make("invite")
        let joined = RoomID.make("joined")
        try await fixture.join(joined, state: try SummaryState.room(joined))
        try await fixture.invite(
            invite, stripped: [#"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#])
        let before = try await fixture.list().map(\.room)

        // Act
        try await fixture.setGlobalAccountData("m.invite_permission_config", content: #"{"default_action":"block"}"#)
        let blocked = try await fixture.list().map(\.room)
        try await fixture.setGlobalAccountData("m.invite_permission_config", content: #"{}"#)
        let allowed = try await fixture.list().map(\.room)

        // Assert
        #expect(before == [invite, joined])
        #expect(blocked == [joined])
        #expect(allowed == [invite, joined])
    }
}
