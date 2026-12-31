import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

/// How long an edit in place lives, through the production composition (DESIGN.md C61): Cancel ends it with nothing
/// recorded; a room switch keeps an edit with typed changes and brings it back, and ends an untouched one; a bar in the
/// composer's place ends it; a message removed by the server ends it; Return on an emptied edit asks to delete the
/// message; the thread card's Up and Edit edit its own replies in the card; opening another thread keeps a typed edit
/// of the first and ends an untouched one; an account that leaves takes its kept edits with it. The box's own typing
/// notices are left out of the commands compared.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EditLifetimeCompositionTests {
    /// The own message the conversation edits.
    static let own = try! EventId("$own:fabric.test")

    static func ownRow(in bench: WindowBench) throws -> TimelineItem {
        try #require(bench.window.timeline.displayed.first { $0.id == .item(.event(own)) })
    }

    /// Cancel under the box ends the edit with nothing recorded: the editor goes from the row and from the message's
    /// accessibility parts, the box keeps its draft and takes the focus back. While the edit is open VoiceOver finds the
    /// editor as the last part of the edited message's element, though it floats over the row outside the table.
    @Test func cancelEndsTheEditAndVoiceOverFindsTheEditorInItsMessage() async throws {
        let bench = try await WindowBench.launch(
            rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")],
            state: [0: [PinsCompositionTests.pins(#"["$own:fabric.test"]"#)]])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let pane = window.pane
        let composer = try #require(pane.composer)
        composer.textView.insertText("half a thought", replacementRange: NSRange(location: 0, length: 0))
        let table = window.timeline.table
        let index = try #require(window.timeline.displayed.firstIndex { $0.id == .item(.event(Self.own)) })
        let before = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        let item = try Self.ownRow(in: bench)
        let attribution = TimelineRowMetrics.lead(of: item)
        try #require(attribution > 0)
        pane.perform(.edit, on: item, in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        editor.composer.textView.insertText(" maybe", replacementRange: NSRange(location: 0, length: 0))
        table.layoutSubtreeIfNeeded()
        let editTop = table.convert(editor.view.bounds, from: editor.view).minY - table.rect(ofRow: index).minY
        #expect(editTop >= attribution + TimelineRowMetrics.avatarTop)
        let message = try #require((table.view(atColumn: 0, row: index, makeIfNecessary: false) as? TimelineRowCell)?.element)
        let parts = message.accessibilityChildren() ?? []
        let parent = editor.view.accessibilityParent() as AnyObject?

        editor.view.cancelButton.performClick(nil)
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        let after = (
            editor: pane.inlineEditor, drawn: window.timeline.inlineEditor, listed: (message.accessibilityChildren() ?? []).contains { ($0 as AnyObject) === editor.view },
            focused: window.window?.firstResponder === composer.textView, draft: composer.textView.string
        )
        await bench.close()

        #expect((parts.last as AnyObject?) === editor.view, "\(parts)")
        #expect(parent === message)
        #expect(after.editor == nil && after.drawn == nil && !after.listed)
        #expect(after.focused && after.draft == "half a thought")
        #expect(rest == .resting)
        #expect(kinds == before)
    }

    /// Leaving the room with typed changes in an edit keeps the edit: it goes from the list while the other room shows and
    /// comes back with its text in its row once the room shows again. An untouched edit ends with the room switch and
    /// does not come back. Nothing is recorded either way.
    @Test func roomSwitchKeepsATypedEditAndEndsAnUntouchedOne() async throws {
        let bench = try await WindowBench.launch(rooms: 2, messages: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")])
        let rooms = bench.open.rooms
        try await bench.open.showRoomWithRows(rooms[0])
        let pane = bench.window.pane
        let key = bench.open.timelineKey
        let before = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        pane.perform(.edit, on: try Self.ownRow(in: bench), in: key)
        let typed = try #require(pane.inlineEditor)
        typed.composer.textView.insertText(" sharp", replacementRange: NSRange(location: typed.composer.textView.string.utf16.count, length: 0))

        try await bench.open.showRoomWithRows(rooms[1])
        let away = (editor: pane.inlineEditor, drawn: bench.window.timeline.inlineEditor, kept: pane.timeline.parkedEdits[key] != nil)
        try await bench.open.showRoomWithRows(rooms[0])
        await bench.scene.settle { pane.inlineEditor != nil }
        let back = (editor: pane.inlineEditor, drawn: bench.window.timeline.inlineEditor, text: pane.inlineEditor?.composer.textView.string)
        back.editor?.cancel()
        pane.perform(.edit, on: try Self.ownRow(in: bench), in: bench.open.timelineKey)
        try await bench.open.showRoomWithRows(rooms[1])
        try await bench.open.showRoomWithRows(rooms[0])
        let untouched = (editor: pane.inlineEditor, kept: pane.timeline.parkedEdits[key] != nil)
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        await bench.close()

        #expect(away.editor == nil && away.drawn == nil && away.kept)
        #expect(back.editor === typed && back.drawn === typed.view && back.text == "see you at nine sharp")
        #expect(untouched.editor == nil && untouched.kept == false)
        #expect(rest == .resting)
        #expect(kinds == before)
    }

    /// A message being corrected can be the very one with its thread open.
    /// Closing the panel or glancing at Unreads must not create an unrelated draft.
    @Test(arguments: [true, false])
    func closeThreadWhileCorrectingTheOriginalMessage(threadFirst: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "atnine sharp")])
        let controller = open.window
        let shell = try #require(controller.window as? ShellWindow)
        SearchWindowTests.resize(shell, to: NSSize(width: 1320, height: 840))
        try await open.showRoomWithRows(open.rooms[0])
        let draft = try #require(controller.pane.composer)
        await open.scene.settle { draft.draftRestored }
        if threadFirst {
            controller.openThread(Self.own, in: open.timelineKey)
            await open.scene.settle { controller.threadCard.composer?.draftRestored == true }
        }
        let row = try #require(controller.timeline.displayed.first { $0.id == .item(.event(Self.own)) })
        controller.pane.perform(.edit, on: row, in: open.timelineKey)
        let field = try #require(controller.pane.inlineEditor?.composer.textView)
        field.setSelectedRange(NSRange(location: 2, length: 0))
        try #require(shell.firstResponder === field)
        if !threadFirst {
            controller.openThread(Self.own, in: open.timelineKey)
            await open.scene.settle { controller.threadCard.composer?.draftRestored == true }
            try #require(shell.firstResponder === controller.threadCard.composer?.textView)
        }
        controller.closeThread()
        #expect(shell.firstResponder === field)
        let space = try ComposerFocusRealWindowTests.key(" ", shell, code: 49)
        if threadFirst { shell.sendEvent(space) }
        let all = try #require(ConversationMenuTests.key("a", [.command, .shift], in: shell))
        try #require(shell.performKeyEquivalent(with: all))
        let list = try #require(controller.unreadsList)
        try #require(shell.firstResponder === list.keyboardTarget)
        if threadFirst { shell.sendEvent(try ComposerFocusRealWindowTests.key("\u{1b}", shell, code: 53)) }
        else { shell.sendEvent(space) } // The first correction comes directly from the list.
        #expect(shell.firstResponder === field && field.string == "at nine sharp")
        field.setSelectedRange(NSRange(location: 3, length: 4))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("1", shell, code: 18))
        #expect(shell.firstResponder === field && field.string == "at 1 sharp")
        #expect(draft.textView.string.isEmpty)
        await open.close()
    }

    /// The selection in a parked edit and the unrelated draft below it both survive the detour.
    /// Keys queued by Back belong to the field the person was using, even when both fields have text.
    @Test(arguments: [true, false])
    func backResumesTheOriginalField(editing: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")])
        try await open.showRoomWithRows(open.rooms[0])
        let shell = try #require(open.window.window as? ShellWindow)
        let draft = try #require(open.window.pane.composer)
        await open.scene.settle { draft.draftRestored }
        draft.textView.insertText("cp", replacementRange: NSRange(location: 0, length: 0))
        draft.textView.setSelectedRange(NSRange(location: 1, length: 0))
        let editor = try Self.editWithChanges(Self.own, in: open)
        let field = editor.composer.textView
        field.setSelectedRange((field.string as NSString).range(of: "nine"))
        if !editing { try #require(shell.makeFirstResponder(draft.textView)) }
        try #require(shell.firstResponder === (editing ? field : draft.textView))
        try await open.showRoomWithRows(open.rooms[1])
        let away = try #require(open.window.pane.composer)
        try #require(shell.makeFirstResponder(away.textView))

        open.window.perform(.back)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("a", shell, code: 0))
        await open.scene.settle {
            open.window.pane.inlineEditor === editor && shell.returningComposer == nil && open.window.pane.composer?.draftRestored == true
        }
        let focus = shell.firstResponder === (editing ? field : open.window.pane.composer?.textView)
        let text = (field.string, open.window.pane.composer?.textView.string, away.textView.string)
        await open.close()

        #expect(focus)
        #expect(text.0 == (editing ? "see you at a sharp" : "see you at nine sharp"))
        #expect(text.1 == (editing ? "cp" : "cap"))
        #expect(text.2.isEmpty)
    }

    /// A bar taking the composer's place (the account left, was removed, or was invited back) ends the edit: the account
    /// can't send there, so a save could only fail.
    @Test func aBarInTheComposersPlaceEndsTheEdit() async throws {
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let pane = bench.window.pane
        pane.perform(.edit, on: try Self.ownRow(in: bench), in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        editor.composer.textView.insertText(" sharp", replacementRange: NSRange(location: 0, length: 0))

        pane.showStanding(RoomStandingBar.content(of: .invited(.open(nil))))
        let ended = (editor: pane.inlineEditor, drawn: bench.window.timeline.inlineEditor, kept: pane.timeline.parkedEdits[bench.open.timelineKey] != nil)
        await bench.close()

        #expect(ended.editor == nil && ended.drawn == nil && ended.kept == false)
    }

    /// Return on an edit whose text was emptied asks the window's Delete question about the message, as Slack does, and
    /// records no empty replacement; declined, the edit stays open.
    @Test func emptiedEditAsksTheWindowToDeleteTheMessage() async throws {
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let pane = bench.window.pane
        bench.scene.prompts.confirmation = .cancelled
        let before = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        pane.perform(.edit, on: try Self.ownRow(in: bench), in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        editor.composer.textView.selectAll(nil)
        editor.composer.textView.deleteBackward(nil)

        editor.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        let open = pane.inlineEditor
        await bench.close()

        #expect(bench.scene.prompts.confirmations.map(\.confirmTitle) == [MessageConfirmationWords.delete.confirm])
        #expect(rest == .resting)
        #expect(kinds == before)
        #expect(open === editor)
    }

    /// The server removing the edited message ends the edit, so Save can never send an `m.replace` of a removed event.
    @Test func removedMessageEndsTheEdit() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")]) { scene, _ in
            scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: #"{"next_batch":"s1"}"#)
            // Keep the second poll open until the editor is on screen and the removal arrives.
            scene.transport.hold(.get, TimelineActionsTests.syncPath)
        }
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.scene.transport.requests(.get, TimelineActionsTests.syncPath).contains { $0.query("since") == "s1" } }
        let pane = open.window.pane
        let row = try #require(open.window.timeline.displayed.first { $0.id == .item(.event(Self.own)) })
        pane.perform(.edit, on: row, in: open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        editor.composer.textView.insertText(" sharp", replacementRange: NSRange(location: 0, length: 0))

        open.scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: Self.redactionResponse(of: Self.own, in: open.rooms[0]))
        await open.scene.settle { open.window.timeline.model?.hidesRemovedMessage(Self.own) == true }
        let removed = open.window.timeline.model?.hidesRemovedMessage(Self.own) == true
        let after = (editor: pane.inlineEditor, drawn: open.window.timeline.inlineEditor)
        await open.close()

        #expect(removed)
        #expect(after.editor == nil && after.drawn == nil)
    }

    /// A saved edit's editor stays over its row as it was saved until the row shows the save, and goes in the update that
    /// brings it, before `inlineSaveWait` passes: the row goes from the editor to the saved text, never back to the old
    /// text first (Slack's edit closes onto the saved message). The wire holds the poll from s1 until the edit is there to
    /// answer it, as a server's long poll waits for news, so the edit arrives without sync's spacing of empty polls.
    @Test func savedEditorGoesInTheUpdateThatBringsTheSave() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")]) { scene, _ in
            scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: #"{"next_batch":"s1"}"#)
            scene.transport.hold(.get, TimelineActionsTests.syncPath)
        }
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.scene.transport.requests(.get, TimelineActionsTests.syncPath).contains { $0.query("since") == "s1" } }
        let pane = open.window.pane
        let row = try #require(open.window.timeline.displayed.first { $0.id == .item(.event(Self.own)) })
        pane.perform(.edit, on: row, in: open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        let text = editor.composer.textView
        text.insertText(" sharp", replacementRange: NSRange(location: text.string.utf16.count, length: 0))

        editor.view.saveButton.performClick(nil)
        await open.scene.settled { await editor.composer.sendsSettled() }
        let savedAt = open.scene.time.continuous.now
        let held = (drawn: open.window.timeline.inlineEditor === editor.view, shown: Self.shown(Self.own, in: open))
        open.scene.transport.answerOnce(.get, TimelineActionsTests.syncPath, status: 200, body: Self.editResponse(of: Self.own, in: open.rooms[0], body: "see you at nine sharp"))
        await open.scene.settle { open.window.timeline.inlineEditor == nil }
        let after = (shown: Self.shown(Self.own, in: open), waited: savedAt.duration(to: open.scene.time.continuous.now))
        await open.close()

        #expect(held.drawn && held.shown == RichDocument(blocks: [.paragraph([.text("see you at nine")])]))
        #expect(after.shown == RichDocument(blocks: [.paragraph([.text("see you at nine sharp")])]))
        #expect(after.waited < TimelineViewController.inlineSaveWait)
    }

    /// Before the save has returned and while it waits for a new row, new typing goes
    /// to the same conversation's draft. A second Return alone must not send that draft.
    @Test(arguments: [false, true], [false, true])
    func typingImmediatelyAfterAnEditKeepsTheFirstLetter(recorded: Bool, secondReturn: Bool) async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")])
        try await open.showRoomWithRows(open.rooms[0])
        let shell = try #require(open.window.window as? ShellWindow)
        let draft = try #require(open.window.pane.composer)
        await open.scene.settle { draft.draftRestored }
        draft.textView.insertText("cp", replacementRange: NSRange(location: 0, length: 0))
        draft.textView.setSelectedRange(NSRange(location: 1, length: 0))
        let editor = try Self.editWithChanges(Self.own, in: open)
        let key = try ComposerFocusRealWindowTests.key("a", shell, code: 0)
        let enter = try ComposerFocusRealWindowTests.key("\r", shell, code: 36)

        editor.save()
        if recorded { await open.scene.settled { await editor.composer.sendsSettled() } }
        let held = !editor.composer.textView.isEditable && shell.firstResponder === editor.composer.textView
        if secondReturn { shell.sendEvent(enter) }
        let untouched = draft.textView.string
        shell.sendEvent(key)
        let result = (draft.textView.string, shell.firstResponder === draft.textView, editor.composer.textView.string)
        await open.scene.settled { await editor.composer.sendsSettled() }
        await open.close()

        #expect(held)
        #expect(untouched == "cp")
        #expect(result.0 == "cap" && result.1)
        #expect(result.2 == "see you at nine sharp")
    }

    @Test func theKeysHeldAfterUpContinueInTheEditorItOpens() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")])
        try await open.showRoomWithRows(open.rooms[0])
        let window = try #require(open.window.window)
        let draft = try #require(open.window.pane.composer)
        await open.scene.settle { draft.draftRestored }
        let field = draft.textView
        window.makeFirstResponder(field)
        field.holdKeys()
        field.doCommand(by: #selector(NSResponder.moveUp(_:)))
        field.insertText(" sharp", replacementRange: NSRange(location: NSNotFound, length: 0))
        field.typeHeldKeys()
        let editor = open.window.pane.inlineEditor?.composer.textView
        let result = (field.string, editor?.string, window.firstResponder === editor)
        await open.close()

        #expect(result.0.isEmpty && result.1 == "see you at nine sharp" && result.2)
    }

    /// A formatting key can arrive before the first character of the next message.
    @Test func boldImmediatelyAfterAnEditAppliesToTheNewDraft() async throws {
        let open = try await OpenWindow.launch(rooms: 1, extra: [TimelineActionsTests.own(Self.own.rawValue, body: "see you at nine")])
        try await open.showRoomWithRows(open.rooms[0])
        let shell = try #require(open.window.window as? ShellWindow)
        let draft = try #require(open.window.pane.composer)
        await open.scene.settle { draft.draftRestored }
        let editor = try Self.editWithChanges(Self.own, in: open)
        let bold = try ComposerFocusRealWindowTests.key("b", shell, modifiers: .command, code: 11)
        let letter = try ComposerFocusRealWindowTests.key("k", shell, code: 40)

        editor.save()
        let accepted = shell.performKeyEquivalent(with: bold)
        shell.sendEvent(letter)
        let result = draft.textView.document
        await open.scene.settled { await editor.composer.sendsSettled() }
        await open.close()

        #expect(accepted)
        #expect(result == RichDocument(blocks: [.paragraph([.styled(.bold, [.text("k")])])]))
    }

    /// Command-V can arrive before the reply's edited row is ready. Use only the thread's draft.
    @Test func pasteImmediatelyAfterSavingAReplyStaysInTheThread() async throws {
        let open = try await Self.launchThreads()
        await Self.openThread(0, in: open)
        let shell = try #require(open.window.window as? ShellWindow)
        let card = open.window.threadCard
        let reply = try #require(card.composer)
        let channel = try #require(open.window.pane.composer)
        await open.scene.settle { reply.draftRestored }
        let board = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        try #require(board.setString("blue pigment", forType: .string))
        reply.textView.pasteboardForReading = { board }
        channel.textView.pasteboardForReading = { board }
        let row = try #require(card.timeline.displayed.first { $0.id == .item(.event(Self.mine[0])) })
        card.timeline.perform(.edit, on: row)
        let editor = try #require(card.inlineEditor)
        let text = editor.composer.textView
        text.pasteboardForReading = { board }
        text.insertText(" revised", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        let paste = try ComposerFocusRealWindowTests.key("v", shell, modifiers: .command, code: 9)

        editor.save()
        let accepted = shell.performKeyEquivalent(with: paste)
        let result = (reply.textView.string, channel.textView.string, shell.firstResponder === reply.textView)
        await open.scene.settled { await editor.composer.sendsSettled() }
        await open.close()

        #expect(accepted)
        #expect(result.0 == "blue pigment")
        #expect(result.1.isEmpty)
        #expect(result.2)
    }

    /// The text the row of `event` shows; nil while it shows no message.
    static func shown(_ event: EventId, in open: OpenWindow) -> RichDocument? {
        guard let item = open.window.timeline.displayed.first(where: { $0.id == .item(.event(event)) }), case .message(let message) = item.content else {
            return nil
        }
        return message.document
    }

    /// A sync answer that brings the account's edit of `event` in `room`: an `m.replace` whose new text is `body`.
    static func editResponse(of event: EventId, in room: RoomId, body: String) -> String {
        let edit =
            #"{"event_id":"$edit:fabric.test","type":"m.room.message","sender":"\#(AppScene.me.rawValue)","origin_server_ts":1700000500000,"content":{"msgtype":"m.text","body":"* \#(body)","m.new_content":{"msgtype":"m.text","body":"\#(body)"},"m.relates_to":{"rel_type":"m.replace","event_id":"\#(event.rawValue)"}}}"#
        return #"{"next_batch":"s2","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(edit)],"limited":false}}}}}"#
    }

    /// A `/sync` answer whose `room` timeline holds the account's own removal of `event`.
    static func redactionResponse(of event: EventId, in room: RoomId) -> String {
        let redaction =
            #"{"event_id":"$redaction:fabric.test","type":"m.room.redaction","sender":"\#(AppScene.me.rawValue)","origin_server_ts":1700000500000,"redacts":"\#(event.rawValue)","content":{"redacts":"\#(event.rawValue)"}}"#
        return #"{"next_batch":"s2","rooms":{"join":{"\#(room.rawValue)":{"timeline":{"events":[\#(redaction)],"limited":false}}}}}"#
    }

    /// Two threads in the first room, each Alice's root with one reply of the account's own.
    static let roots = [try! EventId("$rootA:fabric.test"), try! EventId("$rootB:fabric.test")]
    /// The account's reply in each thread.
    static let mine = [try! EventId("$mineA:fabric.test"), try! EventId("$mineB:fabric.test")]

    /// Launches over one room holding the two threads, placed in their threads' order as the sync engine places live
    /// replies, and shows the room.
    static func launchThreads() async throws -> OpenWindow {
        let room = try RoomId("!room0:fabric.test")
        var messages = roots.enumerated().map { index, root in
            SceneMessage.text(root.rawValue, in: room, body: "topic \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
        for (index, (root, reply)) in zip(roots, mine).enumerated() {
            messages.append(
                SceneMessage(
                    room: room, id: reply.rawValue, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"my reply \#(index)","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#,
                    timestamp: 1_700_000_200_000 + Int64(index) * 1_000, sender: AppScene.me))
        }
        let open = try await OpenWindow.launch(rooms: 1, extra: messages) { scene, account in
            let live = zip(mine, roots).map { ThreadLiveReply(event: $0, root: $1) }
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive(live, batch: batch, in: &txn)
            }
        }
        try await open.showRoomWithRows(open.rooms[0])
        return open
    }

    /// Opens the thread of `roots[index]` in the card and waits for the account's reply in it.
    static func openThread(_ index: Int, in open: OpenWindow) async {
        open.window.openThread(roots[index], in: open.timelineKey)
        await open.scene.settle { open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(mine[index])) } }
    }

    /// In the thread card, Up in the empty box edits the account's newest reply of the thread in the card, never in the
    /// conversation; after Cancel, the card's Edit on that reply's row edits it in the card too.
    @Test func threadCardUpAndEditEditTheCardsOwnReply() async throws {
        let open = try await Self.launchThreads()
        await Self.openThread(0, in: open)
        let card = open.window.threadCard
        let composer = try #require(card.composer)

        composer.textView.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let fromUp = (card: card.inlineEditor?.message.event, pane: open.window.pane.inlineEditor, drawn: card.timeline.inlineEditor != nil)
        card.inlineEditor?.cancel()
        let row = try #require(card.timeline.displayed.first { $0.id == .item(.event(Self.mine[0])) })
        card.timeline.perform(.edit, on: row)
        let fromEdit = (card: card.inlineEditor?.message.event, pane: open.window.pane.inlineEditor, drawn: card.timeline.inlineEditor != nil)
        await open.close()

        #expect(fromUp.card == Self.mine[0] && fromUp.pane == nil && fromUp.drawn)
        #expect(fromEdit.card == Self.mine[0] && fromEdit.pane == nil && fromEdit.drawn)
    }

    /// Opening another thread in the card ends an untouched edit of the first thread's reply (none comes back when the
    /// first thread opens again), and keeps an edit with typed changes, which comes back with its text, beside the card's
    /// new composer, when the first thread opens again.
    @Test func anotherThreadEndsAnUntouchedEditAndKeepsATypedOne() async throws {
        let open = try await Self.launchThreads()
        let card = open.window.threadCard
        await Self.openThread(0, in: open)
        let row = try #require(card.timeline.displayed.first { $0.id == .item(.event(Self.mine[0])) })
        card.timeline.perform(.edit, on: row)

        await Self.openThread(1, in: open)
        let untouchedAway = (editor: card.inlineEditor, drawn: card.timeline.inlineEditor)
        await Self.openThread(0, in: open)
        let untouchedBack = card.inlineEditor
        let again = try #require(card.timeline.displayed.first { $0.id == .item(.event(Self.mine[0])) })
        card.timeline.perform(.edit, on: again)
        let typed = try #require(card.inlineEditor)
        typed.composer.textView.insertText(" sharp", replacementRange: NSRange(location: typed.composer.textView.string.utf16.count, length: 0))
        await Self.openThread(1, in: open)
        let typedAway = (editor: card.inlineEditor, drawn: card.timeline.inlineEditor)
        await Self.openThread(0, in: open)
        await open.scene.settle { card.inlineEditor != nil }
        let typedBack = (editor: card.inlineEditor, drawn: card.timeline.inlineEditor, text: card.inlineEditor?.composer.textView.string)
        await open.close()

        #expect(untouchedAway.editor == nil && untouchedAway.drawn == nil && untouchedBack == nil)
        #expect(typedAway.editor == nil && typedAway.drawn == nil)
        #expect(typedBack.editor === typed && typedBack.drawn === typed.view && typedBack.text == "my reply 0 sharp")
    }

    /// The second account's own messages, one in each of its rooms.
    static let secondOwn = [try! EventId("$second0:fabric.test"), try! EventId("$second1:fabric.test")]

    /// Launches over the first account's two rooms, the first holding its own message, and the second account (the same
    /// user on another device) with its two rooms, each holding one of its own messages.
    static func launchTwoAccounts() async throws -> OpenWindow {
        let others = WindowAccountSwitchTests.others
        return try await OpenWindow.launch(rooms: 2, extra: [TimelineActionsTests.own(own.rawValue, body: "see you at nine")]) { scene, _ in
            let second = try await scene.signInSecondAccount()
            try await scene.join(others.enumerated().map { SceneRoom(room: $0.element, name: "Other \($0.offset)") }, in: second.key)
            try await scene.sync(
                zip(others, secondOwn).map { SceneMessage.ownText($1.rawValue, in: $0, body: "from the second account", at: 1_700_000_200_000) }, in: second.key)
        }
    }

    /// Edits the shown own message `event` in place in the pane and types " sharp" at its end.
    static func editWithChanges(_ event: EventId, in open: OpenWindow) throws -> InlineEditor {
        let pane = open.window.pane
        let row = try #require(open.window.timeline.displayed.first { $0.id == .item(.event(event)) })
        pane.perform(.edit, on: row, in: open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        let text = editor.composer.textView
        text.insertText(" sharp", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        return editor
    }

    /// An account that leaves takes its edits in place with it (DESIGN.md 3.19): the second account keeps an edit with
    /// typed changes while its other room shows and has another open there when it is removed. Neither is kept after the
    /// departure, so neither holds the departed session's sender or comes back if the account signs in again; the first
    /// account's edit, kept while the second account showed, comes back once the window shows the first account again.
    @Test func aLeavingAccountTakesItsEditsAndTheOtherAccountKeepsItsOwn() async throws {
        let open = try await Self.launchTwoAccounts()
        let window = open.window
        let pane = window.pane
        let others = WindowAccountSwitchTests.others
        try await open.showRoomWithRows(open.rooms[0])
        let firstKey = open.timelineKey
        let firstEdit = try Self.editWithChanges(Self.own, in: open)
        window.navigate(to: .room(AppScene.secondAccount, .room(others[0]), via: []))
        await open.scene.settle {
            window.session?.surface.key == AppScene.secondAccount && window.timeline.displayed.contains { $0.id == .item(.event(Self.secondOwn[0])) }
        }
        let second = try #require(window.session)
        let keptKey = open.timelineKey
        _ = try Self.editWithChanges(Self.secondOwn[0], in: open)
        second.open(others[1], origin: .keyboard)
        await open.scene.settle { window.timeline.displayed.contains { $0.id == .item(.event(Self.secondOwn[1])) } }
        let openKey = open.timelineKey
        _ = try Self.editWithChanges(Self.secondOwn[1], in: open)
        let before = (first: pane.timeline.parkedEdits[firstKey] != nil, kept: pane.timeline.parkedEdits[keptKey] != nil)

        try await SignedOutAccountCompositionTests.retireTheSecondAccount(in: open)
        await open.scene.settle { window.session?.surface.key == open.account.key }
        let after = (kept: pane.timeline.parkedEdits[keptKey] != nil, open: pane.timeline.parkedEdits[openKey] != nil)
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { pane.inlineEditor != nil }
        let back = pane.inlineEditor
        await open.close()

        #expect(before == (true, true))
        #expect(after == (false, false))
        #expect(back === firstEdit && firstEdit.composer.textView.string == "see you at nine sharp")
    }

    /// The formatting bar is one choice for the window's boxes, the conversation's and the thread's, kept in the window's
    /// preferences: Aa in the conversation's box expands the bar in the thread's too and stores the choice, and a window
    /// built again over new parts with the same preferences (a relaunch) starts with the bar expanded. The preferences in
    /// the app's user defaults keep it across a new reading of them, collapsed until expanded.
    @Test func formattingBarChoiceIsTheWindowsAndOutlivesIt() async throws {
        let bench = try await WindowBench.launch(rooms: 1, messages: 1)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let conversation = window.pane.composerSurface
        let thread = window.threadCard.composerSurface
        let started = (conversation.formattingShown, thread.formattingShown, window.parts.preferences.formattingBarShown)
        let defaults = try #require(UserDefaults(suiteName: try TestScratch.newDefaultsDomain(named: "formatting")))

        conversation.formattingButton.performClick(nil)
        let expanded = (conversation.formattingShown, thread.formattingShown, window.parts.preferences.formattingBarShown)
        let relaunched = MainWindowController(parts: Self.relaunchedParts(window.parts))
        let afterRelaunch = relaunched.pane.composerSurface.formattingShown
        let stored = DefaultsWindowPreferences(defaults: defaults)
        let fresh = stored.formattingBarShown
        stored.formattingBarShown = true
        let reread = DefaultsWindowPreferences(defaults: defaults).formattingBarShown
        relaunched.close()
        await bench.close()

        #expect(conversation.formatting === thread.formatting)
        #expect(started == (false, false, false))
        #expect(expanded == (true, true, true))
        #expect(afterRelaunch)
        #expect(!fresh && reread)
    }
    /// Every window of the app follows the one formatting bar choice at once: Aa in one window's box shows the bar in a
    /// second window's boxes too, the conversation's and the thread's, without either window being built again.
    @Test func formattingBarChoiceIsSharedByEveryWindowOfTheApp() async throws {
        let bench = try await WindowBench.launch(rooms: 1, messages: 1)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let second = MainWindowController(parts: window.parts)
        let before = (second.pane.composerSurface.formattingShown, second.threadCard.composerSurface.formattingShown)

        window.pane.composerSurface.formattingButton.performClick(nil)
        let after = (second.pane.composerSurface.formattingShown, second.threadCard.composerSurface.formattingShown)
        second.close()
        await bench.close()

        #expect(before == (false, false))
        #expect(after == (true, true))
    }

    /// Parts as a relaunch builds them: every part as `parts` has it, the formatting bar choice read again from the same
    /// preferences.
    static func relaunchedParts(_ parts: InterfaceParts) -> InterfaceParts {
        InterfaceParts(
            frames: parts.frames, presentation: parts.presentation, exporter: parts.exporter, chooser: parts.chooser, activator: parts.activator,
            recording: parts.recording, time: parts.time, clock: parts.clock, locale: parts.locale, webSessions: parts.webSessions,
            prompts: parts.prompts, preferences: parts.preferences, calls: parts.calls, systemSettings: parts.systemSettings,
            timeZone: parts.timeZone, conversations: parts.conversations, appActivity: parts.appActivity, poster: parts.poster,
            agentHelperPath: parts.agentHelperPath, echoClock: parts.echoClock, displayOptions: parts.displayOptions, sounds: parts.sounds,
            capture: parts.capture, links: parts.links)
    }
}
