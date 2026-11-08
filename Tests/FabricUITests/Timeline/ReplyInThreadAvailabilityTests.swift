import FabricCore
import FabricRichText
import FabricSync
import FabricUI
import Testing

@testable import FabricPresentation

/// Reply in Thread on a timeline row (R077; `threading.md` 14 to 18): it is offered in the main timeline only on an event
/// that may root a thread, and on every row of a thread's view, where it always answers within that thread, so no surface
/// can build a nested or related thread root.
@MainActor
struct ReplyInThreadAvailabilityTests {
    /// The thread's root.
    static let root = try! EventId("$root:example.org")
    /// A message.
    static let message = try! EventId("$message:example.org")

    /// A message row of `event` whose relation makes it `rooting`.
    static func row(_ event: EventId, rooting: ThreadRooting) throws -> TimelineItem {
        var header = EventHeader(
            event: event, sender: try UserId("@alice:example.org"), senderLabel: .named(UserText("Alice")), authorship: .others,
            timestamp: ServerInstant(milliseconds: 1_700_000_000_000), time: "09:00", edit: .unedited, reactions: [], thread: .none,
            authenticity: .notEncrypted)
        header.rooting = rooting
        let item = MessageItem(
            header: header, style: .text, document: RichContent.document(plainBody: "hello"), mentions: DocumentMentions(users: [], room: .absent),
            reply: .none, mentionsOfYou: .unmentioned)
        return TimelineItem(id: .item(.event(event)), content: .message(item))
    }

    /// In the main timeline a related event (a thread reply, an edit, a reference, an unknown relation) offers no Reply in
    /// Thread; a plain message or a rich reply does, and starts the thread of its own event.
    @Test func replyInThreadNeverRootsARelatedEvent() throws {
        // Arrange
        let related = try Self.row(Self.message, rooting: .related)
        let rootable = try Self.row(Self.message, rooting: .mayRoot)

        // Act
        let relatedActions = TimelineRowAction.available(for: related, capabilities: .member, room: .notRead, thread: .main)
        let rootableActions = TimelineRowAction.available(for: rootable, capabilities: .member, room: .notRead, thread: .main)
        let relatedTarget = TimelineRowAction.threadReply(on: related, in: .main)
        let rootableTarget = TimelineRowAction.threadReply(on: rootable, in: .main)

        // Assert
        #expect(!relatedActions.contains(.replyInThread))
        #expect(rootableActions.contains(.replyInThread))
        #expect(relatedTarget == .withheld)
        #expect(rootableTarget == .newThread(root: Self.message))
    }

    /// In a thread's view no row offers Reply in Thread (3.8.5: every message there belongs to the thread); the rule
    /// still names the thread's root for a row there, never the row itself.
    @Test func replyInThreadAbsentInsideAThreadsView() throws {
        // Arrange
        let reply = try Self.row(Self.message, rooting: .related)
        let thread = ThreadSelection.thread(root: Self.root)

        // Act
        let actions = TimelineRowAction.available(for: reply, capabilities: .member, room: .notRead, thread: thread)
        let target = TimelineRowAction.threadReply(on: reply, in: thread)

        // Assert
        #expect(!actions.contains(.replyInThread))
        #expect(actions.contains(.reply))
        #expect(target == .withinThread(root: Self.root, replyingTo: Self.message))
    }
}
