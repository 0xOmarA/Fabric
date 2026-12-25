import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Nothing typed in New Message's draft is lost while its conversation is being created (DESIGN.md 3.17.1). The test
/// wire holds `createRoom` unanswered while the person sends a first message, presses two more sends and types a fourth
/// line without sending it: once the server answers, the room holds the three messages in the order pressed and the
/// room's box holds the unsent line; when the server refuses instead, the draft holds all four lines in order with the
/// reason, and nothing was queued in any room.
///
/// Breakages (recorded 2026-11-13), one per part: with a press during the creation returning silently (as before),
/// the second and third messages are neither in the room nor in the box; with the room's box built fresh and nothing
/// carried over, the unsent line is gone; with the window taking the pressed sends from the draft but handing none to
/// the room's composer, only the first message arrives; with a failed start putting back only the first message, the
/// pressed ones are lost.
@MainActor
@Suite(.scratchDirectory)
struct DraftKeepsWhatYouTypeTests {
    @Test(arguments: [false, true])
    func anInterruptedFirstMessageOnlyResumesOnRequest(addressed: Bool) async throws {
        let open = try await Self.launch()
        let window = open.window
        await open.openRoom(open.rooms[0])
        window.perform(.newMessage)
        if addressed {
            window.newMessage?.pane.field.add(PersonToken(user: AppScene.alice, name: "Alice"))
            await open.scene.settle { window.newMessage?.composerUnder != nil }
        }
        let editor = try #require(window.newMessage?.composerUnder ?? window.newMessage?.unaddressed?.composer)
        Self.type("The last copy", into: editor, send: false)
        let selection = NSRange(location: 4, length: 4)
        editor.textView.setSelectedRange(selection)
        let file = ComposerAttachment.image(Data([7, 2, 6]), typeIdentifier: "public.png")
        editor.attach([file])
        window.perform(.back)
        #expect(window.newMessage == nil)

        // A profile asks for its own first message, without any other person's files.
        let other = try await Self.draft(for: DetailsActionsCompositionTests.carol, in: open)
        #expect(other.textView.string.isEmpty && other.attachments.isEmpty)
        window.closeNewMessage(restoring: true)
        window.perform(.newMessage)
        let pane = try #require(window.newMessage?.pane)
        #expect(pane.people.isEmpty)
        #expect(window.newMessage?.unaddressed?.composer.textView.string == "")
        #expect(window.newMessage?.unaddressed?.composer.attachments.isEmpty == true)
        try #require(!pane.resumeButton.isHidden)
        pane.resumeButton.performClick(nil)
        if addressed { await open.scene.settle { window.newMessage?.composerUnder != nil } }
        let resumed = try #require(window.newMessage?.composerUnder ?? window.newMessage?.unaddressed?.composer)
        #expect(window.newMessage?.pane.people == (addressed ? [AppScene.alice] : []))
        #expect(resumed.textView.string == "The last copy")
        #expect(resumed.textView.selectedRange() == selection)
        #expect(resumed.attachments == [file])
        window.closeNewMessage(restoring: true)
        window.perform(.newMessage)
        #expect(window.newMessage?.pane.resumeButton.isHidden == true)
        #expect(window.newMessage?.unaddressed?.composer.textView.string == "")
        #expect(open.scene.transport.count(.post, Self.createRoom) == 0)
        await open.close()
    }

    @Test func repeatingNewMessageBeforeAddressingKeepsTheLocalDraftAndItsSelection() async throws {
        let open = try await Self.launch()
        open.window.perform(.newMessage)
        let draft = try #require(open.window.newMessage?.unaddressed?.composer)
        Self.type("The final proof.", into: draft, send: false)
        let selection = NSRange(location: 4, length: 5)
        draft.textView.setSelectedRange(selection)

        open.window.perform(.newMessage)
        let resumed = open.window.newMessage?.unaddressed?.composer
        #expect(resumed === draft)
        #expect(resumed?.textView.string == "The final proof.")
        #expect(resumed?.textView.selectedRange() == selection)
        #expect(open.scene.transport.count(.post, Self.createRoom) == 0)
        await open.close()
    }

    @Test func repeatingNewMessageKeepsAnAddressedFirstMessageUntilExplicitlyCancelled() async throws {
        let open = try await Self.launch()
        let draft = try await Self.draft(for: AppScene.alice, in: open)
        Self.type("The final proof.", into: draft, send: false)

        open.window.perform(.newMessage)
        #expect(open.window.newMessage?.pane.people == [AppScene.alice])
        #expect(open.window.newMessage?.composerUnder === draft)
        #expect(draft.textView.string == "The final proof.")
        open.window.closeNewMessage(restoring: true)
        open.window.perform(.newMessage)
        #expect(open.window.newMessage?.pane.people.isEmpty == true)
        #expect(open.window.newMessage?.unaddressed?.composer.textView.string.isEmpty == true)
        #expect(open.scene.transport.count(.post, Self.createRoom) == 0)
        await open.close()
    }

    /// Two sends pressed while the chat is created go into it in order after the first message, and the line typed but
    /// not sent is in the chat's box afterwards with the cursor where it was.
    @Test func sendsDuringTheCreationArriveInOrderAndUnsentTextCarriesOver() async throws {
        let open = try await Self.launch()
        let window = open.window
        let made = try RoomId("!made:fabric.test")
        let draft = try await Self.draft(for: AppScene.alice, in: open)
        let recipient = try #require(window.newMessage?.pane.field.tokens.first?.name)

        Self.type("first", into: draft, send: true)
        await open.scene.settle { open.scene.transport.count(.post, Self.createRoom) == 1 }
        Self.type("second", into: draft, send: true)
        Self.type("third", into: draft, send: true)
        Self.type("still typing", into: draft, send: false)
        let whileCreating = draft.textView.string
        open.scene.transport.answer(.post, Self.createRoom, status: 200, body: #"{"room_id":"\#(made.rawValue)"}"#)
        await open.scene.settle { window.newMessage == nil && open.session.shownRoom == made && window.pane.composer != nil }
        let bodies = await Self.bodies(in: made, of: open, count: 3)
        await open.scene.settle { window.timeline.displayed.count >= 3 }
        let visible = window.timeline.displayed.compactMap { row -> String? in
            guard case .outgoing(let echo) = row.content else { return nil }
            return echo.body?.revealForDisplay()
        }
        let shown = window.header.content?.name
        let box = window.pane.composer?.textView.string
        let cursor = window.pane.composer?.textView.selectedRange()
        await open.close()

        #expect(whileCreating == "still typing")
        #expect(shown == recipient)
        #expect(bodies == ["first", "second", "third"])
        #expect(visible == bodies)
        #expect(box == "still typing")
        #expect(cursor == NSRange(location: 12, length: 0))
    }

    /// The server refuses the chat: the draft stays with the first message, the two pressed sends and the unsent line,
    /// in that order, and the reason; nothing was queued in any room and only the one creation was asked.
    @Test func refusedCreationLosesNothingAndSendsNothing() async throws {
        let open = try await Self.launch()
        let window = open.window
        let draft = try await Self.draft(for: AppScene.alice, in: open)

        Self.type("first", into: draft, send: true)
        await open.scene.settle { open.scene.transport.count(.post, Self.createRoom) == 1 }
        Self.type("second", into: draft, send: true)
        Self.type("third", into: draft, send: true)
        Self.type("still typing", into: draft, send: false)
        open.scene.transport.answer(.post, Self.createRoom, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"refused by the test"}"#)
        await open.scene.settle { draft.notice != nil }
        let lines = draft.textView.string.split(separator: "\n").map(String.init)
        let intents = try await open.scene.intentKinds(of: open.account.key)
        let creations = open.scene.transport.count(.post, Self.createRoom)
        await open.close()

        #expect(lines == ["first", "second", "third", "still typing"])
        #expect(window.newMessage != nil)
        #expect(!intents.contains("sync.sendRoomEvent"))
        #expect(creations == 1)
    }

    /// `POST /createRoom`.
    static let createRoom = "/_matrix/client/v3/createRoom"

    /// A window over one room shared with Alice, its server facts offering room versions, owned by this process, its
    /// wire answering the read-back a creation makes before its request; `createRoom` is held until the test answers.
    private static func launch() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.recordFacts(versions: ["v1.12"], capabilities: RoomCreationCompositionTests.modern, of: account.key)
        }
        await open.waitUntilOwned()
        open.scene.transport.answer(.get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[]}"#)
        return open
    }

    /// New Message's draft composer for `person`, with whom the account has no chat.
    private static func draft(for person: UserId, in open: OpenWindow) async throws -> ComposerController {
        open.window.showNewMessage(to: [person], in: open.session)
        await open.scene.settle { open.window.pane.newConversationComposer != nil }
        return try #require(open.window.pane.newConversationComposer)
    }

    /// Types `text` into `composer` one committed character at a time, then presses Return when `send`.
    private static func type(_ text: String, into composer: ComposerController, send: Bool) {
        for character in text {
            composer.textView.insertText(String(character), replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        if send {
            composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        }
    }

    /// The bodies of `room`'s outgoing messages in order, once there are `count` of them (or at rest).
    private static func bodies(in room: RoomId, of open: OpenWindow, count: Int) async -> [String] {
        let echoes = open.session.surface.echoes
        var bodies: [String] = []
        await open.scene.settle(untilAsync: {
            let items = (try? await echoes.echoes(in: room)) ?? []
            bodies = items.compactMap { item in
                guard case .string(let body)? = item.content["body"] else {
                    return nil
                }
                return body
            }
            return bodies.count >= count
        })
        return bodies
    }
}
