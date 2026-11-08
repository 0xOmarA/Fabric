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
    /// A lazily loaded room whose summary counts 120 joined members while two member events are stored counts 120;
    /// the same hint over a complete member list counts the two members the list holds.
    @Test func facepileCountIsTheServersWhileTheMemberListIsPartial() async throws {
        // Arrange
        let partial = try await RoomStateHarness.make()
        try await partial.apply(try RoomEvents.join(Self.lazy(try RoomEvents.baseRoom())))
        try await Self.hint(joined: 120, in: partial)
        let complete = try await RoomStateHarness.make()
        try await complete.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())))
        try await Self.hint(joined: 120, in: complete)

        // Act
        let partialHeader = try await Self.header(in: partial)
        let completeHeader = try await Self.header(in: complete)

        // Assert
        #expect(partialHeader.joinedMembers.count == 2)
        #expect(partialHeader.joinedCount == 120)
        #expect(completeHeader.joinedMembers.count == 2)
        #expect(completeHeader.joinedCount == 2)
    }

    /// The first joined members carry the display name and the `mxc:` picture their member events state (an empty name
    /// or a picture that is no `mxc:` URI reads as none), and each member whose membership is `knock` counts as asking
    /// to join while an invited one does not.
    @Test func headerReadsTheMembersNamesPicturesAndRequests() async throws {
        // Arrange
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

        // Act
        let header = try await Self.header(in: harness)

        // Assert
        let alice = try UserId("@alice:example.org")
        let bob = try UserId("@bob:example.org")
        #expect(header.profile(of: alice) == StoredHeaderMember(user: alice, name: "Alice", avatar: try MxcUri(Self.alicePicture)))
        #expect(header.profile(of: bob) == StoredHeaderMember(user: bob, name: nil, avatar: nil))
        #expect(header.profile(of: RoomStateHarness.account).name == "Me")
        #expect(header.profiles.map(\.user) == Array(header.joinedMembers.prefix(StoredHeaderFacts.profiled)))
        #expect(header.asked == 2)
    }

    /// Alice's picture.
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
    private static func hint(joined: Int64, in harness: RoomStateHarness) async throws {
        let hints = ServerRoomHints(
            summary: RoomSummaryHints(heroes: .absent, joinedMemberCount: .present(joined), invitedMemberCount: .present(0)), unread: .none,
            threadUnread: .absent)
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
