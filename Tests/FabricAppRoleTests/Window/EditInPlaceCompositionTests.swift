import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// Edit in place through the production composition (DESIGN.md C61, Slack's `composer/047`): Edit Message opens the
/// message's own small box in its row with Cancel and Save Changes, the conversation's box stays live with its draft, and
/// Save Changes records one replacement and takes the editor away with the draft untouched. The box's own typing
/// notices are left out of the commands compared.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct EditInPlaceCompositionTests {
    /// With "half a thought" typed in the conversation's box, Edit Message on an own message shows the editor in the
    /// message's row: in the text column, from 2 pt above the avatar's top, the row as tall as the editor and its
    /// buttons with 10 pt under them; focus in the editor; the box keeps its draft, writes a new message and tints Send.
    /// Save Changes records exactly one replacement of the message, the editor goes, the row takes its own height back,
    /// focus returns to the box, and the draft is still there.
    @Test func editInPlaceKeepsTheDraftAndRecordsOneReplacement() async throws {
        // Arrange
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

        // Act
        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        let editorView = try #require(window.timeline.inlineEditor)
        table.layoutSubtreeIfNeeded()
        let editing = (
            text: editor.composer.textView.string, focused: window.window?.firstResponder === editor.composer.textView, row: table.rect(ofRow: index),
            editor: editorView.convert(editorView.bounds, to: table), height: editorView.height(cardHeight: max(table.enclosingScrollView?.frame.height ?? 1, 1)),
            draft: composer.textView.string, mode: composer.model.mode, tinted: pane.composerSurface.sendButton.isTinted
        )
        editor.composer.textView.insertText(" sharp", replacementRange: NSRange(location: editor.composer.textView.string.utf16.count, length: 0))
        editorView.saveButton.performClick(nil)
        await bench.scene.settled { await editor.composer.sendsSettled() }
        table.layoutSubtreeIfNeeded()
        let after = (editor: pane.inlineEditor, drawn: window.timeline.inlineEditor, row: table.rect(ofRow: index).height, draft: composer.textView.string)
        let focusedBack = window.window?.firstResponder === composer.textView
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        let sends = try await bench.commands(of: SendRoomEventCommand.self)
        await bench.close()

        // Assert
        #expect(editing.text == "see you at nine" && editing.focused)
        #expect(editing.editor.minX == TimelineRowMetrics.textLeading && editing.editor.minY == editing.row.minY + TimelineRowMetrics.runTop - 2)
        #expect(editing.row.height == TimelineRowMetrics.runTop - 2 + editing.height + 10)
        #expect(editing.draft == "half a thought" && editing.mode == .new && editing.tinted)
        #expect(after.editor == nil && after.drawn == nil && after.row == restingHeight)
        #expect(after.draft == "half a thought" && focusedBack)
        #expect(rest == .resting)
        #expect(kinds == before + [SendRoomEventCommand.kind.rawValue])
        #expect(sends.count == 1)
        #expect(sends.first?.content["m.relates_to"] == ["rel_type": "m.replace", "event_id": "$own:fabric.test"])
    }

    /// Escape in the editor leaves the message as it was: nothing is recorded, the editor goes, and the box still holds
    /// its draft.
    @Test func escapeInTheEditorRecordsNothingAndKeepsTheDraft() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, extra: [TimelineActionsTests.own("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let pane = bench.window.pane
        let composer = try #require(pane.composer)
        composer.textView.insertText("half a thought", replacementRange: NSRange(location: 0, length: 0))
        let row = try #require(bench.window.timeline.displayed.first { TimelineActionsTests.isOwnMessage($0) })
        let before = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }

        // Act
        pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let editor = try #require(pane.inlineEditor)
        editor.composer.textView.insertText(" maybe", replacementRange: NSRange(location: 0, length: 0))
        editor.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds().filter { $0 != SetTypingCommand.kind.rawValue }
        await bench.close()

        // Assert
        #expect(pane.inlineEditor == nil && bench.window.timeline.inlineEditor == nil)
        #expect(composer.textView.string == "half a thought")
        #expect(rest == .resting)
        #expect(kinds == before)
    }
}
