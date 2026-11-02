import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The headless links of an upgraded room to its successor and its predecessor (DC 9.8; `room_upgrades.md` lines 11 to
/// 23, `m.room.create`'s `predecessor`; the A32 repairs R040 and R085), read from a real store's current state.
@Suite(.scratchDirectory)
struct RoomUpgradeLinksTests {
    /// The room in the middle of the chain.
    static let middle = try! RoomId("!middle:example.org")
    /// Its successor, on another server.
    static let newer = try! RoomId("!newer:new.example")
    /// Its predecessor, on a third server.
    static let older = try! RoomId("!older:old.example")

    /// A room with a tombstone and a predecessor names the successor with the tombstone's sender, message and ID, and
    /// the predecessor with the create event's sender and `predecessor.event_id`; each link's `via` is its sender's
    /// server, and rooms the store never saw read as not joined.
    @Test func predecessorLinkUsesCreateSenderServerAsVia() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let create = #"{"room_version":"11","predecessor":{"room_id":"!older:old.example","event_id":"$last:old.example"}}"#
        let tombstone = try UpgradeRooms.tombstone(Self.newer.rawValue, sender: "@admin:new.example", id: "$tomb-middle", in: Self.middle)
        try await UpgradeRooms.join(Self.middle, create: create, creator: "@founder:old.example", extra: [tombstone], in: harness)

        // Act
        let links = try await UpgradeRooms.links(of: Self.middle, in: harness)

        // Assert
        #expect(
            links.successor
                == SuccessorLink(
                    room: Self.newer, tombstoneSender: try UserId("@admin:new.example"), body: "This room has moved", tombstone: try EventId("$tomb-middle"),
                    membership: .unknown(.notYetLoaded)))
        #expect(
            links.predecessor
                == PredecessorLink(
                    room: Self.older, createSender: try UserId("@founder:old.example"), target: .event(try EventId("$last:old.example")),
                    membership: .unknown(.notYetLoaded)))
        #expect(links.successor?.via == [try ServerName("new.example")])
        #expect(links.predecessor?.via == [try ServerName("old.example")])
    }

    /// A create event without `predecessor.event_id` targets the old room's tombstone when the store holds the old
    /// room's state, and reports the user joined there; with the old room unknown it targets the old room's live end.
    @Test func predecessorWithoutEventIdTargetsTheTombstone() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let oldTombstone = try UpgradeRooms.tombstone(Self.middle.rawValue, sender: "@founder:old.example", id: "$tomb-older", in: Self.older)
        try await UpgradeRooms.join(Self.older, create: #"{"room_version":"10"}"#, creator: "@founder:old.example", extra: [oldTombstone], in: harness)
        try await UpgradeRooms.join(Self.middle, create: #"{"room_version":"11","predecessor":{"room_id":"!older:old.example"}}"#, creator: "@founder:old.example", in: harness)
        try await UpgradeRooms.join(Self.newer, create: #"{"room_version":"12","predecessor":{"room_id":"!unseen:old.example"}}"#, creator: "@admin:new.example", in: harness)

        // Act
        let known = try await UpgradeRooms.links(of: Self.middle, in: harness).predecessor
        let unseen = try await UpgradeRooms.links(of: Self.newer, in: harness).predecessor

        // Assert
        #expect(known?.target == .tombstone(try EventId("$tomb-older")))
        #expect(known?.isJoined == true)
        #expect(unseen?.target == .liveEnd)
        #expect(unseen?.isJoined == false)
    }

    /// A tombstone whose `replacement_room` is not a room ID, and a tombstone or a predecessor naming the room itself,
    /// give no link.
    @Test func invalidOrSelfReferencingLinksGiveNone() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let invalid = try UpgradeRooms.tombstone("not a room", sender: "@admin:new.example", id: "$tomb-invalid", in: Self.older)
        let selfTombstone = try UpgradeRooms.tombstone(Self.middle.rawValue, sender: "@admin:new.example", id: "$tomb-self", in: Self.middle)
        try await UpgradeRooms.join(Self.older, create: #"{"room_version":"11"}"#, creator: "@founder:old.example", extra: [invalid], in: harness)
        try await UpgradeRooms.join(
            Self.middle, create: #"{"room_version":"11","predecessor":{"room_id":"!middle:example.org"}}"#, creator: "@founder:old.example", extra: [selfTombstone],
            in: harness)

        // Act
        let invalidLinks = try await UpgradeRooms.links(of: Self.older, in: harness)
        let selfLinks = try await UpgradeRooms.links(of: Self.middle, in: harness)

        // Assert
        #expect(invalidLinks == RoomUpgradeLinks(successor: nil, predecessor: nil))
        #expect(selfLinks == RoomUpgradeLinks(successor: nil, predecessor: nil))
    }
}
