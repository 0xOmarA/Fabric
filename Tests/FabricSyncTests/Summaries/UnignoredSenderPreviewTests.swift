import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Lifting an ignore finds the room-list preview again where the store holds no member event of the unignored user
/// (DC 9.9, 10.3; lazy loading sends members only for the timeline's senders): the `m.ignored_user_list` write marks
/// every room where that user has a message newer than the stored pointer, or any message when the room has no pointer,
/// so the incremental pointer equals a rebuild in the commit that wrote the list. The writes are the production apply
/// (`GlobalAccountData.write`, through `IgnoredSenderPreviewTests.setIgnoreList`) into a store with the production
/// projections; each read follows exactly one commit.
@Suite(.scratchDirectory)
struct UnignoredSenderPreviewTests {
    /// The sender the account ignores and then unignores; no member event of theirs is ever stored.
    static let ghost = UserID.make("@ghost:example.org")

    /// Ghost's message is the newest: ignoring Ghost moves the preview back to Bob's message, so after the ignore the
    /// pointer is no longer Ghost's event and Ghost holds no membership; lifting the ignore still brings Ghost's message
    /// back, equal to a rebuild.
    @Test func aSenderWithoutAMemberEventIsFoundAgainWhenTheIgnoreIsLifted() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("ghost-back")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))
        try await fixture.deliver([.message("b1", "from bob", sender: SummaryFixture.bob), .message("g1", "from ghost", sender: Self.ghost)], in: room)
        try await IgnoredSenderPreviewTests.setIgnoreList(in: fixture, content: IgnoredSenderPreviewTests.list([Self.ghost]))
        let ignored = try await fixture.summary(room)

        // Act
        try await IgnoredSenderPreviewTests.setIgnoreList(in: fixture, content: IgnoredSenderPreviewTests.list([]))
        let restored = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(ignored?.latest == .event(EventID.make("b1")))
        #expect(restored?.latest == .event(EventID.make("g1")))
        #expect(restored?.preview == .text(UserText("from ghost")))
        #expect(audit.isEmpty, "\(audit)")
    }

    /// Every message of the room is Ghost's: ignoring Ghost leaves the room with no preview at all, and lifting the
    /// ignore finds Ghost's newest message again although there is no pointer to compare it with.
    @Test func aRoomLeftWithoutAPreviewByTheIgnoreRegainsItWhenTheIgnoreIsLifted() async throws {
        // Arrange
        let fixture = try await SummaryFixture.make()
        let room = RoomID.make("ghost-only")
        try await fixture.join(room, state: try RoomEvents.baseRoom(in: room))
        try await fixture.deliver([.message("g1", "first from ghost", sender: Self.ghost), .message("g2", "second from ghost", sender: Self.ghost)], in: room)
        try await IgnoredSenderPreviewTests.setIgnoreList(in: fixture, content: IgnoredSenderPreviewTests.list([Self.ghost]))
        let ignored = try await fixture.summary(room)

        // Act
        try await IgnoredSenderPreviewTests.setIgnoreList(in: fixture, content: IgnoredSenderPreviewTests.list([]))
        let restored = try await fixture.summary(room)
        let audit = try await fixture.audit([room])

        // Assert
        #expect(ignored?.latest == LatestItemRecord.none)
        #expect(restored?.latest == .event(EventID.make("g2")))
        #expect(audit.isEmpty, "\(audit)")
    }
}
