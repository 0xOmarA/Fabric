import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import Testing

/// A notification Reply with nothing in it (K11): an empty or blank reply opens the conversation and sends nothing,
/// where before it was sent as an empty message; a reply with words is still a reply.
struct BlankReplyTests {
    /// The notified conversation.
    static let destination = NotificationDestination(
        account: try! AccountKey("0123456789abcdef0123456789abcdef"), target: .event(room: try! RoomNid(3), event: try! EventNid(12), threadRoot: nil))

    /// A delivered Reply of `text`.
    static func delivered(_ text: String) throws -> DeliveredResponse {
        DeliveredResponse(
            identifier: try NotificationIdentifier("fab1.0123456789abcdef0123456789abcdef.e.7"), category: .known(.message), action: .reply(UserText(text)),
            activation: .present(ActivationURL(.notification(destination)).text))
    }

    /// Empty, spaces and line breaks open the conversation; words are a reply.
    @Test func aBlankReplyOpensTheConversationAndSendsNothing() throws {
        // Arrange
        let blanks = try ["", "   ", " \n\t "].map(Self.delivered)
        let words = try Self.delivered("on my way")

        // Act
        let decodedBlanks = blanks.map(NotificationResponse.decode)
        let decodedWords = NotificationResponse.decode(words)

        // Assert
        #expect(decodedBlanks == Array(repeating: .response(.open(Self.destination)), count: 3))
        #expect(decodedWords == .response(.reply(Self.destination, UserText("on my way"))))
    }
}
