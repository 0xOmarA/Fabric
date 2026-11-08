import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Files go where the composer's text would, through the production composition (R021; `threading.md` 13 to 14,
/// `rich_replies.md`, `instant_messaging.md` 355 to 360, `mentions.md` 51 to 54): a file pasted in a thread's view is a
/// thread message, one pasted while replying answers the message, the reply ends with an attachment-only send, every
/// media message carries `filename` and `m.mentions`, and a caption is its `body`. The oracle is the send the account
/// recorded (its outgoing item's content, as the owner sends it), read once the room holds as many outgoing items as
/// the test handed sends over, or once every command recorded by then was imported (`sentItems(in:room:count:)`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MediaRelationCompositionTests {
    /// A file in a thread's view is sent with the thread relation, into the thread.
    @Test func mediaSentFromAThreadCarriesTheThreadRelation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: ThreadComposerCompositionTests.thread(in: try RoomId("!room0:fabric.test")))
        await open.waitUntilOwned()
        let room = open.rooms[0]
        open.session.show(room, anchor: .liveEnd, thread: .thread(root: ThreadComposerCompositionTests.root))
        let composer = try #require(open.window.pane.composer)
        composer.composer(composer.textView, didPasteAttachments: [.image(MediaCompositionTests.png, typeIdentifier: "public.png")], changeCount: 1)

        // Act
        composer.send()
        await open.commandsSettled()
        let sentFiles = open.window.statistics.filesSent
        let sent = try await Self.sentItems(in: open, room: room, count: 1).first { $0.content["msgtype"] == "m.image" }
        await open.close()

        // Assert
        #expect(sentFiles == 1)
        #expect(sent?.thread == .thread(root: ThreadComposerCompositionTests.root))
        #expect(ThreadComposerCompositionTests.relation(of: sent)?["rel_type"] == "m.thread")
        #expect(ThreadComposerCompositionTests.relation(of: sent)?["event_id"] == .string(ThreadComposerCompositionTests.root.rawValue))
        #expect(ThreadComposerCompositionTests.relation(of: sent)?["is_falling_back"] == true)
    }

    /// A file sent while replying answers the message replied to.
    @Test func mediaSentWhileReplyingCarriesInReplyTo() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let composer = try #require(open.window.pane.composer)
        let target = try EventId("$m0-0:fabric.test")
        composer.beginReply(to: target, thread: .main)
        composer.composer(composer.textView, didPasteAttachments: [.image(MediaCompositionTests.png, typeIdentifier: "public.png")], changeCount: 1)

        // Act
        composer.send()
        await open.commandsSettled()
        let sentFiles = open.window.statistics.filesSent
        let sent = try await Self.sentItems(in: open, room: room, count: 1).first { $0.content["msgtype"] == "m.image" }
        await open.close()

        // Assert
        #expect(sentFiles == 1)
        #expect(ThreadComposerCompositionTests.relation(of: sent) == ["m.in_reply_to": ["event_id": .string(target.rawValue)]])
        #expect(sent?.target == .event(target))
        #expect(sent?.thread == .main)
    }

    /// Return with only an attachment sends it and ends the reply, as a text send would.
    @Test func attachmentOnlySendLeavesReplyMode() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let composer = try #require(open.window.pane.composer)
        composer.beginReply(to: try EventId("$m0-0:fabric.test"), thread: .main)
        composer.composer(composer.textView, didPasteAttachments: [.image(MediaCompositionTests.png, typeIdentifier: "public.png")], changeCount: 1)

        // Act
        composer.send()
        let mode = composer.model.mode
        await open.commandsSettled()
        let sentFiles = open.window.statistics.filesSent
        await open.close()

        // Assert
        #expect(sentFiles == 1)
        #expect(mode == .new)
        #expect(composer.attachments.isEmpty)
    }

    /// A media message without a caption carries `filename`, the file's name as `body` and an empty `m.mentions`.
    @Test func mediaContentCarriesMentions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let room = open.rooms[0]

        // Act
        let outcome = await open.session.mediaSends.send(.bytes(MediaCompositionTests.png, name: "dot.png"), in: room, placement: .main, caption: .none)
        let sent = try await Self.sentItems(in: open, room: room, count: 1).first { $0.content["msgtype"] == "m.image" }
        await open.close()

        // Assert
        #expect(outcome == .sent)
        #expect(sent?.content["m.mentions"] == .object(JSONObject()))
        #expect(sent?.content["filename"] == "dot.png")
        #expect(sent?.content["body"] == "dot.png")
    }

    /// A caption is the `body` (and formatted body when formatted) while `filename` names the file, and its pills are the
    /// message's mentions, the sender left out; a plain caption has no formatted body.
    @Test func captionedMediaContentUsesFilenameAndBody() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        let room = open.rooms[0]
        let formatted = RichDocument(blocks: [
            .paragraph([.styled(.bold, [.text("look")]), .text(" "), .mention(.user(AppScene.alice), [.text("Alice")]), .text(" "), .mention(.user(AppScene.me), [.text("me")])])
        ])
        let plain = RichDocument(blocks: [.paragraph([.text("just a dot")])])

        // Act
        let richOutcome = await open.session.mediaSends.send(
            .bytes(MediaCompositionTests.png, name: "look.png"), in: room, placement: .main,
            caption: .text(OutgoingText(draft: formatted, names: NoMentionNames())))
        let simpleOutcome = await open.session.mediaSends.send(
            .bytes(MediaCompositionTests.png, name: "plain.png"), in: room, placement: .main, caption: .text(OutgoingText(draft: plain, names: NoMentionNames())))
        let items = try await Self.sentItems(in: open, room: room, count: 2)
        let rich = items.first { $0.content["filename"] == "look.png" }
        let simple = items.first { $0.content["filename"] == "plain.png" }
        await open.close()

        // Assert
        #expect(richOutcome == .sent)
        #expect(simpleOutcome == .sent)
        #expect(rich?.content["body"] == "look Alice me")
        #expect(rich?.content["format"] == "org.matrix.custom.html")
        guard case .string(let html)? = rich?.content["formatted_body"] else {
            Issue.record("the captioned file has no formatted body")
            return
        }
        #expect(html.contains("<strong>look</strong>"))
        #expect(rich?.content["m.mentions"] == ["user_ids": [.string(AppScene.alice.rawValue)]])
        #expect(simple?.content["body"] == "just a dot")
        #expect(simple?.content["formatted_body"] == nil)
        #expect(simple?.content["filename"] == "plain.png")
    }

    /// The outgoing items of `room` once there are at least `count` of them, read now and at every commit of the
    /// window's feed, or as the store holds them once every command recorded so far was imported: call it once the
    /// sends were handed over (their call returned, or the window's commands settled), so a send that recorded nothing
    /// or was imported without its item ends the wait with fewer instead of leaving it waiting.
    static func sentItems(in open: OpenWindow, room: RoomId, count: Int) async throws -> [OutgoingItem] {
        let echoes = open.session.surface.echoes
        return try await open.recorded({ try await echoes.echoes(in: room) }, until: { $0.count >= count }, orOnceEnded: {})
    }
}
