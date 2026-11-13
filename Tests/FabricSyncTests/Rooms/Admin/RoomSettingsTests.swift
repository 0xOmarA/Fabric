import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The settings readers of the room and account settings surfaces (DC 9.9, 13) over a real store: invite
/// permission, recent emoji, image packs, guest access and server ACLs, and the glob matching they share.
@Suite(.scratchDirectory)
struct RoomSettingsTests {
    /// A state event of a room with a unique ID.
    private static func state(_ type: String, _ content: String, key: String = "", id: String, in room: RoomId) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state(type, key, content, id: id, in: room)
    }

    /// A pack's content with one image per shortcode.
    private static func pack(_ name: String, _ shortcodes: [String], usage: String? = nil) -> String {
        let images = shortcodes.map { #""\#($0)":{"url":"mxc://example.org/\#($0)","body":"\#($0) body"}"# }.joined(separator: ",")
        let declared = usage.map { #","usage":["\#($0)"]"# } ?? ""
        return #"{"pack":{"display_name":"\#(name)"\#(declared)},"images":{\#(images)}}"#
    }

    /// Patterns follow the Matrix glob: `*` for any run, `?` for one character, ASCII case ignored, nothing else
    /// special, and a hostile pattern finishes at once.
    @Test func globPatternsMatchAsTheAppendixSays() {
        // Arrange
        let cases: [GlobCase] = [
            GlobCase("*.example.org", "chat.example.org", true), GlobCase("*.example.org", "example.org", false),
            GlobCase("chat.example.org", "CHAT.example.ORG", true), GlobCase("c?at.example.org", "chat.example.org", true),
            GlobCase("c?at.example.org", "cat.example.org", false), GlobCase("*", "", true), GlobCase("", "", true), GlobCase("", "a", false),
            GlobCase("a*b*c", "aXXbYYc", true), GlobCase("a*b*c", "aXXbYY", false), GlobCase("**x", "yx", true), GlobCase("a.b", "aXb", false),
        ]

        // Act
        let results = cases.map { GlobPattern.matches($0.pattern, $0.text) }
        let hostile = GlobPattern.matches(String(repeating: "*a", count: 40) + "*b", String(repeating: "a", count: 2_000))

        // Assert
        #expect(results == cases.map(\.expected))
        #expect(!hostile)
    }

    /// `?` takes one character of a non-ASCII name, whatever its length in UTF-8 and whether it is composed or
    /// decomposed, so an ACL or ban rule written with `?` matches the names it names and no others.
    @Test func globQuestionMarkMatchesOneCharacterOfANonASCIIName() {
        // Arrange
        let cases: [GlobCase] = [
            GlobCase("?.example.org", "ü.example.org", true), GlobCase("@?ser:example.org", "@üser:example.org", true),
            GlobCase("caf?", "caf\u{E9}", true), GlobCase("caf?", "cafe\u{301}", true), GlobCase("?", "👍🏽", true),
            GlobCase("??", "ü", false), GlobCase("?", "ab", false), GlobCase("*.пример.рф", "ЧАТ.пример.рф", true),
            GlobCase("??.example.org", "ü.example.org", false),
        ]

        // Act
        let results = cases.map { GlobPattern.matches($0.pattern, $0.text) }

        // Assert
        #expect(results == cases.map(\.expected))
    }

    /// The ACL judges the name without its port: IP literals only when allowed, a denied name never, an allowed name
    /// only when nothing denies it, everything else not at all.
    @Test func serverAclJudgesDenyBeforeAllowAndIpLiteralsByTheirFlag() throws {
        // Arrange
        let acl = ServerACLDisplay(
            allow: ["*.example.org", "good.net", "*"], deny: ["bad.example.org"], allowsIPLiterals: false)
        let strict = ServerACLDisplay(allow: ["*.example.org", "good.net"], deny: ["bad.example.org"], allowsIPLiterals: true)
        let names = ["chat.example.org", "bad.example.org", "bad.example.org:8448", "good.net", "evil.net", "203.0.113.9", "203.0.113.9:8448", "[2001:db8::1]:8448"]

        // Act
        let judged = try names.map { acl.permits(try ServerName($0)) }
        let judgedStrict = try names.map { strict.permits(try ServerName($0)) }

        // Assert
        #expect(judged == [true, false, false, true, true, false, false, false])
        #expect(judgedStrict == [true, false, false, true, false, false, false, false])
    }

    /// A room's ACL is read from its state: lists, the literal flag, and nothing for a room without one.
    @Test func roomServerAclIsReadFromState() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        let acl = try Self.state(
            "m.room.server_acl", #"{"allow":["*.example.org"],"deny":["bad.example.org"],"allow_ip_literals":false}"#, id: "$acl", in: AdminHarness.room)
        try await harness.join(AdminHarness.room, extra: [acl])
        try await harness.join(AdminHarness.other)

        // Act
        let read = try await harness.read { snapshot throws(StoreFailure) in try ServerACLDisplay.read(of: AdminHarness.room, in: snapshot) }
        let none = try await harness.read { snapshot throws(StoreFailure) in try ServerACLDisplay.read(of: AdminHarness.other, in: snapshot) }

        // Assert
        #expect(read == .known(ServerACLDisplay(allow: ["*.example.org"], deny: ["bad.example.org"], allowsIPLiterals: false)))
        #expect(none == .confirmedAbsent)
    }

    /// The invite setting is allow-all without the document or without an action, block-all for `block`, and an
    /// unknown action is shown as it was written.
    @Test func invitePermissionReadsAllowBlockAndUnknown() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        let absent = try await harness.read { snapshot throws(StoreFailure) in try InvitePermissionSetting.read(in: snapshot) }
        try await harness.setGlobalAccountData(type: "m.invite_permission_config", content: #"{"default_action":"block"}"#)
        let blocked = try await harness.read { snapshot throws(StoreFailure) in try InvitePermissionSetting.read(in: snapshot) }
        try await harness.setGlobalAccountData(type: "m.invite_permission_config", content: #"{"default_action":"quarantine"}"#)
        let unknown = try await harness.read { snapshot throws(StoreFailure) in try InvitePermissionSetting.read(in: snapshot) }

        // Act
        try await harness.setGlobalAccountData(type: "m.invite_permission_config", content: "{}")
        let allowed = try await harness.read { snapshot throws(StoreFailure) in try InvitePermissionSetting.read(in: snapshot) }

        // Assert
        #expect(absent == .allowAll)
        #expect(blocked == .blockAll)
        #expect(unknown == .unrecognised("quarantine"))
        #expect(allowed == .allowAll)
    }

    /// The recent-emoji orders: last used first as the document lists them, and most used first with ties kept in
    /// recency order; an entry with a total of 0 conforms to the schema (a non-negative number below 2^53), so it is
    /// shown, last among the most used, while a negative total is hidden.
    @Test func recentEmojiOrdersByRecencyAndByCountKeepingAZeroTotal() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        try await harness.setGlobalAccountData(
            type: "m.recent_emoji",
            content: #"{"recent_emoji":[{"emoji":"🙂","total":2},{"emoji":"🚀","total":0},{"emoji":"🎉","total":9},{"emoji":"👍","total":2},{"emoji":"💥","total":-3}]}"#)

        // Act
        let order = try await harness.read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot) }
        let empty = try await SettingsStoreHarness.make().read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot) }

        // Assert
        #expect(order.recent == ["🙂", "🚀", "🎉", "👍"])
        #expect(order.frequent == ["🎉", "🙂", "👍", "🚀"])
        #expect(empty == RecentEmojiOrder(RecentEmojiContent(recentEmoji: [])))
    }

    /// The picker hides exactly the elements the merge drops as not conforming to the schema (not an object, an emoji
    /// that is not a string, no total, a negative total, a total of 2^53 or more), one by one: such an element never
    /// empties the list, and the entries around it keep their places. Totals written as `1.5`, `19.0` and `1e2` conform
    /// (the schema's `total` is a number), and the frequency order places them by value.
    @Test func recentEmojiOrderSkipsEachNonConformingElementAndKeepsTheRest() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        try await harness.setGlobalAccountData(
            type: "m.recent_emoji",
            content: #"""
                {"recent_emoji":[{"emoji":"🙂","total":1},"junk",{"emoji":7,"total":1},{"emoji":"🚀"},{"emoji":"🌈","total":1.5},\#
                {"emoji":"🔥","total":9007199254740992},{"emoji":"🦄","total":9007199254740991},{"emoji":"🎉","total":0},{"emoji":"🍕","total":19.0},\#
                {"emoji":"🍩","total":1e2},{"emoji":"💥","total":-3}]}
                """#)

        // Act
        let order = try await harness.read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot) }

        // Assert
        #expect(order.recent == ["🙂", "🌈", "🦄", "🎉", "🍕", "🍩"])
        #expect(order.frequent == ["🦄", "🍩", "🍕", "🌈", "🙂", "🎉"])
    }

    /// Image packs are offered in the specified priority: the globally enabled ones first (in the document's order),
    /// then the room's own, then its canonical space's (each room's packs in state-key order); a pack reachable twice
    /// appears once, under the first route.
    @Test func imagePacksComeInSpecifiedPriorityWithoutDuplicates() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        let space = try RoomId("!space:example.org")
        let party = try RoomId("!party:example.org")
        try await harness.join(
            AdminHarness.room,
            extra: [
                try Self.state("m.room.image_pack", Self.pack("Cats", ["cat_wave", "Cat-Sit"]), key: "cats", id: "$cats", in: AdminHarness.room),
                try Self.state("m.room.image_pack", Self.pack("Dogs", ["dog"], usage: "sticker"), key: "dogs", id: "$dogs", in: AdminHarness.room),
                try Self.state("m.space.parent", #"{"via":["example.org"],"canonical":true}"#, key: space.rawValue, id: "$parent", in: AdminHarness.room),
            ])
        try await harness.join(party, extra: [try Self.state("m.room.image_pack", Self.pack("Party Time", ["confetti"]), key: "party", id: "$party", in: party)])
        try await harness.join(
            space,
            extra: [
                try Self.state("m.room.image_pack", Self.pack("Space", ["rocket"]), key: "space", id: "$space", in: space),
                try Self.state("m.room.image_pack", Self.pack("Space Cats", ["cat_wave"]), key: "cats", id: "$spacecats", in: space),
            ])
        try await harness.setGlobalAccountData(
            type: "m.image_pack.rooms",
            content: #"{"rooms":{"!party:example.org":{"party":{}},"!admin:example.org":{"cats":{}},"!gone:example.org":{"x":{}}}}"#)

        // Act
        let set = try await harness.read { snapshot throws(StoreFailure) in
            try ImagePacks.available(in: AdminHarness.room, in: snapshot)
        }
        let packs = set.packs

        // Assert
        #expect(
            packs.map { [$0.id.room.rawValue, $0.id.stateKey] } == [
                ["!party:example.org", "party"], ["!admin:example.org", "cats"], ["!admin:example.org", "dogs"],
                ["!space:example.org", "cats"], ["!space:example.org", "space"],
            ])
        #expect(packs.map(\.source) == [.enabledGlobally, .enabledGlobally, .thisRoom, .space(space), .space(space)])
        #expect(packs.map(\.name) == ["Party Time", "Cats", "Dogs", "Space Cats", "Space"].map { ImagePackName.declared(UserText($0)) })
        #expect(packs[1].images.map(\.shortcode).sorted() == ["Cat-Sit", "cat_wave"])
        #expect(packs[2].offers(.sticker))
        #expect(!packs[2].offers(.emoticon))
        #expect(packs[0].offers(.emoticon) && packs[0].offers(.sticker))
        #expect(set.incompleteRooms == [try RoomId("!gone:example.org")])
    }

    /// Guests may join only with `can_join`: no event, `forbidden`, an unknown value and a room the store does not
    /// know are each told apart, and only `can_join` lets them in.
    @Test func guestAccessReadsEachValueAndDefaultsToForbidden() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        let open = try RoomId("!open:example.org")
        let closed = try RoomId("!closed:example.org")
        let odd = try RoomId("!odd:example.org")
        let bare = try RoomId("!bare:example.org")
        try await harness.join(open, extra: [try Self.state("m.room.guest_access", #"{"guest_access":"can_join"}"#, id: "$g1", in: open)])
        try await harness.join(closed, extra: [try Self.state("m.room.guest_access", #"{"guest_access":"forbidden"}"#, id: "$g2", in: closed)])
        try await harness.join(odd, extra: [try Self.state("m.room.guest_access", #"{"guest_access":"maybe"}"#, id: "$g3", in: odd)])
        try await harness.join(bare)

        // Act
        let unknown = try RoomId("!unknown:example.org")
        let read = try await harness.read { snapshot throws(StoreFailure) in
            var answers: [Knowledge<RoomGuestAccess>] = []
            for room in [open, closed, odd, bare, unknown] {
                answers.append(try RoomGuestAccess.read(of: room, in: snapshot))
            }
            return answers
        }

        // Assert
        #expect(read == [.known(.canJoin), .known(.forbidden), .known(.unrecognised("maybe")), .known(.forbidden), .unknown(.notYetLoaded)])
    }

    /// A room loaded with only the skeleton's types cannot say that guest access or image packs are unset: guest
    /// access is unknown and the room is named as incomplete for packs, while a summary type such as the server ACL
    /// is confirmed absent; once the full state arrives the answers are definite.
    @Test func skeletonCoverageMakesGuestAccessAndPacksUnknownUntilFullState() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        let room = AdminHarness.room
        let guest = try Self.state("m.room.guest_access", #"{"guest_access":"can_join"}"#, id: "$guest", in: room)
        try await harness.joinSkeleton(room)

        // Act
        let early = try await harness.read { snapshot throws(StoreFailure) in
            SkeletonAnswers(
                guests: try RoomGuestAccess.read(of: room, in: snapshot), acl: try ServerACLDisplay.read(of: room, in: snapshot),
                incomplete: try ImagePacks.available(in: room, in: snapshot).incompleteRooms)
        }
        try await harness.join(room, extra: [guest])
        let late = try await harness.read { snapshot throws(StoreFailure) in
            SkeletonAnswers(
                guests: try RoomGuestAccess.read(of: room, in: snapshot), acl: try ServerACLDisplay.read(of: room, in: snapshot),
                incomplete: try ImagePacks.available(in: room, in: snapshot).incompleteRooms)
        }

        // Assert
        #expect(early.guests == .unknown(.partialData))
        #expect(early.acl == .confirmedAbsent)
        #expect(early.incomplete == [room])
        #expect(late.guests == .known(.canJoin))
        #expect(late.incomplete.isEmpty)
    }

    /// Setting guest access writes the settings word under `m.room.guest_access` with the empty state key, and a
    /// value this build does not know is written back as it was read.
    @Test func guestAccessCommandWritesTheWordOfTheSetting() throws {
        // Arrange
        let settings: [RoomGuestAccess] = [.canJoin, .forbidden, .unrecognised("maybe")]

        // Act
        let commands = try settings.map { try $0.command(in: AdminHarness.room) }

        // Assert
        #expect(commands.map(\.eventType.rawValue) == ["m.room.guest_access", "m.room.guest_access", "m.room.guest_access"])
        #expect(commands.map(\.stateKey.rawValue) == ["", "", ""])
        #expect(
            commands.map(\.content) == ["can_join", "forbidden", "maybe"].map { JSONObject(members: [JSONObject.Member(key: "guest_access", value: .string($0))]) })
        #expect(commands.map(\.room) == [AdminHarness.room, AdminHarness.room, AdminHarness.room])
    }

    /// Rooms both users are joined to are listed from the store; a room where the other user left is not.
    @Test func localMutualRoomsAreThoseBothUsersAreJoinedTo() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        let shared = try RoomId("!shared:example.org")
        let left = try RoomId("!left:example.org")
        try await harness.join(shared)
        try await harness.join(
            left, extra: [try Self.state("m.room.member", #"{"membership":"leave"}"#, key: UnreadFixture.alice.rawValue, id: "$alice-left", in: left)])

        // Act
        let rooms = try await harness.read { snapshot throws(StoreFailure) in
            try MutualRooms.local(with: UnreadFixture.alice, as: AdminHarness.me, in: snapshot)
        }
        let nobody = try UserId("@stranger:example.org")
        let stranger = try await harness.read { snapshot throws(StoreFailure) in
            try MutualRooms.local(with: nobody, as: AdminHarness.me, in: snapshot)
        }

        // Assert
        #expect(rooms == [shared])
        #expect(stranger.isEmpty)
    }

    /// The merged list puts rooms both sources know first, then the local-only ones, then the server-only ones, and
    /// lists a room once however often a source names it.
    @Test func mergedMutualRoomsOrderBothThenLocalThenServer() throws {
        // Arrange
        let a = try RoomId("!a:example.org")
        let b = try RoomId("!b:example.org")
        let c = try RoomId("!c:example.org")
        let d = try RoomId("!d:example.org")

        // Act
        let merged = MutualRooms.merged(local: [a, b, a, c], server: [d, c, d])

        // Assert
        #expect(merged == [MutualRoom(room: c, source: .both), MutualRoom(room: a, source: .local), MutualRoom(room: b, source: .local), MutualRoom(room: d, source: .server)])
    }

    /// Joining by alias joins nothing when the store shows the user joined, and otherwise routes the join through the
    /// alias's server and the servers that answered, each once and at most three.
    @Test func aliasJoinPlansNothingForAJoinedRoomAndAThreeServerRouteOtherwise() async throws {
        // Arrange
        let harness = try await SettingsStoreHarness.make()
        try await harness.join(AdminHarness.room)
        let alias = try RoomAlias("#plans:example.org")
        let servers = try ["example.org", "one.net", "two.net", "three.net"].map { try ServerName($0) }
        let joined = ResolvedAlias(room: AdminHarness.room, servers: servers)
        let unjoined = ResolvedAlias(room: AdminHarness.other, servers: servers)

        // Act
        let already = try await harness.read { snapshot throws(StoreFailure) in try AliasJoin.plan(joined, from: alias, in: snapshot) }
        let plan = try await harness.read { snapshot throws(StoreFailure) in try AliasJoin.plan(unjoined, from: alias, in: snapshot) }

        // Assert
        #expect(already == .alreadyJoined(AdminHarness.room))
        #expect(plan == .join(MembershipCommand(room: AdminHarness.other, action: .join(via: Array(servers.prefix(3))))))
    }

    /// Joining the successor of a tombstoned room routes through the server of the user who sent the tombstone and
    /// asks the migration of the old room's settings.
    @Test func successorJoinRoutesThroughTheTombstoneSendersServer() throws {
        // Arrange
        let sender = try UserId("@admin:old.example.net")

        // Act
        let commands = SuccessorJoinCommands(predecessor: AdminHarness.room, successor: AdminHarness.other, tombstoneSender: sender)

        // Assert
        #expect(commands.join == MembershipCommand(room: AdminHarness.other, action: .join(via: [try ServerName("old.example.net")])))
        #expect(commands.migration == MigrateRoomSettingsCommand(predecessor: AdminHarness.room, successor: AdminHarness.other))
    }
}

/// One glob matching case.
private struct GlobCase {
    /// The pattern.
    let pattern: String
    /// The text.
    let text: String
    /// Whether the pattern matches it.
    let expected: Bool

    /// A case from its parts.
    init(_ pattern: String, _ text: String, _ expected: Bool) {
        self.pattern = pattern
        self.text = text
        self.expected = expected
    }
}

/// What the settings readers said of one room.
private struct SkeletonAnswers: Sendable {
    /// Guest access.
    let guests: Knowledge<RoomGuestAccess>
    /// The server ACL.
    let acl: Knowledge<ServerACLDisplay>
    /// The rooms whose packs may be missing.
    let incomplete: [RoomId]
}
