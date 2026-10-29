import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import Testing

/// A reply inside a thread (`threading.md` 119 to 124): the composer sends the thread relation with
/// `is_falling_back: false` and a real `m.in_reply_to`, into the thread.
@MainActor
@Suite
struct ThreadReplyComposerTests {
    /// The room.
    static let room = try! RoomId("!composer:example.org")
    /// The thread's root.
    static let root = try! EventId("$root")
    /// The thread message replied to.
    static let target = try! EventId("$target")

    /// Replying to a thread message sends exactly `rel_type` `m.thread`, the root, `is_falling_back` false and
    /// `m.in_reply_to` naming the message, as a send into the thread that targets the message.
    @Test func replyInThreadSendsThreadRelationNotFallingBackWithInReplyTo() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = ComposerModel(room: Self.room, mode: .reply(to: Self.target, .thread(root: Self.root)), sender: sender)

        // Act
        _ = await composer.send(RichContent.document(plainBody: "that one"))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(
            send.content["m.relates_to"]
                == ["m.in_reply_to": ["event_id": "$target"], "rel_type": "m.thread", "event_id": "$root", "is_falling_back": false])
        #expect(send.thread == .thread(root: Self.root))
        #expect(send.target == .event(Self.target))
    }
}
