import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The header's and search's picture of a conversation's person (`ConversationMenuReads.memberProfile`) is the one
/// picture rule of a person in a room (`RoomSummaryRead.memberAvatar`), so they show what the person's messages and the
/// sidebar show: for a sender the room's current members do not hold (an older page carried their member event), the
/// picture this Mac stored for display, where the current member event alone has nothing.
@Suite(.scratchDirectory)
struct ConversationPictureTests {
    /// An invited peer's picture is already present during creation, before the m.direct edit comes back.
    @Test(arguments: [false, true])
    func aBorrowedPictureDoesNotGiveAOneToOneConversationARoomIdentity(roomPhoto: Bool) async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("starting")
        let own = try UserId("@me:example.org")
        let bob = try UserId("@bob:example.org")
        var extra = [
            try SummaryState.event("m.room.join_rules", "", #"{"join_rule":"invite"}"#, in: room),
            try SummaryState.event(
                "m.room.member", bob.rawValue, #"{"membership":"invite","displayname":"Bob","avatar_url":"\#(Self.photo)"}"#, in: room),
        ]
        if roomPhoto {
            extra.append(try SummaryState.event("m.room.avatar", "", #"{"url":"\#(Self.photo)"}"#, in: room))
        }
        try await fixture.join(room, state: try SummaryState.room(room, extra: extra))
        let summary = try #require(try await fixture.summary(room))

        // Act
        let face = try await fixture.read { snapshot throws(StoreFailure) in
            try ConversationFaces.face(of: room, own: own, summary: summary, in: snapshot)
        }

        // Assert
        #expect(summary.avatar?.rawValue == Self.photo)
        #expect(face == (roomPhoto ? .room : .person(bob)))
    }

    /// Bob's member event came with an older page only: the header's and search's read gives his picture, the same as
    /// his messages' read.
    @Test func aSenderKnownOnlyFromAnOlderPageHasThePictureHisMessagesShow() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("older")
        let bob = try UserId("@bob:example.org")
        try await fixture.join(room, state: try SummaryState.room(room, members: [TestMember("@alice:example.org", "join", name: "Alice")]))
        try await SeenMemberNamesTests.see(Self.bobWithPhoto, of: bob.rawValue, in: room, fixture: fixture)

        // Act
        let read = try await fixture.read { snapshot throws(StoreFailure) in
            (
                header: try ConversationMenuReads.memberProfile(of: bob, in: room, in: snapshot).avatar,
                messages: try RoomSummaryRead.memberAvatar(of: bob, in: room, snapshot: snapshot)
            )
        }

        // Assert
        #expect(read.messages?.rawValue == Self.photo)
        #expect(read.header == read.messages, "the header and search read \(String(describing: read.header))")
    }

    /// Bob's picture.
    static let photo = "mxc:" + "//example.org/bob"
    /// Bob's member event as an older page carried it.
    static let bobWithPhoto = #"{"membership":"join","displayname":"Bob Builder","avatar_url":"\#(photo)"}"#
}
