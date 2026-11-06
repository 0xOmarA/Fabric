import FabricCore
import FabricStore
import FabricTestStore
import Testing

/// The leak check every account-wide read model's probe feeds (agent access 4.10, AA-G22): an observation that names
/// only visible rooms, names and members, with every count as it reads without the hidden rooms, shows no leak; one
/// that names a hidden room, its name, a member only it shares, or a count that includes it shows each of those.
struct LeakProbeTests {
    /// The world: one hidden encrypted room named "Secret" whose only other member is carol, and an unread count of 3
    /// over the visible rooms.
    private static func world() throws -> HiddenWorld {
        HiddenWorld(rooms: [try RoomId("!secret:example.org")], names: ["Secret"], members: [try UserId("@carol:example.org")], visibleCounts: ["unread": 3])
    }

    /// Visible rooms, names, members and counts are no leak.
    @Test func visibleOutputsAreNoLeak() throws {
        // Arrange
        let observation = LeakObservation(
            rooms: [try RoomId("!plain:example.org")], names: ["Plain"], members: [try UserId("@bob:example.org")], counts: ["unread": 3, "rooms": 1])

        // Act
        let leaks = try Self.world().leaks(in: observation)

        // Assert
        #expect(leaks.isEmpty)
    }

    /// A hidden room, its name, its only member and a count that includes it are each a leak.
    @Test func everyKindOfLeakIsFound() throws {
        // Arrange
        let observation = LeakObservation(
            rooms: [try RoomId("!plain:example.org"), try RoomId("!secret:example.org")], names: ["Plain", "Secret"],
            members: [try UserId("@carol:example.org")], counts: ["unread": 5])

        // Act
        let leaks = try Self.world().leaks(in: observation)

        // Assert
        #expect(
            leaks == [
                .room("!secret:example.org"), .name("Secret"), .member("@carol:example.org"), .count(name: "unread", observed: 5, visible: 3),
            ])
    }
}
