import FabricCore
import FabricJSON
import FabricProtocol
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

    /// The join rule a list row's glyph reads (DESIGN.md C34): a joined room's current state names it, and a joined room
    /// whose complete state holds none has none; an invitation, which has no current state yet, reads its stripped
    /// state's (`public`, `invite`), and one whose stripped state leaves the rule out is not known.
    @Test func joinRuleReadsCurrentStateOrTheInvitationsStrippedState() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = ["joined", "bare", "public-invite", "private-invite", "silent-invite"].map(RoomID.make)
        let own = #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#
        let rule = { (rule: String) in #"{"type":"m.room.join_rules","state_key":"","sender":"@bob:example.org","content":{"join_rule":"\#(rule)"}}"# }
        try await fixture.join(
            rooms[0], state: try SummaryState.room(rooms[0], extra: [try SummaryState.event("m.room.join_rules", "", #"{"join_rule":"restricted"}"#, in: rooms[0])]))
        try await fixture.join(rooms[1], state: try SummaryState.room(rooms[1]))
        try await fixture.invite(rooms[2], stripped: [own, rule("public")])
        try await fixture.invite(rooms[3], stripped: [own, rule("invite")])
        try await fixture.invite(rooms[4], stripped: [own])
        let facts = RoomFacts(account: SummaryFixture.me)

        // Act
        let rules = try await fixture.read { snapshot throws(StoreFailure) in
            var rules: [JoinRuleReading] = []
            for (index, room) in rooms.enumerated() {
                rules.append(index < 2 ? try facts.joinRule(of: room, in: snapshot) : try facts.strippedJoinRule(of: room, in: snapshot))
            }
            return rules
        }

        // Assert
        #expect(rules == [.rule("restricted"), .absent, .rule("public"), .rule("invite"), .notKnown])
    }

    /// An invitation's row names who sent it (DESIGN.md C34, "Sam Taylor invited you"): the display name the stripped
    /// state's member event gives the inviter, trimmed; their user ID when the stripped state holds no member event for
    /// them; nothing for a joined room.
    @Test func inviterNameIsTheStrippedMemberNameOrTheID() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = ["named-invite", "bare-invite", "joined"].map(RoomID.make)
        let own = #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite"}}"#
        let bob = #"{"type":"m.room.member","state_key":"@bob:example.org","sender":"@bob:example.org","content":{"membership":"join","displayname":" Bob Stone "}}"#
        try await fixture.invite(rooms[0], stripped: [own, bob])
        try await fixture.invite(rooms[1], stripped: [own])
        try await fixture.join(rooms[2], state: try SummaryState.room(rooms[2]))
        let facts = RoomFacts(account: SummaryFixture.me)

        // Act
        let names = try await fixture.read { snapshot throws(StoreFailure) in
            var names: [String?] = []
            for room in rooms {
                names.append(try facts.inviterName(of: room, in: snapshot))
            }
            return names
        }

        // Assert
        #expect(names == ["Bob Stone", "@bob:example.org", nil])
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

    /// Favourites follow `m.favourite`'s `order` (0 first), rooms without an order after those with one, and those by
    /// activity: orders 0.7, 0.2 and none, with the most recent activity on the 0.7 room, list as 0.2, 0.7, then the
    /// two unordered rooms newest first (`tags.md`, DC 10.5).
    @Test func favouritesFollowTagOrderThenActivity() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = ["late", "early", "newer", "older"].map(RoomID.make)
        for room in rooms {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.setTags(rooms[0], content: #"{"tags":{"m.favourite":{"order":0.7}}}"#)
        try await fixture.setTags(rooms[1], content: #"{"tags":{"m.favourite":{"order":0.2}}}"#)
        try await fixture.setTags(rooms[2], content: #"{"tags":{"m.favourite":{}}}"#)
        try await fixture.setTags(rooms[3], content: #"{"tags":{"m.favourite":{}}}"#)

        // Act
        for (index, room) in [rooms[3], rooms[1], rooms[2], rooms[0]].enumerated() {
            try await fixture.deliver([.message("fav\(index)", "hi", sender: SummaryFixture.bob)], in: room)
        }
        let rows = try await fixture.list()

        // Assert
        #expect(rows.map(\.room) == [rooms[1], rooms[0], rooms[2], rooms[3]])
        #expect(rows.allSatisfy { $0.section == .favourites })
    }

    /// Low priority follows `m.lowpriority`'s `order` the same way, the `m.lowpriority` order deciding even when the
    /// room also carries `m.server_notice` with another order.
    @Test func lowPriorityFollowsTagOrderThenActivity() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let rooms = ["late", "early", "newer", "older"].map(RoomID.make)
        for room in rooms {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.setTags(rooms[0], content: #"{"tags":{"m.lowpriority":{"order":0.7},"m.server_notice":{"order":0.1}}}"#)
        try await fixture.setTags(rooms[1], content: #"{"tags":{"m.lowpriority":{"order":0.2}}}"#)
        try await fixture.setTags(rooms[2], content: #"{"tags":{"m.lowpriority":{}}}"#)
        try await fixture.setTags(rooms[3], content: #"{"tags":{"m.lowpriority":{}}}"#)

        // Act
        for (index, room) in [rooms[3], rooms[1], rooms[2], rooms[0]].enumerated() {
            try await fixture.deliver([.message("low\(index)", "hi", sender: SummaryFixture.bob)], in: room)
        }
        let rows = try await fixture.list()

        // Assert
        #expect(rows.map(\.room) == [rooms[1], rooms[0], rooms[2], rooms[3]])
        #expect(rows.allSatisfy { $0.section == .lowPriority })
    }

    /// An `m.tag` change of an `order` alone moves the favourite in the same commit, which marks `roomListOrder` at
    /// the room.
    @Test func tagOrderChangeReordersInOneCommit() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let first = RoomID.make("first")
        let second = RoomID.make("second")
        for room in [first, second] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.setTags(first, content: #"{"tags":{"m.favourite":{"order":0.2}}}"#)
        try await fixture.setTags(second, content: #"{"tags":{"m.favourite":{"order":0.7}}}"#)
        let before = try await fixture.list().map(\.room)

        // Act
        let commit = try await fixture.writer.write(.commandImport(TraceID.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
            let nid = try txn.intern(second)
            try txn.execute(SummaryTestAccountData.upsert, Parameters(nid, "m.tag", Array(#"{"tags":{"m.favourite":{"order":0.1}}}"#.utf8)), effect: .bookkeeping)
            try txn.execute(SummaryTestTouch.meta, NoBindings(), effect: .changes([.accountData: [.room(second)]]))
        }.record
        let after = try await fixture.list().map(\.room)

        // Assert
        #expect(before == [first, second])
        #expect(after == [second, first])
        #expect(commit.changes.scopes(of: .roomListOrder).contains(.room(second)))
    }

    /// User tags (`u.*` and names without a namespace) index their rooms: a sync adds `u.work` and `personal` to one
    /// room and `u.work` to another, then removes `personal`; each commit's tag list (by display name) and per-tag
    /// rooms follow, and the names the spec says to ignore (`m.unknown`, `com.example.x`) never appear.
    @Test func userTagsIndexFollowsMTag() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let one = RoomID.make("one")
        let two = RoomID.make("two")
        for room in [one, two] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.deliver([.message("t1", "hi", sender: SummaryFixture.bob)], in: one)

        // Act
        try await fixture.setTags(one, content: #"{"tags":{"u.work":{},"personal":{},"m.unknown":{},"com.example.x":{}}}"#)
        try await fixture.setTags(two, content: #"{"tags":{"u.work":{}}}"#)
        let added = try await Self.userTags(in: fixture)
        try await fixture.setTags(one, content: #"{"tags":{"u.work":{}}}"#)
        let removed = try await Self.userTags(in: fixture)

        // Assert
        #expect(added.tags == ["personal", "work"])
        #expect(added.rooms == ["personal": [one], "work": [one, two]])
        #expect(removed.tags == ["work"])
        #expect(removed.rooms == ["work": [one, two]])
    }

    /// The rooms under a user tag follow that tag's `order`, not the list's sort order: a low-priority room ordered
    /// 0.1 under `u.work` comes before a favourite ordered 0.5; an order-only change moves it after; rows without an
    /// order follow by activity.
    @Test func userTagRoomsFollowTheTagOrder() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let favourite = RoomID.make("favourite")
        let low = RoomID.make("low")
        let plain = RoomID.make("plain")
        for room in [favourite, low, plain] {
            try await fixture.join(room, state: try SummaryState.room(room))
        }
        try await fixture.setTags(favourite, content: #"{"tags":{"m.favourite":{},"u.work":{"order":0.5}}}"#)
        try await fixture.setTags(low, content: #"{"tags":{"m.lowpriority":{},"u.work":{"order":0.1}}}"#)
        try await fixture.setTags(plain, content: #"{"tags":{"u.work":{}}}"#)

        // Act
        let first = try await Self.userTags(in: fixture).rooms["work"]
        try await fixture.setTags(low, content: #"{"tags":{"m.lowpriority":{},"u.work":{"order":0.9}}}"#)
        let moved = try await Self.userTags(in: fixture).rooms["work"]

        // Assert
        #expect(first == [low, favourite, plain])
        #expect(moved == [favourite, low, plain])
    }

    /// Two user tags whose names differ only in how an accent is encoded (precomposed `é` and `e` with a combining
    /// accent) are two tags in `m.tag`, so the room is indexed under each and each per-tag query finds it.
    @Test func userTagsWithCanonicallyEquivalentNamesStayDistinct() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("accents")
        try await fixture.join(room, state: try SummaryState.room(room))
        let precomposed = TagName(wireValue: "u.caf\u{E9}")
        let decomposed = TagName(wireValue: "u.cafe\u{301}")

        // Act
        try await fixture.setTags(room, content: #"{"tags":{"u.café":{"order":0.1},"u.café":{}}}"#)
        let found = try await fixture.read { snapshot throws(StoreFailure) in
            [
                try UserTagReads.tags(in: snapshot).count,
                try UserTagReads.rooms(tagged: precomposed, probe: 10, in: snapshot).count,
                try UserTagReads.rooms(tagged: decomposed, probe: 10, in: snapshot).count,
            ]
        }

        // Assert
        #expect(found == [2, 1, 1])
    }

    /// The account's user tags by display name and the rooms under each, in each tag's order.
    private static func userTags(in fixture: SummaryFixture) async throws -> UserTagIndex {
        try await fixture.read { snapshot throws(StoreFailure) in
            let tags = try UserTagReads.tags(in: snapshot)
            var rooms: [String: [RoomId]] = [:]
            for tag in tags {
                rooms[tag.displayName] = try UserTagReads.rooms(tagged: tag.name, probe: 50, in: snapshot).map(\.room)
            }
            return UserTagIndex(tags: tags.map(\.displayName), rooms: rooms)
        }
    }
}

/// The user tags a test read: display names in order, and the rooms under each.
private struct UserTagIndex: Sendable {
    /// The display names, in the read's order.
    let tags: [String]
    /// The rooms under each display name, in the tag's order.
    let rooms: [String: [RoomId]]
}
