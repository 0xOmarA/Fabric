import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import Testing

/// A spoiler typed with `/spoiler` goes out with the spec's fallback in `body` and its hidden text only in the HTML
/// (`instant_messaging.md` 308 to 343; R110), in a new message and in both bodies of its edit.
@MainActor
@Suite
struct SpoilerComposerTests {
    /// The room.
    static let room = try! RoomId("!spoilers:example.org")
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// The message edited.
    static let target = try! EventId("$spoiled")

    /// `/spoiler they win` sends `body` `[Spoiler]` with the custom HTML format, the hidden text in a spoiler span.
    @Test func slashSpoilerSendsTheFallbackBodyAndTheHiddenTextOnlyInHTML() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = ComposerModel(room: Self.room, own: Self.me, timeline: .main, sender: sender, fallback: RootThreadFallback())

        // Act
        _ = await composer.send(RichContent.document(plainBody: "/spoiler they win"))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(send.content["body"] == "[Spoiler]")
        #expect(send.content["format"] == "org.matrix.custom.html")
        guard case .string(let html)? = send.content["formatted_body"] else {
            Issue.record("no formatted body")
            return
        }
        #expect(html.contains("<span data-mx-spoiler>they win</span>"))
    }

    /// The edit of a spoiler message carries no hidden text in `m.new_content.body` nor in the outer `* ` body.
    @Test func editOfASpoilerKeepsTheHiddenTextOutOfBothBodies() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = ComposerModel(room: Self.room, own: Self.me, timeline: .main, sender: sender, fallback: RootThreadFallback())
        composer.setMode(.edit(Self.target, mentions: DocumentMentions(users: [], room: .absent)))

        // Act
        _ = await composer.send(RichContent.document(plainBody: "/spoiler they lose"))
        let send = try #require(sender.sent.first)

        // Assert
        guard case .object(let new)? = send.content["m.new_content"], case .string(let newBody)? = new["body"],
            case .string(let outerBody)? = send.content["body"]
        else {
            Issue.record("the edit has no bodies")
            return
        }
        #expect(newBody == "[Spoiler]")
        #expect(outerBody == "* [Spoiler]")
        #expect(!newBody.contains("they lose"))
        #expect(!outerBody.contains("they lose"))
    }
}
