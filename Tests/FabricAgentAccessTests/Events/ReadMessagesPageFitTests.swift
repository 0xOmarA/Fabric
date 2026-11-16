@testable import FabricAgentAccess
import FabricCore
@testable import FabricSync
import FabricTestScratchTesting
import Testing

/// `read_messages`' result budget (agent access 15.4): a page too large for the budget shrinks from the end away from
/// its anchor, so paging on with its cursor loses nothing, and a page around an event keeps the event.
@Suite(.scratchDirectory)
struct ReadMessagesPageFitTests {
    /// Five messages of which three fit: the latest page and one before a cursor keep the newest three and report older
    /// messages trimmed; a page after a cursor keeps the oldest three, the ones right after the cursor, and reports
    /// newer messages trimmed.
    @Test func aPageShrinksFromTheEndAwayFromItsAnchor() throws {
        // Arrange
        let messages = try (1...5).map(Self.message)
        let fits: (ArraySlice<ConversationMessage>, Bool, Bool) -> Bool = { kept, _, _ in kept.count <= 3 }

        // Act
        let backward = ReadMessages.fitted(messages, trimming: .oldest, fits: fits)
        let forward = ReadMessages.fitted(messages, trimming: .newest, fits: fits)

        // Assert
        #expect(backward.messages.map(\.id) == Array(messages[2...4].map(\.id)))
        #expect(backward.olderTrimmed && !backward.newerTrimmed)
        #expect(forward.messages.map(\.id) == Array(messages[0...2].map(\.id)))
        #expect(forward.newerTrimmed && !forward.olderTrimmed)
    }

    /// Around the second of five messages, three that fit are the first to the third and one that fits is the second
    /// itself: the end farther from the event is trimmed first, and the event is never trimmed.
    @Test func aPageAroundAnEventKeepsTheEvent() throws {
        // Arrange
        let messages = try (1...5).map(Self.message)
        let focus = messages[1].id

        // Act
        let three = ReadMessages.fitted(messages, trimming: .farthestFrom(focus)) { kept, _, _ in kept.count <= 3 }
        let one = ReadMessages.fitted(messages, trimming: .farthestFrom(focus)) { kept, _, _ in kept.count <= 1 }

        // Assert
        #expect(three.messages.map(\.id) == Array(messages[0...2].map(\.id)))
        #expect(three.newerTrimmed && !three.olderTrimmed)
        #expect(one.messages.map(\.id) == [focus])
        #expect(one.newerTrimmed && one.olderTrimmed)
    }

    /// A message that arrived in clear in an encrypted conversation reads `not_encrypted: true`; any other leaves the field
    /// out.
    @Test func aClearMessageInAnEncryptedConversationSaysSo() throws {
        // Arrange
        var marked = try Self.message(1)
        marked.clear = .notEncrypted
        let plain = try Self.message(2)

        // Act
        let markedField = ReadMessages.notEncrypted(of: marked)
        let plainField = ReadMessages.notEncrypted(of: plain)

        // Assert
        #expect(markedField == true)
        #expect(plainField == nil)
    }

    /// The `number`th text message of a conversation.
    static func message(_ number: Int) throws -> ConversationMessage {
        ConversationMessage(
            cursor: WindowCursor(sequence: try SequenceID(1), order: try OrderKey(major: Int64(number), minor: [])), id: try EventId("$m\(number)"),
            sender: AccessWorld.bob, at: ServerInstant(milliseconds: 1_728_000_000_000 + Int64(number)), kind: .text, text: UserText("message \(number)"),
            replyTo: nil, threadRoot: nil, threadReplies: nil, edited: false, reactions: [], mentionsYou: false, decryption: nil, media: nil)
    }
}
