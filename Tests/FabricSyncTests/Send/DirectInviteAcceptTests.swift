import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The join intent's recording of an accepted invite (DC 9.5): a direct invite is listed in `m.direct` under its
/// inviter by a queued shared-document edit, read before the join deletes the invite; an ordinary invite, or a
/// direct one `m.direct` already names, queues nothing. The engine runs on the harness's manual clocks until it has
/// nothing left to do, so the edit's requests and the server's document are the final ones.
@Suite(.scratchDirectory)
struct DirectInviteAcceptTests {
    /// Accepting an invite whose own member event carried `is_direct: true` lists the room under the inviter: the
    /// edit the join queued reads the server's `m.direct` (absent), writes exactly the one listing and reads it back, and
    /// no intent is left.
    @Test func directInviteJoinPutsExactlyOneDirectListing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.invite(Self.room, stripped: [Self.ownInvite(direct: true)])
        let join = try await harness.submit(MembershipCommand(room: Self.room, action: .join(via: [])), lane: .serial(.room(Self.room)))

        // Act
        let outcome = try await harness.settle(join)
        let intents = try await harness.intents()

        // Assert
        #expect(outcome == .succeeded)
        #expect(Self.directRequests(of: harness) == ["GET \(Self.directPath)", "PUT \(Self.directPath)", "GET \(Self.directPath)"])
        #expect(harness.server.document(at: Self.directPath) == JSONObject(members: [JSONObject.Member(key: "@bob:example.org", value: ["!dm:example.org"])]))
        #expect(intents.isEmpty)
    }

    /// An invite without `is_direct` stays an ordinary room: the join succeeds, queues no edit and nothing reads or
    /// writes `m.direct`.
    @Test func ordinaryInviteJoinWritesNoDirectListing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.invite(Self.room, stripped: [Self.ownInvite(direct: false)])
        let join = try await harness.submit(MembershipCommand(room: Self.room, action: .join(via: [])), lane: .serial(.room(Self.room)))

        // Act
        let outcome = try await harness.settle(join)
        let intents = try await harness.intents()

        // Assert
        #expect(outcome == .succeeded)
        #expect(Self.directRequests(of: harness).isEmpty)
        #expect(intents.isEmpty)
    }

    /// A direct invite `m.direct` already names (the inviter's other device, or this user's other client, listed it)
    /// needs no second listing: the join succeeds and nothing reads or writes `m.direct`.
    @Test func directInviteAlreadyListedJoinWritesNoSecondListing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        try await harness.invite(Self.room, stripped: [Self.ownInvite(direct: true)])
        try await harness.setDirect(Self.room, user: try UserId("@bob:example.org"))
        let join = try await harness.submit(MembershipCommand(room: Self.room, action: .join(via: [])), lane: .serial(.room(Self.room)))

        // Act
        let outcome = try await harness.settle(join)
        let intents = try await harness.intents()

        // Assert
        #expect(outcome == .succeeded)
        #expect(Self.directRequests(of: harness).isEmpty)
        #expect(intents.isEmpty)
    }

    /// The invited room.
    private static let room = try! RoomId("!dm:example.org")

    /// The request path of the account's `m.direct`.
    private static let directPath = ScriptedSendServer.accountDataPath(of: SendHarness.me, type: "m.direct")

    /// The requests the server received for the account's `m.direct`, oldest first.
    private static func directRequests(of harness: SendHarness) -> [String] {
        harness.server.requests.filter { $0.hasSuffix(" \(directPath)") }
    }

    /// The account's own invite member event from Bob, with or without `is_direct`.
    private static func ownInvite(direct: Bool) -> String {
        #"{"type":"m.room.member","state_key":"@me:example.org","sender":"@bob:example.org","content":{"membership":"invite","is_direct":\#(direct)}}"#
    }
}
