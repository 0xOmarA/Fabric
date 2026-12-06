import FabricCore
import FabricRichText
import FabricStrings
import FabricUI
import Testing

/// A message's pill says it is a message and in which conversation, never the conversation's name alone (owner's
/// decision, 2026-11-18): the name this Mac knows for the conversation, else its address. IDs are made up on
/// example.org.
@MainActor
struct MessagePillNameTests {
    @Test func aMessagesPillSaysItIsAMessageAndWhere() throws {
        // Arrange
        let big = try RoomId("!big:example.org")
        let other = try RoomId("!other:example.org")
        let event = try EventId("$first:example.org")
        let names = TimelineMentionNames()

        // Act
        names.learn(rooms: [(id: big, alias: nil, name: UserText("Big Room"))])
        let known = names.name(for: .event(.id(big), event, via: []))
        let unknown = names.name(for: .event(.id(other), event, via: []))
        let room = names.name(for: .room(.id(big), via: []))

        // Assert
        #expect(known == .known(UserText(L10n.messagePillName(conversation: UserText("Big Room")))))
        #expect(unknown == .known(UserText(L10n.messagePillName(conversation: UserText("!other:example.org")))))
        #expect(L10n.messagePillName(conversation: UserText("Big Room")).hasPrefix("Message in "))
        #expect(room == .known(UserText("Big Room")))
    }

    /// Learning a room's name says which rooms it named anew, so the rows whose pills name them lay out again; learning
    /// the same name again names none.
    @Test func learningARoomsNameSaysWhichRoomsChanged() throws {
        // Arrange
        let big = try RoomId("!big:example.org")
        let names = TimelineMentionNames()

        // Act
        let first = names.learn(rooms: [(id: big, alias: nil, name: UserText("Big Room"))])
        let again = names.learn(rooms: [(id: big, alias: nil, name: UserText("Big Room"))])
        let renamed = names.learn(rooms: [(id: big, alias: nil, name: UserText("Bigger Room"))])

        // Assert
        #expect(first == [.id(big)] && again.isEmpty && renamed == [.id(big)])
    }

    /// An alias a shown message links to reads the name of the room the store resolved it to, once that room's name is
    /// known, and reads anew when the room is renamed; an alias of an unknown room has no name, so its pill keeps it.
    @Test func anAliasOfAKnownRoomReadsTheRoomsName() throws {
        // Arrange
        let lobby = try RoomId("!lobby:example.org")
        let alias = try RoomAlias("#lobby:example.org")
        let stranger = try RoomAlias("#stranger:example.org")
        let names = TimelineMentionNames()

        // Act
        let resolved = names.learn(aliases: [alias: lobby])
        let beforeName = names.name(for: .room(.alias(alias), via: []))
        let named = names.learn(rooms: [(id: lobby, alias: nil, name: UserText("Lobby"))])
        let afterName = names.name(for: .room(.alias(alias), via: []))
        let unknown = names.name(for: .room(.alias(stranger), via: []))

        // Assert
        #expect(resolved == [.alias(alias)] && beforeName == .unknown)
        #expect(named == [.id(lobby), .alias(alias)])
        #expect(afterName == .known(UserText("Lobby")) && unknown == .unknown)
    }
}
