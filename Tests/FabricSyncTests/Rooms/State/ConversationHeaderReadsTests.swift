import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// What the conversation header reads of a room (DESIGN.md 3.7.2, C35): the facepile's count is the server's
/// `m.joined_member_count` while the member list is partial and the members counted once it is complete; the first
/// joined members' names and pictures come from their member events; the members asking to join are counted.
@Suite(.scratchDirectory)
struct ConversationHeaderReadsTests {
    /// A new notification count, even alongside the previous summary, must not
    /// cause a membership refresh of every displayed notification in the room.
    @Test func omittedOrRepeatedHintsDoNotInvalidateTheRoom() async throws {
        let store = try await RoomStateHarness.make()
        try await store.apply(try RoomEvents.join(Self.lazy(try RoomEvents.baseRoom())))
        let room = RoomEvents.room
        let summary = RoomSummaryHints(heroes: .present([RoomStateHarness.account]), joinedMemberCount: .present(12), invitedMemberCount: .present(0))
        func update(_ fields: RoomSummaryHints, count: Int64) async throws -> DirtySet {
            let unread = UnreadNotificationCounts(highlightCount: .present(0), notificationCount: .present(count))
            let hints = ServerRoomHints(summary: fields, unread: unread, threadUnread: .absent)
            return try await store.writer.write(.commandImport(.random()), context: SchemaFixture.context) { txn throws(StoreFailure) in
                try ServerHintWrites.write(hints, room: room, in: &txn)
            }.record.changes
        }

        let first = try await update(summary, count: 1)
        let same = try await update(summary, count: 1)
        let omitted = try await update(.none, count: 1)
        let mixed = try await update(summary, count: 2)
        let changed = try await update(.none, count: 0)
        let cleared = try await update(RoomSummaryHints(heroes: .present([]), joinedMemberCount: .absent, invitedMemberCount: .absent), count: 0)
        let header = try await Self.header(in: store)

        #expect(first.scopes(of: .membership).contains(.room(room)))
        #expect(first.scopes(of: .unreadHints) == [.room(room)])
        #expect(same.scopes(of: .membership).isEmpty)
        #expect(same.scopes(of: .unreadHints).isEmpty)
        #expect(omitted.scopes(of: .membership).isEmpty)
        #expect(omitted.scopes(of: .unreadHints).isEmpty)
        #expect(mixed.scopes(of: .membership).isEmpty)
        #expect(mixed.scopes(of: .unreadHints) == [.room(room)])
        #expect(changed.scopes(of: .membership).isEmpty)
        #expect(changed.scopes(of: .unreadHints) == [.room(room)])
        #expect(cleared.scopes(of: .membership).contains(.room(room)))
        #expect(cleared.scopes(of: .unreadHints).isEmpty)
        #expect(header.joinedCount == 12)
    }

    /// A lazily loaded room whose summary counts 120 joined members while two member events are stored counts 120;
    /// the same hint over a complete member list counts the two members the list holds.
    @Test func facepileCountIsTheServersWhileTheMemberListIsPartial() async throws {
        let partial = try await RoomStateHarness.make()
        try await partial.apply(try RoomEvents.join(Self.lazy(try RoomEvents.baseRoom())))
        try await Self.hint(joined: 120, in: partial)
        let complete = try await RoomStateHarness.make()
        try await complete.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        try await Self.hint(joined: 120, in: complete)

        let partialHeader = try await Self.header(in: partial)
        let completeHeader = try await Self.header(in: complete)

        #expect(partialHeader.joinedMembers.count == 2)
        #expect(partialHeader.joinedCount == 120)
        #expect(completeHeader.joinedMembers.count == 2)
        #expect(completeHeader.joinedCount == 2)
    }

    /// The first joined members carry the display name and the `mxc:` picture their member events state (an empty name
    /// or a picture that is no `mxc:` URI reads as none), and each member whose membership is `knock` counts as asking
    /// to join while an invited one does not.
    @Test func headerReadsTheMembersNamesPicturesAndRequests() async throws {
        let harness = try await RoomStateHarness.make()
        let events = try [
            RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create"),
            RoomEvents.state("m.room.member", "@alice:example.org", Self.aliceMember, id: "$alice"),
            RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"join","displayname":"Me"}"#, id: "$me", sender: "@me:example.org"),
            RoomEvents.state("m.room.member", "@bob:example.org", Self.bobMember, id: "$bob", sender: "@bob:example.org"),
            RoomEvents.state("m.room.member", "@kim:example.org", #"{"membership":"knock"}"#, id: "$kim", sender: "@kim:example.org"),
            RoomEvents.state("m.room.member", "@kai:example.org", #"{"membership":"knock"}"#, id: "$kai", sender: "@kai:example.org"),
            RoomEvents.state("m.room.member", "@lee:example.org", #"{"membership":"invite"}"#, id: "$lee"),
        ]
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(events)))

        let header = try await Self.header(in: harness)

        let alice = try UserId("@alice:example.org")
        let bob = try UserId("@bob:example.org")
        #expect(header.profile(of: alice) == StoredHeaderMember(user: alice, name: "Alice", avatar: try MxcUri(Self.alicePicture)))
        #expect(header.profile(of: bob) == StoredHeaderMember(user: bob, name: nil, avatar: nil))
        #expect(header.profile(of: RoomStateHarness.account).name == "Me")
        #expect(header.profiles.map(\.user) == Array(header.joinedMembers.prefix(StoredHeaderFacts.profiled)))
        #expect(header.asked == 2)
    }

    @Test func aGroupHeaderKeepsTheFullCountAndOnlyTheFacesItCanUse() async throws {
        let harness = try await RoomStateHarness.make()
        let members = try (0..<36).map { number in
            let user = "@member\(number):example.org"
            return try RoomEvents.state("m.room.member", user, #"{"membership":"join"}"#, id: "$member\(number)", sender: user)
        }
        let events = try RoomEvents.baseRoom() + members
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(events)))
        let header = try await Self.header(in: harness)
        let indexed = try await harness.read { snapshot throws(StoreFailure) in
            try RoomFacts(account: RoomStateHarness.account).members(of: RoomEvents.room, in: snapshot).members.filter { $0.membership == .join }.map(\.user)
        }
        #expect(header.joinedCount == indexed.count)
        #expect(header.joinedMembers == Array(indexed.prefix(StoredHeaderFacts.profiled)))
        #expect(header.soleOther == nil)
        let placing = try await harness.read { snapshot throws(StoreFailure) in
            try ConversationMenuReads.callPlacing(by: RoomStateHarness.account, in: RoomEvents.room, in: snapshot)
        }
        #expect(placing == .refused(.notTwoMembers))
    }

    /// While the member list is partly loaded, the header's one-to-one person follows the server's joined count, as the
    /// details' form does: a direct group whose store holds the user and Alice while the server counts three has no
    /// such person; a conversation whose store holds no member event of Bob's while the server counts two and names Bob
    /// is Bob's (the base room without its second event, Alice's member event); and a one-to-one conversation the user
    /// left, whose stored count is still the two from when they were in it (a left room's section carries no summary),
    /// is still Alice's.
    @Test func soleOtherPersonFollowsTheServersCountWhileTheMemberListIsPartial() async throws {
        let trio = try await RoomStateHarness.make()
        try await trio.apply(try RoomEvents.join(Self.lazy(try RoomEvents.baseRoom())))
        try await Self.hint(joined: 3, in: trio)
        let bob = try UserId("@bob:example.org")
        let unstored = try await RoomStateHarness.make()
        let withoutAlice = try RoomEvents.baseRoom().enumerated().filter { $0.offset != 1 }.map(\.element)
        try await unstored.apply(try RoomEvents.join(Self.lazy(withoutAlice)))
        try await Self.hint(joined: 2, heroes: [bob], in: unstored)
        let held = try await RoomStateHarness.make()
        try await held.apply(try RoomEvents.join(Self.lazy(try RoomEvents.baseRoom())))
        try await Self.hint(joined: 2, in: held)
        let leave = try RoomEvents.state("m.room.member", "@me:example.org", #"{"membership":"leave"}"#, id: "$me-leave", sender: "@me:example.org")
        try await held.apply(try RoomEvents.delta(.leave, RoomEvents.after([leave])))

        let trioPerson = try await Self.header(in: trio).soleOther
        let unstoredPerson = try await Self.header(in: unstored).soleOther
        let heldPerson = try await Self.header(in: held).soleOther
        let heldProfile = try await Self.header(in: held).profile(of: try UserId("@alice:example.org"))

        #expect(trioPerson == nil)
        #expect(unstoredPerson == bob)
        #expect(heldPerson == (try UserId("@alice:example.org")))
        #expect(heldProfile.name == "Alice")
    }

    static let alicePicture = "mxc://example.org/alice"
    /// Alice's member event: joined, named, with her picture.
    static let aliceMember = #"{"membership":"join","displayname":"Alice","avatar_url":"\#(alicePicture)"}"#
    /// Bob's member event: joined with an empty name and a picture that is a web address, not an `mxc:` URI.
    static let bobMember = #"{"membership":"join","displayname":"","avatar_url":"https://example.org/b.png"}"#

    /// `state_after` as a complete snapshot of every type whose members were lazily loaded.
    private static func lazy(_ events: [Decoded<TimelineEvent>]) -> RoomStateUpdate {
        .after(StateBlock(events: events), scope: .complete(types: StateTypeSelection(types: .all, members: .lazy)))
    }

    /// Stores the room summary's `m.joined_member_count` of `joined`, as the sync engine's room ingest does.
    private static func hint(joined: Int64, heroes: [UserId]? = nil, in harness: RoomStateHarness) async throws {
        let hints = ServerRoomHints(
            summary: RoomSummaryHints(heroes: heroes.map { .present($0) } ?? .absent, joinedMemberCount: .present(joined), invitedMemberCount: .present(0)),
            unread: .none, threadUnread: .absent)
        try await harness.write { txn throws(StoreFailure) in
            try ServerHintWrites.write(hints, room: RoomEvents.room, in: &txn)
        }
    }

    /// The header's facts of the harness's room for its account.
    private static func header(in harness: RoomStateHarness) async throws -> StoredHeaderFacts {
        try await harness.read { snapshot throws(StoreFailure) in
            try ConversationMenuReads.header(of: RoomEvents.room, for: RoomStateHarness.account, in: snapshot)
        }
    }
}
