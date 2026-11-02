import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import Testing

/// A composer belongs to its timeline (R077, R086; `threading.md` 14 to 126): a thread view's composer sends every plain
/// message into its thread, falling back to the thread's latest message, and stays in the thread after a reply and after
/// Escape; Reply in Thread from the main timeline starts a thread only from an event that may root one, for one send.
@MainActor
@Suite
struct ThreadComposerModeTests {
    /// The room.
    static let room = try! RoomId("!threads:example.org")
    /// The thread's root.
    static let root = try! EventId("$root")
    /// The thread's first message.
    static let first = try! EventId("$first")
    /// The thread's latest message.
    static let latest = try! EventId("$latest")
    /// The account's user.
    static let me = try! UserId("@me:example.org")

    /// A composer of `timeline` sending through `sender`, whose thread fallbacks read `fallback`.
    static func composer(_ timeline: ThreadSelection, sender: RecordingSender, fallback: ThreadFallbackTarget) -> ComposerModel {
        ComposerModel(room: room, own: me, timeline: timeline, sender: sender, fallback: FixedThreadFallback(answer: fallback))
    }

    /// A composer made for a thread's view sends plain text as a thread message of the root, into the thread, with the
    /// reply fallback naming the root when the thread holds nothing else.
    @Test func threadViewComposerSendsIntoTheThread() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.thread(root: Self.root), sender: sender, fallback: .root)

        // Act
        let outcome = await composer.send(RichContent.document(plainBody: "in the thread"))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(outcome == .sent(send.transaction))
        #expect(
            send.content["m.relates_to"]
                == ["rel_type": "m.thread", "event_id": "$root", "is_falling_back": true, "m.in_reply_to": ["event_id": "$root"]])
        #expect(send.thread == .thread(root: Self.root))
        #expect(composer.mode == .thread(root: Self.root))
    }

    /// The thread's fallback names its latest message, read when the message is sent, not the root.
    @Test func threadFallbackPointsAtLatestThreadMessage() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.thread(root: Self.root), sender: sender, fallback: .latest(Self.latest))

        // Act
        _ = await composer.send(RichContent.document(plainBody: "and another"))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(
            send.content["m.relates_to"]
                == ["rel_type": "m.thread", "event_id": "$root", "is_falling_back": true, "m.in_reply_to": ["event_id": "$latest"]])
    }

    /// A reply whose target is the thread's root is the thread's plain form: falling back, to the latest message.
    @Test func replyInThreadOnTheRootIsAPlainThreadMessage() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.thread(root: Self.root), sender: sender, fallback: .latest(Self.latest))
        composer.setMode(.reply(to: Self.root, .thread(root: Self.root)))

        // Act
        _ = await composer.send(RichContent.document(plainBody: "about the root"))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(
            send.content["m.relates_to"]
                == ["rel_type": "m.thread", "event_id": "$root", "is_falling_back": true, "m.in_reply_to": ["event_id": "$latest"]])
        #expect(send.target == .none)
    }

    /// A reply to another message of the thread is a real reply: not falling back, naming the message, targeting it.
    @Test func replyWithinThreadIsARealReply() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.thread(root: Self.root), sender: sender, fallback: .latest(Self.latest))
        composer.setMode(.reply(to: Self.first, .thread(root: Self.root)))

        // Act
        _ = await composer.send(RichContent.document(plainBody: "that one"))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(
            send.content["m.relates_to"]
                == ["m.in_reply_to": ["event_id": "$first"], "rel_type": "m.thread", "event_id": "$root", "is_falling_back": false])
        #expect(send.target == .event(Self.first))
        #expect(send.thread == .thread(root: Self.root))
    }

    /// A thread view's composer comes back to its thread after a reply is sent and after Escape cancels one.
    @Test func threadComposerStaysInItsThreadAfterAReplyAndAfterEscape() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.thread(root: Self.root), sender: sender, fallback: .root)
        composer.setMode(.reply(to: Self.first, .thread(root: Self.root)))

        // Act
        _ = await composer.send(RichContent.document(plainBody: "yes"))
        let afterReply = composer.mode
        composer.setMode(.reply(to: Self.first, .thread(root: Self.root)))
        composer.cancelReplyOrEdit()
        let afterEscape = composer.mode

        // Assert
        #expect(afterReply == .thread(root: Self.root))
        #expect(afterEscape == .thread(root: Self.root))
    }

    /// Reply in Thread from the main timeline starts the thread for one send; the main composer then writes new messages
    /// again, and Escape cancels a thread started that way.
    @Test func mainComposerReturnsToNewMessagesAfterAThreadItStarted() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.main, sender: sender, fallback: .root)

        // Act
        let started = composer.beginThread(root: Self.root, rooting: .mayRoot)
        _ = await composer.send(RichContent.document(plainBody: "starting a thread"))
        let afterSend = composer.mode
        composer.beginThread(root: Self.root, rooting: .mayRoot)
        composer.cancelReplyOrEdit()
        let afterEscape = composer.mode
        let send = try #require(sender.sent.first)

        // Assert
        #expect(started)
        #expect(send.thread == .thread(root: Self.root))
        #expect(afterSend == .new)
        #expect(afterEscape == .new)
    }

    /// Reply in Thread on an event that relates to another is refused by the composer itself, so a nested or related
    /// thread root is never sent even if a surface asked for one; a thread composer refuses another thread's root.
    @Test func composerRefusesToStartAThreadFromARelatedEvent() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let main = Self.composer(.main, sender: sender, fallback: .root)
        let thread = Self.composer(.thread(root: Self.root), sender: sender, fallback: .root)

        // Act
        let related = main.beginThread(root: Self.first, rooting: .related)
        let other = thread.beginThread(root: Self.first, rooting: .mayRoot)

        // Assert
        #expect(!related)
        #expect(main.mode == .new)
        #expect(!other)
        #expect(thread.mode == .thread(root: Self.root))
    }
}

/// A thread fallback that always names the same target.
struct FixedThreadFallback: ThreadFallbackReading {
    /// The target every thread falls back to.
    let answer: ThreadFallbackTarget

    /// The answer.
    func target(inThreadOf root: EventId, in room: RoomId) async -> ThreadFallbackTarget {
        answer
    }
}
