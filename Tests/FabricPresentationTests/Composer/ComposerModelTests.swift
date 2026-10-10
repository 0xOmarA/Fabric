import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricWork
import Synchronization
import Testing

/// The composer's model (ES 1.8.6): slash commands, the event content of each mode, and the restore of the document
/// when the inbox cannot record the send.
@MainActor
@Suite
struct ComposerModelTests {
    /// The room.
    static let room = try! RoomId("!composer:example.org")
    /// An event of the room.
    static let target = try! EventId("$target")
    /// A member the original message mentions.
    static let alice = try! UserId("@alice:example.org")
    /// A member an edit adds.
    static let bob = try! UserId("@bob:example.org")

    /// When the inbox reports a full disk, `send` hands the exact document back for the composer to restore, the
    /// composer is editing again, and its reply mode is kept so the user can retry.
    @Test func composerKeepsDocumentWhenInboxReportsDiskFull() async throws {
        // Arrange
        let sender = RecordingSender(failing: .diskFull)
        let composer = ComposerModel(room: Self.room, mode: .reply(to: Self.target, .main), sender: sender)
        let draft = RichContent.document(plainBody: "hello **there**")

        // Act
        let outcome = await composer.send(draft)

        // Assert
        #expect(outcome == .restored(draft, .diskFull))
        #expect(composer.phase == .editing)
        #expect(composer.mode == .reply(to: Self.target, .main))
        #expect(sender.sent.count == 1)
    }

    /// A reply carries `m.in_reply_to` and targets the replied event; after it is recorded the composer returns to a
    /// new message.
    @Test func replySendsInReplyToAndResetsTheMode() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = ComposerModel(room: Self.room, mode: .reply(to: Self.target, .main), sender: sender)

        // Act
        let outcome = await composer.send(RichContent.document(plainBody: "agreed"))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(outcome == .sent(send.transaction))
        #expect(send.target == .event(Self.target))
        #expect(send.content["body"] == "agreed")
        #expect(send.content["m.relates_to"] == ["m.in_reply_to": ["event_id": "$target"]])
        #expect(composer.mode == .new)
    }

    /// The original mentions Alice and the edit mentions Alice and Bob: the edit sends the fallback body with `* `,
    /// `m.new_content` with both users, an outer `m.mentions` of Bob alone (only the newly mentioned user is pinged)
    /// and an `m.replace` relation, as an outgoing edit of the target.
    @Test func editMentionsOnlyTheUsersItAddsAndKeepsTheFullSetInNewContent() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let original = DocumentMentions(users: [Self.alice], room: .absent)
        let composer = ComposerModel(room: Self.room, mode: .edit(Self.target, mentions: original), sender: sender)
        let draft = RichDocument(blocks: [
            .paragraph([.text("hi "), .mention(.user(Self.alice), [.text("Alice")]), .text(" and "), .mention(.user(Self.bob), [.text("Bob")])])
        ])

        // Act
        _ = await composer.send(draft)
        let send = try #require(sender.sent.first)
        let newContent = send.content["m.new_content"]

        // Assert
        #expect(send.kind == .edit)
        #expect(send.target == .event(Self.target))
        #expect(text(member("body", of: newContent)) != nil)
        #expect(text(send.content["body"]) == text(member("body", of: newContent)).map { "* " + $0 })
        #expect(send.content["m.mentions"] == ["user_ids": ["@bob:example.org"]])
        #expect(member("m.mentions", of: newContent) == ["user_ids": ["@alice:example.org", "@bob:example.org"]])
        #expect(send.content["m.relates_to"] == ["rel_type": "m.replace", "event_id": "$target"])
        #expect(composer.mode == .new)
    }

    /// An edit that mentions the same users as the edited revision sends an empty outer `m.mentions`, so no one is
    /// pinged again, while `m.new_content` keeps the full set.
    @Test func editWithUnchangedMentionsPingsNoOneAgain() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let original = DocumentMentions(users: [Self.alice], room: .present)
        let composer = ComposerModel(room: Self.room, mode: .edit(Self.target, mentions: original), sender: sender)
        let draft = RichDocument(blocks: [
            .paragraph([.mention(.user(Self.alice), [.text("Alice")]), .text(" fixed "), .mention(.roomNotification, [.text("@room")])])
        ])

        // Act
        _ = await composer.send(draft)
        let send = try #require(sender.sent.first)

        // Assert
        #expect(send.content["m.mentions"] == [:])
        #expect(member("m.mentions", of: send.content["m.new_content"]) == ["user_ids": ["@alice:example.org"], "room": true])
    }

    /// An edit adding `@room` to a message that did not mention the room sends `room: true` in the outer
    /// `m.mentions`; a plain edit of a message that mentioned no one sends the fixed text and empty mentions.
    @Test func editAddingRoomMentionNotifiesTheRoom() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let none = DocumentMentions(users: [], room: .absent)
        let composer = ComposerModel(room: Self.room, mode: .edit(Self.target, mentions: none), sender: sender)
        let draft = RichDocument(blocks: [.paragraph([.mention(.roomNotification, [.text("@room")]), .text(" meeting now")])])

        // Act
        _ = await composer.send(draft)
        composer.setMode(.edit(Self.target, mentions: none))
        _ = await composer.send(RichContent.document(plainBody: "fixed"))
        let roomEdit = try #require(sender.sent.first)
        let plainEdit = try #require(sender.sent.last)

        // Assert
        #expect(roomEdit.content["m.mentions"] == ["room": true])
        #expect(plainEdit.content["body"] == "* fixed")
        #expect(plainEdit.content["m.new_content"] == ["msgtype": "m.text", "body": "fixed", "m.mentions": [:]])
        #expect(plainEdit.content["m.mentions"] == [:])
    }

    /// `/me` sends an emote of the argument, `//text` sends the text with one slash, an unknown command asks before
    /// sending anything, and `/ban` goes to the menus with its user and reason.
    @Test func slashCommandsAreReadOnlyAtTheMessageStart() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = ComposerModel(room: Self.room, sender: sender)

        // Act
        _ = await composer.send(RichContent.document(plainBody: "/me waves"))
        _ = await composer.send(RichContent.document(plainBody: "//etc/hosts"))
        let unknown = await composer.send(RichContent.document(plainBody: "/frobnicate now"))
        let ban = await composer.send(RichContent.document(plainBody: "/ban @spam:example.org flooding the room"))
        let midText = await composer.send(RichContent.document(plainBody: "see /me later"))

        // Assert
        #expect(sender.sent.map { $0.content["msgtype"] } == ["m.emote", "m.text", "m.text"])
        #expect(sender.sent.map { $0.content["body"] } == ["waves", "/etc/hosts", "see /me later"])
        #expect(unknown == .confirmSendAsText("frobnicate"))
        #expect(ban == .action(.ban(try UserId("@spam:example.org"), reason: UserText("flooding the room"))))
        #expect(midText == .sent(sender.sent[2].transaction))
    }

    /// `/join` hands a valid room address or room ID to the window as a typed target and keeps anything else in the
    /// composer as an invalid argument, so a mistyped target is never emptied out of the composer (ES 1.8.6 rule 10).
    @Test func joinCommandReadsItsTargetAndKeepsAnInvalidOne() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = ComposerModel(room: Self.room, sender: sender)

        // Act
        let alias = await composer.send(RichContent.document(plainBody: "/join #lounge:example.org"))
        let room = await composer.send(RichContent.document(plainBody: "/join !lounge:example.org now"))
        let word = await composer.send(RichContent.document(plainBody: "/join nowhere"))
        let malformed = await composer.send(RichContent.document(plainBody: "/join #lounge"))
        let missing = await composer.send(RichContent.document(plainBody: "/join"))

        // Assert
        #expect(alias == .action(.join(.alias(try RoomAlias("#lounge:example.org")))))
        #expect(room == .action(.join(.room(try RoomId("!lounge:example.org")))))
        #expect([word, malformed, missing] == Array(repeating: .action(.invalidArgument("join")), count: 3))
        #expect(sender.sent.isEmpty)
    }
}

/// The member `key` of `value` when it is an object.
private func member(_ key: JSONKey, of value: JSONValue?) -> JSONValue? {
    if case .object(let object)? = value { object[key] } else { nil }
}

/// The text of `value` when it is a string.
private func text(_ value: JSONValue?) -> String? {
    if case .string(let text)? = value { text } else { nil }
}

/// A message sender that records every send and fails with a chosen failure.
final class RecordingSender: MessageSending {
    /// The failure every send ends with, if any.
    private let failure: CommandSubmitFailure?
    /// The sends received.
    private let received = Mutex<[SendRoomEventCommand]>([])

    /// A sender failing with `failure`, or succeeding when it is nil.
    init(failing failure: CommandSubmitFailure?) {
        self.failure = failure
    }

    /// The sends received, in order.
    var sent: [SendRoomEventCommand] {
        received.withLock { $0 }
    }

    /// Records `send`, then fails or succeeds.
    func submit(_ send: SendRoomEventCommand) async throws(CommandSubmitFailure) {
        received.withLock { $0.append(send) }
        if let failure {
            throw failure
        }
    }
}
