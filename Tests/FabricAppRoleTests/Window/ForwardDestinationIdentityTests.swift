import FabricCore
import Testing

@testable import FabricAppRole

/// The presentation facts of the forward picker do not make two rooms with the same name look interchangeable.
struct ForwardDestinationIdentityTests {
    /// Uses a unique canonical alias when available and the room ID when a pair publishes the same address.
    @Test func duplicatesHaveDistinctCanonicalAddressesOrRoomIDs() throws {
        // Arrange
        let one = try RoomId("!one:example.org")
        let two = try RoomId("!two:example.org")
        let alias = try RoomAlias("#plans:example.org")
        let first = ConversationChoice(room: one, name: "Plans", alias: alias)
        let unaliased = ConversationChoice(room: two, name: "Plans")
        let colliding = ConversationChoice(room: two, name: "Plans", alias: alias)

        // Act
        let mixed = ConversationChoice.display([first, unaliased])
        let shared = ConversationChoice.display([first, colliding])
        let unique = ConversationChoice.display([first])

        // Assert
        #expect(mixed.map(\.identity) == [alias.rawValue, two.rawValue])
        #expect(shared.map(\.identity) == [one.rawValue, two.rawValue])
        #expect(unique.first?.identity == nil)
    }
}
