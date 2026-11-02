import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import Testing

/// Outgoing mentions never name the sender (`mentions.md` 34 to 36: "Users should not add their own Matrix ID to the
/// `m.mentions` property as outgoing messages cannot self-notify"; R009): a pill of the account's own user stays in the
/// body and the HTML, and is left out of `m.mentions.user_ids` of new messages, replies, thread messages and both
/// mentions objects of an edit.
@MainActor
@Suite
struct OwnMentionComposerTests {
    /// The room.
    static let room = try! RoomId("!mentions:example.org")
    /// The account's user.
    static let me = try! UserId("@me:example.org")
    /// Another member.
    static let bob = try! UserId("@bob:example.org")
    /// A message of the room.
    static let target = try! EventId("$target")
    /// A thread's root.
    static let root = try! EventId("$root")

    /// A draft pilling `users`, each by its localpart.
    static func draft(pilling users: [UserId]) -> RichDocument {
        let pills = users.flatMap { user -> [RichInline] in [.mention(.user(user), [.text(UserText(String(user.rawValue.dropFirst())))]), .text(" ")] }
        return RichDocument(blocks: [.paragraph(pills + [.text("hello")])])
    }

    /// The account's composer of `timeline` in `mode`.
    static func composer(_ timeline: ThreadSelection, mode: ComposerMode, sender: RecordingSender) -> ComposerModel {
        let composer = ComposerModel(room: room, own: me, timeline: timeline, sender: sender, fallback: RootThreadFallback())
        composer.setMode(mode)
        return composer
    }

    /// The `user_ids` of the `m.mentions` at `path` in `content`.
    static func userIds(_ content: JSONObject, _ path: [JSONKey]) -> JSONValue? {
        var value: JSONValue? = .object(content)
        for key in path {
            guard case .object(let object)? = value else {
                return nil
            }
            value = object[key]
        }
        guard case .object(let mentions)? = value else {
            return nil
        }
        return mentions["user_ids"]
    }

    /// A draft pilling the account's user and Bob sends `user_ids` Bob alone; the pill of the user stays in the HTML.
    @Test func selfPillIsNotInOutgoingMentions() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.main, mode: .new, sender: sender)

        // Act
        _ = await composer.send(Self.draft(pilling: [Self.me, Self.bob]))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(Self.userIds(send.content, ["m.mentions"]) == ["@bob:example.org"])
        guard case .string(let html)? = send.content["formatted_body"] else {
            Issue.record("no formatted body")
            return
        }
        #expect(html.contains("https://matrix.to/#/@me:example.org"))
    }

    /// A draft pilling only the account's user sends no `user_ids` at all.
    @Test func selfOnlyPillSendsNoUserIds() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.main, mode: .new, sender: sender)

        // Act
        _ = await composer.send(Self.draft(pilling: [Self.me]))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(send.content["m.mentions"] == .object(JSONObject()))
    }

    /// An edit of a message that mentioned the user and now also mentions Bob leaves the user out of `m.new_content`'s
    /// mentions and of the outer ones.
    @Test func editOfMessageMentioningSelfOmitsSelfInNewContentAndOuterMentions() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let composer = Self.composer(.main, mode: .edit(Self.target, mentions: DocumentMentions(users: [], room: .absent)), sender: sender)

        // Act
        _ = await composer.send(Self.draft(pilling: [Self.me, Self.bob]))
        let send = try #require(sender.sent.first)

        // Assert
        #expect(Self.userIds(send.content, ["m.new_content", "m.mentions"]) == ["@bob:example.org"])
        #expect(Self.userIds(send.content, ["m.mentions"]) == ["@bob:example.org"])
    }

    /// A reply and a reply within a thread leave the user out too.
    @Test func replyAndThreadReplyOmitSelf() async throws {
        // Arrange
        let sender = RecordingSender(failing: nil)
        let reply = Self.composer(.main, mode: .reply(to: Self.target, .main), sender: sender)
        let threadReply = Self.composer(.thread(root: Self.root), mode: .reply(to: Self.target, .thread(root: Self.root)), sender: sender)

        // Act
        _ = await reply.send(Self.draft(pilling: [Self.me, Self.bob]))
        _ = await threadReply.send(Self.draft(pilling: [Self.bob, Self.me]))
        let sends = sender.sent

        // Assert
        #expect(sends.count == 2)
        #expect(sends.map { Self.userIds($0.content, ["m.mentions"]) } == [["@bob:example.org"], ["@bob:example.org"]])
    }
}
