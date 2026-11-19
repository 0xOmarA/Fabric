import FabricCore
import FabricRichText
import Testing

/// When a link is its pill alone and when the sender's words come first (`MentionShape`, owner's decision 2026-11-18):
/// only a link to a message with words of its own keeps them; people and rooms are always their pill. IDs are made up
/// on example.org.
struct MentionShapeTests {
    @Test func onlyAMessageLinkWithWordsOfItsOwnKeepsThem() throws {
        // Arrange
        let message = MentionTarget.event(.id(try RoomId("!big:example.org")), try EventId("$first:example.org"), via: [])
        let rows: [(MentionTarget, String, MentionShape)] = [
            (message, "the first message of the big room", .wordsAndPill),
            (message, "Message in Announcements", .wordsAndPill),
            (message, "https://matrix.to/#/!other:example.org/$else:example.org", .wordsAndPill),
            (message, "", .pill),
            (message, "  ", .pill),
            (message, "https://matrix.to/#/!big:example.org/$first:example.org", .pill),
            (message, "matrix:roomid/big:example.org/e/first:example.org", .pill),
            (.user(try UserId("@alice:example.org")), "someone else", .pill),
            (.room(.alias(try RoomAlias("#big:example.org")), via: []), "our big room", .pill),
            (.roomNotification, "everyone", .pill),
        ]

        // Act
        let shapes = rows.map { MentionShape.of($0.0, words: $0.1) }

        // Assert
        for (row, shape) in zip(rows, shapes) {
            #expect(shape == row.2, "\(row.1)")
        }
    }
}
