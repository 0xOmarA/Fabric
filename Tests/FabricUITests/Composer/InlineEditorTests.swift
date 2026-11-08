import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
import FabricUI
import Testing

/// Slack's edit in place (DESIGN.md C61, `composer/047`): the message is edited by a composer of its own in its row, the
/// conversation's box stays live and keeps its draft, Return or Save Changes records one `m.replace`, an unchanged text
/// and Escape record nothing, and the editor is Slack's small box with Cancel and Save Changes under it.
@MainActor
struct InlineEditorTests {
    /// The message edited: "see you at nine".
    static func message() throws -> EditableMessage {
        EditableMessage(
            event: try EventId("$own"), document: RichDocument(blocks: [.paragraph([.text("see you at nine")])]),
            mentions: DocumentMentions(users: [], room: .absent))
    }

    /// Up in the empty box hands the newest own message to the host to edit in place; the box stays a new message.
    @Test func upInTheEmptyBoxHandsTheEditToTheHost() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let message = try Self.message()
        fixture.host.lastOwnMessage = .message(message)

        // Act
        fixture.controller.textView.doCommand(by: #selector(NSResponder.moveUp(_:)))

        // Assert
        #expect(fixture.host.editedInPlace == [message])
        #expect(fixture.controller.model.mode == .new)
        #expect(fixture.controller.textView.string.isEmpty)
    }

    /// With a draft in the box, the edit's Save Changes records exactly one `m.replace` of the message with the edited
    /// text and ends the edit; the box keeps its draft and its mode, and its saved draft is never deleted.
    @Test func saveRecordsOneReplacementAndLeavesTheDraftAlone() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        fixture.type("half a thought")
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        var ends = 0
        editor.onEnd = { ends += 1 }
        let view = editor.composer.textView
        view.insertText(" sharp", replacementRange: NSRange(location: view.string.utf16.count, length: 0))

        // Act
        editor.view.saveButton.performClick(nil)
        await editor.composer.sendsSettled()

        // Assert
        let sent = fixture.sender.sent
        #expect(sent.count == 1)
        let own = try EventId("$own")
        #expect(sent.first?.kind == .edit && sent.first?.target == .event(own))
        #expect(sent.first?.content["body"] == "* see you at nine sharp")
        #expect(ends == 1)
        #expect(fixture.controller.textView.string == "half a thought")
        #expect(fixture.controller.model.mode == .new)
        #expect(fixture.drafts.deletes.isEmpty)
    }

    /// Save Changes with the text as it was loaded records nothing and ends the edit, as Cancel does; Escape in the edit
    /// records nothing and ends it too.
    @Test func unchangedSaveAndEscapeRecordNothing() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let unchanged = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        let escaped = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        var ends: [String] = []
        unchanged.onEnd = { ends.append("unchanged") }
        escaped.onEnd = { ends.append("escaped") }
        escaped.composer.textView.insertText(" maybe", replacementRange: NSRange(location: 15, length: 0))

        // Act
        unchanged.view.saveButton.performClick(nil)
        escaped.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await unchanged.composer.sendsSettled()
        await escaped.composer.sendsSettled()

        // Assert
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == ["unchanged", "escaped"])
    }

    /// Slack's box (`composer/047`): the text 9 pt from the top and 9 pt in, over the 33 pt band, Aa and Emoji at the
    /// band's trailing end 8 pt apart; Cancel 12 pt under the box just after the text's leading edge, Save Changes 10 pt
    /// after it, both 28 pt tall; Save Changes is disabled while the text is empty.
    @Test func editorDrawsSlacksBoxAndButtons() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        let view = editor.view

        // Act
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))
        view.layoutSubtreeIfNeeded()
        let filled = view.saveButton.isEnabled
        let text = editor.composer.textView.enclosingScrollView?.frame
        editor.composer.textView.selectAll(nil)
        editor.composer.textView.deleteBackward(nil)
        let emptied = view.saveButton.isEnabled

        // Assert
        let box = view.boxHeight(cardHeight: 700)
        #expect(abs(box - 73) < 0.001, "\(box)")
        #expect(abs(view.frame.height - 113) < 0.001, "\(view.frame.height)")
        #expect(view.edge.frame == CGRect(x: 0, y: 0, width: 500, height: 73) && view.edge.radius == 6 && view.box.radius == 6)
        #expect(text?.minX == 9 && text?.minY == 9 && text?.width == 482)
        #expect(view.band.frame == CGRect(x: 0, y: 40, width: 500, height: 33))
        #expect(view.emojiButton.frame.maxX == 500 - 8 && view.formattingButton.frame.maxX == view.emojiButton.frame.minX - 8)
        #expect(view.emojiButton.frame.size == CGSize(width: 26, height: 24) && view.formattingButton.frame.size == CGSize(width: 26, height: 24))
        #expect(view.cancelButton.frame.minX == 10 && view.cancelButton.frame.minY == 85 && view.cancelButton.frame.height == 28)
        #expect(view.saveButton.frame.minX == view.cancelButton.frame.maxX + 10 && view.saveButton.frame.minY == 85)
        #expect(view.cancelButton.title == "Cancel" && view.saveButton.title == "Save Changes")
        #expect(filled && !emptied)
    }

    /// The band is one grey (`composer/047`): only the band fills it, the cells lie on it with no fill and no rules of their
    /// own, in Slack's order there (code before the lists) from 6 pt in, 26 x 24 pt and 2.5 pt apart, their glyphs and
    /// Aa's and Emoji's about two thirds of the message box's; Aa shows Slack's pressed fill while the cells show, with no
    /// underline.
    @Test func editorBandIsOneGreyWithSlacksCellsAndPressedAa() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let formatting = ComposerFormattingPreference()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: formatting)
        let view = editor.view
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))

        // Act
        view.layoutSubtreeIfNeeded()
        let row = view.formattingRow
        let shown = (aa: view.formattingButton.isOn, fill: view.formattingButton.pressedFill, underlined: view.formattingButton.isUnderlined)
        let cells = row.cells.map(\.frame)
        let bar = ComposerFormattingRow(target: nil, action: #selector(NSResponder.selectAll(_:)))
        let barHeights = Dictionary(uniqueKeysWithValues: zip(bar.formats, bar.cells.map { $0.image?.size.height ?? 0 }))
        let shares = zip(row.formats, row.cells).map { ($1.image?.size.height ?? 0) / max(barHeights[$0] ?? 1, 1) }
            + [(row.more.image?.size.height ?? 0) / max(bar.more.image?.size.height ?? 1, 1)]
        let boxTools = [SymbolName.textformat, .fabricFaceSmiling].map { FabricSymbol.image(SymbolUse($0, ComposerSurfaceView.toolSymbol))?.size.height ?? 1 }
        let tools = zip([view.formattingButton, view.emojiButton], boxTools).map { ($0.image?.size.height ?? 0) / $1 }
        let rules = row.subviews.filter { !($0 is NSButton) && !$0.isHidden }
        formatting.shown = false
        view.layoutSubtreeIfNeeded()
        let hidden = (aa: view.formattingButton.isOn, row: row.isHidden)

        // Assert
        #expect(view.band.fill == .composerEditBand && row.fill == nil && view.box.fill == .composerEditFill)
        #expect(row.formats == [.bold, .italic, .underline, .strikethrough, .inlineCode, .numberedList, .bulletedList, .quote, .codeBlock])
        #expect(rules.isEmpty, "\(rules)")
        #expect(cells.first?.minX == 6 && cells.allSatisfy { $0.size == CGSize(width: 26, height: 24) })
        #expect(zip(cells, cells.dropFirst()).allSatisfy { abs($1.minX - $0.maxX - 2.5) < 0.001 }, "\(cells)")
        #expect(row.cells.allSatisfy { $0.pressedFill == .composerCellPressed })
        #expect(shares.allSatisfy { (0.6...0.72).contains($0) }, "\(shares)")
        #expect(tools.allSatisfy { (0.65...0.8).contains($0) }, "\(tools)")
        #expect(shown.aa && shown.fill == .composerCellPressed && !shown.underlined)
        #expect(!hidden.aa && hidden.row)
    }

    /// With the focus in the editor its cells' glyphs are Slack's dark focused grey, and without it they grey; the box's
    /// edge stays Slack's light edge either way.
    @Test func focusedEditorDarkensItsCellsAndKeepsItsLightEdge() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference())
        let view = editor.view
        let window = ComposerSurfaceBehaviourTests.window()
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))
        window.contentView?.addSubview(view)

        // Act
        window.makeFirstResponder(editor.composer.textView)
        let focused = (tints: view.formattingRow.cells.map(\.tint), edge: view.edge.edge, state: view.textFocused)
        window.makeFirstResponder(nil)
        let unfocused = (tints: view.formattingRow.cells.map(\.tint), edge: view.edge.edge, state: view.textFocused)
        window.close()

        // Assert
        #expect(focused.state && focused.tints.allSatisfy { $0 == .composerFormatGlyph } && focused.edge == .composerEditEdge, "\(focused)")
        #expect(!unfocused.state && unfocused.tints.allSatisfy { $0 == .composerGlyphIdle } && unfocused.edge == .composerEditEdge, "\(unfocused)")
    }
}
