import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Testing

/// Edit in place through the production composition (DESIGN.md C61, Slack's `message-actions/033`): Edit Message opens the
/// message's own box in its row with Cancel and Save, the conversation's box stays live with its draft, and
/// Save records one replacement and takes the editor away with the draft untouched. The box's own typing
/// notices are left out of the commands compared.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EditInPlaceCompositionTests {
    /// With "half a thought" typed in the conversation's box, Edit Message on an own message shows the editor in the
    /// message's row: its box's edge on the text column, its top level with the avatar's, the row as tall as the box
    /// with 8 pt under it; focus in the editor; the box keeps its draft, writes a new message and tints Send.
    /// Save records exactly one replacement of the message; the editor stays over the row with the saved text, read-only,
    /// waiting for the row to show the save, and keeps the focus until it goes. Nothing echoes the edit here, so after
    /// `inlineSaveWait` the editor goes, the row takes its message back as it is, at its own height, and focus returns to
    /// the box, whose draft is still there.
    @Test func editInPlaceKeepsTheDraftAndRecordsOneReplacement() async throws {
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let pane = window.pane
        let composer = try #require(pane.composer)
        composer.textView.insertText("half a thought", replacementRange: NSRange(location: 0, length: 0))
        let index = try #require(window.timeline.displayed.firstIndex { TimelineActionsTests.isOwnMessage($0) })
        let row = window.timeline.displayed[index]
        let table = window.timeline.table
        let restingHeight = table.rect(ofRow: index).height
        let before = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }

        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        let editorView = try #require(window.timeline.inlineEditor)
        table.layoutSubtreeIfNeeded()
        let editing = (
            text: editor.composer.textView.string, selection: editor.composer.textView.selectedRange(), focused: window.window?.firstResponder === editor.composer.textView, row: table.rect(ofRow: index),
            editor: editorView.convert(editorView.bounds, to: table), height: editorView.height(cardHeight: max(table.enclosingScrollView?.frame.height ?? 1, 1)),
            draft: composer.textView.string, mode: composer.model.mode, tinted: pane.composerSurface.sendButton.isTinted
        )
        editor.composer.textView.insertText(" sharp", replacementRange: NSRange(location: editor.composer.textView.string.utf16.count, length: 0))
        let selection = NSRange(location: 4, length: 3)
        editor.composer.textView.setSelectedRange(selection)
        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let retained = pane.inlineEditor === editor && editor.composer.textView.selectedRange() == selection
        editorView.saveButton.performClick(nil)
        await bench.scene.settled { await editor.composer.sendsSettled() }
        let savedAt = bench.scene.time.continuous.now
        let saved = (
            editor: pane.inlineEditor, drawn: window.timeline.inlineEditor === editorView, text: editor.composer.textView.string,
            typing: editor.composer.textView.isEditable, focusedBack: window.window?.firstResponder === composer.textView
        )
        await bench.scene.settle { window.timeline.inlineEditor == nil }
        table.layoutSubtreeIfNeeded()
        let shown = window.timeline.displayed.first { $0.id == row.id }
        let after = (
            drawn: window.timeline.inlineEditor, row: table.rect(ofRow: index).height, shown: shown.flatMap(Self.document(of:)),
            waited: savedAt.duration(to: bench.scene.time.continuous.now), draft: composer.textView.string,
            focusedBack: window.window?.firstResponder === composer.textView
        )
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        let sends = try await bench.commands(of: SendRoomEventCommand.self)
        await bench.close()

        #expect(editing.text == "see you at nine" && editing.focused)
        #expect(editing.selection == NSRange(location: editing.text.utf16.count, length: 0))
        #expect(retained)
        #expect(editing.editor.minX == TimelineRowMetrics.textLeading && editing.editor.minY == editing.row.minY + TimelineRowMetrics.avatarTop)
        #expect(editing.row.height == TimelineRowMetrics.avatarTop + editing.height + 8)
        #expect(editing.draft == "half a thought" && editing.mode == .new && editing.tinted)
        #expect(saved.editor == nil && saved.drawn && saved.text == "see you at nine sharp" && !saved.typing && !saved.focusedBack)
        #expect(after.drawn == nil && after.row == restingHeight && after.waited >= TimelineViewController.inlineSaveWait)
        #expect(after.shown == RichDocument(blocks: [.paragraph([.text("see you at nine")])]))
        #expect(after.draft == "half a thought" && after.focusedBack)
        #expect(rest == .resting)
        #expect(kinds == before + [SendRoomEventCommand.kind.rawValue])
        #expect(sends.count == 1)
        #expect(sends.first?.content["m.relates_to"] == ["rel_type": "m.replace", "event_id": "$own:fabric.test"])
    }

    /// Escape in the editor leaves the message as it was: nothing is recorded, the editor goes, and the box still holds
    /// its draft.
    @Test func escapeInTheEditorRecordsNothingAndKeepsTheDraft() async throws {
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let pane = bench.window.pane
        let composer = try #require(pane.composer)
        composer.textView.insertText("half a thought", replacementRange: NSRange(location: 0, length: 0))
        let row = try #require(bench.window.timeline.displayed.first { TimelineActionsTests.isOwnMessage($0) })
        let before = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }

        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        editor.composer.textView.insertText(" maybe", replacementRange: NSRange(location: 0, length: 0))
        editor.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        await bench.close()

        #expect(pane.inlineEditor == nil && bench.window.timeline.inlineEditor == nil)
        #expect(composer.textView.string == "half a thought")
        #expect(rest == .resting)
        #expect(kinds == before)
    }

    /// Switching between two text destinations must not move Save or expose two Bold buttons.
    @Test func formattingFollowsTheActiveFieldWithoutMovingTheEdit() async throws {
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = try #require(bench.window.window)
        let pane = bench.window.pane
        let draft = try #require(pane.composer)
        let surface = pane.composerSurface
        surface.setFormattingShown(true)
        let row = try #require(bench.window.timeline.displayed.first { TimelineActionsTests.isOwnMessage($0) })
        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let edit = try #require(bench.window.timeline.inlineEditor)
        window.layoutIfNeeded()
        let save = edit.saveButton.convert(edit.saveButton.bounds, to: nil)
        let visible = { (!surface.formattingRow.isHiddenOrHasHiddenAncestor, !edit.formattingRow.isHiddenOrHasHiddenAncestor) }
        let original = visible()
        let field = edit.composer.textView
        let selection = NSRange(location: 4, length: 3)
        field.setSelectedRange(selection)
        window.makeFirstResponder(draft.textView)
        window.layoutIfNeeded()
        let switched = visible()
        let whileTyping = edit.saveButton.convert(edit.saveButton.bounds, to: nil)
        window.makeFirstResponder(field)
        window.layoutIfNeeded()
        let returned = visible()
        let kept = field.selectedRange()
        edit.cancelButton.performClick(nil)
        window.layoutIfNeeded()
        let restored = !surface.formattingRow.isHiddenOrHasHiddenAncestor
        await bench.close()

        #expect(original == (false, true))
        #expect(switched == (true, false))
        #expect(whileTyping == save)
        #expect(returned == original)
        #expect(kept == selection && restored)
    }

    /// Up in the empty box while the newest own message is loaded but scrolled out of view above the list (thirty later
    /// messages from Alice follow it): the list scrolls until the whole edited row shows, so the focused editor, its
    /// bar and Cancel and Save are all in the viewport, as Slack brings the edited message into view. Alice's thirty
    /// messages are unread, so the conversation opens at the first of them, right under the own message (R10): the test
    /// goes to the newest messages first, where the own message lies above the viewport.
    @Test func upBringsAnOwnMessageAboveTheViewportIntoView() async throws {
        let room = try RoomId("!room0:fabric.test")
        let later = (0..<30).map { SceneMessage.text("$later-\($0):fabric.test", in: room, body: "later \($0)", at: 1_700_000_200_000 + Int64($0) * 1_000) }
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine")] + later)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let timeline = window.timeline
        await bench.scene.settle { timeline.displayed.contains { TimelineActionsTests.isOwnMessage($0) } }
        timeline.jumpToLatestRows(nil)
        await bench.scene.settle { timeline.model?.reachesLiveEnd == true && timeline.displayed.contains { TimelineActionsTests.isOwnMessage($0) } }
        _ = await bench.scene.rest()
        let composer = try #require(window.pane.composer)
        let table = timeline.table
        table.layoutSubtreeIfNeeded()
        let index = try #require(timeline.displayed.firstIndex { TimelineActionsTests.isOwnMessage($0) })
        let hidden = !table.visibleRect.intersects(table.rect(ofRow: index))
        let geometry = "row \(table.rect(ofRow: index)) of \(table.bounds) in \(table.visibleRect), \(timeline.displayed.count) rows, index \(index)"

        composer.textView.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let editorView = try #require(timeline.inlineEditor)
        table.layoutSubtreeIfNeeded()
        let shown = (
            editor: editorView.convert(editorView.bounds, to: table), visible: table.visibleRect,
            focused: window.window?.firstResponder === window.pane.inlineEditor?.composer.textView
        )
        await bench.close()

        #expect(hidden, "\(geometry)")
        #expect(shown.focused)
        #expect(shown.visible.insetBy(dx: -0.5, dy: -0.5).contains(shown.editor), "editor \(shown.editor) outside \(shown.visible)")
    }

    /// Up right after sending, with the list following the newest message: the newest row grows downward by the editor's
    /// box, and the list keeps following it, so the box's Cancel and Save stay in view; when the edit takes
    /// a second line the row grows again and still ends inside the viewport, with the list still at its end.
    @Test func upAtTheLiveEdgeKeepsTheGrowingRowInView() async throws {
        let bench = try await WindowBench.launch(
            rooms: 1, messages: 30, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine", at: 1_700_000_200_000)])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let timeline = window.timeline
        let composer = try #require(window.pane.composer)
        let table = timeline.table
        table.layoutSubtreeIfNeeded()
        let index = try #require(timeline.displayed.lastIndex { TimelineActionsTests.isOwnMessage($0) })
        let resting = table.rect(ofRow: index).height
        let scrolls = table.bounds.height > table.visibleRect.height

        composer.textView.doCommand(by: #selector(NSResponder.moveUp(_:)))
        let editor = try #require(window.pane.inlineEditor)
        table.layoutSubtreeIfNeeded()
        let opened = (row: table.rect(ofRow: index), visible: table.visibleRect, end: table.bounds.height)
        editor.composer.textView.insertText("\nand a second line", replacementRange: NSRange(location: editor.composer.textView.string.utf16.count, length: 0))
        table.layoutSubtreeIfNeeded()
        let grown = (row: table.rect(ofRow: index), visible: table.visibleRect, end: table.bounds.height)
        await bench.close()

        #expect(scrolls)
        #expect(opened.row.height > resting && grown.row.height > opened.row.height)
        #expect(opened.row.maxY <= opened.visible.maxY + 0.5 && opened.visible.maxY >= opened.end - 2, "\(opened)")
        #expect(grown.row.maxY <= grown.visible.maxY + 0.5 && grown.visible.maxY >= grown.end - 2, "\(grown)")
    }

    /// Resizing the window while editing keeps the focus in the editor: the rows are prepared again for the appearance
    /// and measured again at the new width, the edited row leaves the list for a moment and comes back, and the editor
    /// takes the keyboard focus back with it, so typing still goes into the edit.
    @Test func resizingTheWindowKeepsTheFocusInTheEditor() async throws {
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let pane = window.pane
        let shell = try #require(window.window)
        let row = try #require(window.timeline.displayed.last { TimelineActionsTests.isOwnMessage($0) })
        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        _ = await bench.scene.rest()
        let opened = shell.firstResponder === editor.composer.textView

        shell.appearance = NSAppearance(named: .aqua)
        shell.setFrame(NSRect(origin: shell.frame.origin, size: NSSize(width: shell.frame.width + 160, height: shell.frame.height + 100)), display: false)
        shell.layoutIfNeeded()
        _ = await bench.scene.rest()
        let after = (focused: shell.firstResponder === editor.composer.textView, shown: !editor.view.isHiddenOrHasHiddenAncestor, drawn: editor.view.textFocused)
        await bench.close()

        #expect(opened)
        #expect(after.shown && after.focused && after.drawn, "\(after)")
    }

    /// The editor covers a cached row while the window narrows. Cancel must redraw that row at the new width.
    @Test func cancellingAfterAResizeRewrapsTheCoveredMessage() async throws {
        let text = String(repeating: "Please review these changes before Thursday. ", count: 3)
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: text)])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let window = bench.window
        let shell = try #require(window.window)
        let timeline = window.timeline
        let index = try #require(timeline.displayed.lastIndex { TimelineActionsTests.isOwnMessage($0) })
        let row = timeline.displayed[index]
        func messageFrame() -> NSRect? {
            let view = timeline.table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView
            return view?.partsInWindow.first { $0.name == "text" }?.frame
        }
        let before = try #require(messageFrame())
        window.pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let editor = try #require(window.pane.inlineEditor)
        _ = await bench.scene.rest()
        shell.setContentSize(NSSize(width: 520, height: 520))
        shell.layoutIfNeeded()
        _ = await bench.scene.rest()
        editor.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        _ = await bench.scene.rest()
        shell.layoutIfNeeded()
        let after = try #require(messageFrame())
        let visible = timeline.view.convert(timeline.view.bounds, to: nil)
        await bench.close()
        #expect(after.maxX <= visible.maxX)
        #expect(after.width < before.width && after.height > before.height)
    }

    /// The text a message row shows; nil for any other row.
    static func document(of item: TimelineItem) -> RichDocument? {
        guard case .message(let message) = item.content else {
            return nil
        }
        return message.document
    }
}
