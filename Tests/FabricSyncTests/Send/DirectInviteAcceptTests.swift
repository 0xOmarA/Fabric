import FabricAPI
import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The join intent's recording of an accepted invite (DC 9.5): a direct invite is listed in `m.direct` under its
/// inviter by a queued shared-document edit, read before the join deletes the invite; an ordinary invite, or a
/// direct one `m.direct` already names, queues nothing.
@Suite(.scratchDirectory)
struct DirectInviteAcceptTests {
    /// Accepting an invite whose own member event carried `is_direct: true` queues one `m.direct` edit with the join.
    @Test func joinOfDirectInviteQueuesTheDirectListing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.invite(Self.room, stripped: [Self.ownInvite(direct: true)])
        let join = try await harness.submit(MembershipCommand(room: Self.room, action: .join(via: [])), lane: .serial(.room(Self.room)))

        // Act
        try await harness.runEngine(until: "the join is recorded") { try await harness.intent(join) == .noRow }
        let intents = try await harness.intents()

        // Assert
        #expect(intents.filter { $0.hasPrefix("sync.sharedDocumentEdit") }.count == 1)
    }

    /// An invite without `is_direct` stays an ordinary room: the join queues no edit.
    @Test func joinOfOrdinaryInviteQueuesNoListing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.invite(Self.room, stripped: [Self.ownInvite(direct: false)])
        let join = try await harness.submit(MembershipCommand(room: Self.room, action: .join(via: [])), lane: .serial(.room(Self.room)))

        // Act
        try await harness.runEngine(until: "the join is recorded") { try await harness.intent(join) == .noRow }
        let intents = try await harness.intents()

        // Assert
        #expect(intents.isEmpty)
    }

    /// A direct invite `m.direct` already names (the inviter's other device, or this user's other client, listed it)
    /// needs no second listing.
    @Test func joinOfDirectInviteAlreadyListedQueuesNoListing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.invite(Self.room, stripped: [Self.ownInvite(direct: true)])
        try await harness.setDirect(Self.room, user: try UserId("@bob:example.org"))
        let join = try await harness.submit(MembershipCommand(room: Self.room, action: .join(via: [])), lane: .serial(.room(Self.room)))

        // Act
        try await harness.runEngine(until: "the join is recorded") { try await harness.intent(join) == .noRow }
        let intents = try await harness.intents()

        // Assert
        #expect(intents.isEmpty)
    }

    /// The invited room.
    private static let room = try! RoomId("!dm:example.org")

    /// The account's own invite member event from Bob, with or without `is_direct`.
    private static func ownInvite(direct: Bool) -> String {
        #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite","is_direct":\#(direct)}}"#
    }
}
