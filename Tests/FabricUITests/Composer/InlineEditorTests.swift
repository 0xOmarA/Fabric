import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricUI
import FabricWork
import Testing

/// Slack's edit in place (DESIGN.md C61, `composer/047`): the message is edited by a composer of its own in its row, the
/// conversation's box stays live and keeps its draft, Return or Save Changes records one `m.replace`, an unchanged text
/// and Escape record nothing, and the editor is Slack's small box with Cancel and Save Changes under it.
@MainActor
struct InlineEditorTests {
    /// The main timeline of the fixture's room, where the message shows.
    static let key = TimelineKey(account: ComposerFixture.account, room: ComposerFixture.room, thread: .main)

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
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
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
        let unchanged = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let escaped = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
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

    /// Slack's box (`composer/047`): the text 9 pt from the top and 8 pt in (the box's edge stands that far left of the
    /// text column), 16.5 pt under the last line to the 33 pt band, Aa and Emoji at the band's trailing end 8 pt apart;
    /// Cancel 12 pt under the box on the text column, Save Changes 10 pt after it, both 28 pt tall, Cancel outlined in
    /// Slack's lighter grey; Save Changes is disabled while the text is empty.
    @Test func editorDrawsSlacksBoxAndButtons() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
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
        #expect(abs(box - 80.5) < 0.001, "\(box)")
        #expect(abs(view.frame.height - 120.5) < 0.001, "\(view.frame.height)")
        #expect(view.edge.frame == CGRect(x: 0, y: 0, width: 500, height: 80.5) && view.edge.radius == 6 && view.box.radius == 6)
        #expect(text?.minX == 8 && text?.minY == 9 && text?.width == 484)
        #expect(view.band.frame == CGRect(x: 0, y: 47.5, width: 500, height: 33))
        #expect(view.emojiButton.frame.maxX == 500 - 8 && view.formattingButton.frame.maxX == view.emojiButton.frame.minX - 8)
        #expect(view.emojiButton.frame.size == CGSize(width: 26, height: 24) && view.formattingButton.frame.size == CGSize(width: 26, height: 24))
        #expect(view.cancelButton.frame.minX == 8 && view.cancelButton.frame.minY == 92.5 && view.cancelButton.frame.height == 28)
        #expect(view.saveButton.frame.minX == view.cancelButton.frame.maxX + 10 && view.saveButton.frame.minY == 92.5)
        #expect(FabricColor.resolved(.composerEditButtonEdge, in: .light).over(SRGBValue(red: 1, green: 1, blue: 1)).hex == 0xC9C9C9)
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
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: formatting, in: Self.key)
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
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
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

    /// A save the inbox can't record keeps the editor open with the text back in it and says why under the box, above
    /// Cancel and Save Changes, as the message box's notice row would; the view grows by the reason's line, and the
    /// reason goes once the text changes.
    @Test func failedSaveShowsItsReasonUnderTheBox() async throws {
        // Arrange
        let fixture = ComposerControllerFixture(failing: .diskFull)
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let view = editor.view
        var ends = 0
        editor.onEnd = { ends += 1 }
        let text = editor.composer.textView
        text.insertText(" sharp", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))
        view.layoutSubtreeIfNeeded()
        let before = (height: view.frame.height, cancel: view.cancelButton.frame.minY)

        // Act
        view.saveButton.performClick(nil)
        await editor.composer.sendsSettled()
        view.frame.size.height = view.height(cardHeight: 700)
        view.layoutSubtreeIfNeeded()
        let failed = (
            shown: !view.notice.isHidden && !view.noticeGlyph.isHidden, reason: view.notice.stringValue, height: view.frame.height,
            cancel: view.cancelButton.frame.minY, top: view.notice.frame.minY, text: text.string
        )
        text.insertText("!", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        view.layoutSubtreeIfNeeded()

        // Assert
        #expect(failed.shown && failed.reason == L10n.composerSendFailedDiskFull())
        #expect(failed.text == "see you at nine sharp" && ends == 0)
        #expect(failed.top == view.box.frame.maxY + InlineEditorView.noticeGap)
        #expect(failed.height > before.height && failed.cancel - before.cancel == failed.height - before.height)
        #expect(view.notice.isHidden)
    }

    /// An edit is never a slash command: editing a message into "/leave" records one `m.replace` whose text is "/leave",
    /// and nothing leaves the room.
    @Test func editTypedIntoACommandIsSentAsItsText() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var ends = 0
        editor.onEnd = { ends += 1 }
        editor.composer.textView.selectAll(nil)
        editor.composer.textView.insertText("/leave", replacementRange: editor.composer.textView.selectedRange())

        // Act
        editor.save()
        await editor.composer.sendsSettled()

        // Assert
        #expect(fixture.sender.sent.count == 1)
        #expect(fixture.sender.sent.first?.kind == .edit && fixture.sender.sent.first?.content["body"] == "* /leave")
        #expect(fixture.host.actions.isEmpty)
        #expect(ends == 1)
    }

    /// Return on an edit whose text was emptied sends nothing and asks the host to delete the message, as Slack asks; the
    /// edit stays open until the host's question is answered.
    @Test func emptiedEditAsksToDeleteTheMessage() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let message = try Self.message()
        let editor = InlineEditor(message: message, from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var asked: [EventId] = []
        var ends = 0
        editor.onDeleteRequested = { asked.append($0) }
        editor.onEnd = { ends += 1 }
        editor.composer.textView.selectAll(nil)
        editor.composer.textView.deleteBackward(nil)

        // Act
        editor.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await editor.composer.sendsSettled()

        // Assert
        #expect(asked == [message.event])
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == 0 && editor.composer.model.mode == .edit(message.event, mentions: message.mentions))
    }

    /// Save Changes on a formatted message left as it was records nothing, whatever form the shown revision's document
    /// took (text split into several runs, formats nested inside each other, a list and a code block): the edit compares
    /// against the message as the editor reads it back, and ends as Cancel does.
    @Test func unchangedFormattedEditRecordsNothing() async throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let document = RichDocument(blocks: [
            .paragraph([.text("see "), .text("you "), .styled(.bold, [.styled(.italic, [.text("at")])]), .text(" nine")]),
            .list(.bulleted, items: [[.paragraph([.text("one")])], [.paragraph([.styled(.code, [.text("two")])])]]),
            .codeBlock(.unspecified, UserText("let x = 1")),
        ])
        let message = EditableMessage(event: try EventId("$own"), document: document, mentions: DocumentMentions(users: [], room: .absent))
        let editor = InlineEditor(message: message, from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var ends = 0
        editor.onEnd = { ends += 1 }

        // Act
        let changed = editor.hasChanges
        editor.view.saveButton.performClick(nil)
        await editor.composer.sendsSettled()

        // Assert
        #expect(!changed)
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == 1)
    }

    /// Cancel ends the edit with nothing recorded and takes its suggestions panel with it; a host taking the editor away
    /// (`close()`: another edit, a room switch) closes the panel too and never ends the edit as a save or cancel would.
    @Test func cancelAndCloseTakeTheSuggestionsPanelAway() async throws {
        // Arrange
        let fixture = ComposerControllerFixture(suggestions: ListSuggestions(names: ["Alice", "Alfred"]))
        let cancelled = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let closed = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var ends: [String] = []
        cancelled.onEnd = { ends.append("cancelled") }
        closed.onEnd = { ends.append("closed") }
        for editor in [cancelled, closed] {
            let text = editor.composer.textView
            text.insertText(" @al", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
            await editor.composer.autocompleteSettled()
        }
        let opened = [cancelled, closed].map(\.composer.popupVisibility)

        // Act
        cancelled.view.cancelButton.performClick(nil)
        closed.close()
        closed.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        // Assert
        #expect(opened == [.visible, .visible])
        #expect(cancelled.composer.popupVisibility == .hidden && closed.composer.popupVisibility == .hidden)
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == ["cancelled"])
    }

    /// The box measures its text at the width it is about to take, laid out by the text view itself: a line that fits a
    /// 600 pt box wraps in a 300 pt one before the view is narrowed (a live resize), and a list, a quote and a code block
    /// are never cut, the text area as tall as the laid-out text.
    @Test func editorMeasuresItsTextAtTheWidthItIsGiven() throws {
        // Arrange
        let fixture = ComposerControllerFixture()
        let long = RichDocument(blocks: [.paragraph([.text("The Find button needs one more point of padding.")])])
        let wraps = InlineEditor(
            message: EditableMessage(event: try EventId("$long"), document: long, mentions: DocumentMentions(users: [], room: .absent)), from: fixture.controller,
            formatting: ComposerFormattingPreference(), in: Self.key)
        let blocks = RichDocument(blocks: [
            .list(.bulleted, items: [[.paragraph([.text("one")])], [.paragraph([.text("two")])], [.paragraph([.text("three")])]]),
            .quote([.paragraph([.text("quoted")])]), .codeBlock(.unspecified, UserText("let x = 1\nlet y = 2")),
        ])
        let rich = InlineEditor(
            message: EditableMessage(event: try EventId("$rich"), document: blocks, mentions: DocumentMentions(users: [], room: .absent)), from: fixture.controller,
            formatting: ComposerFormattingPreference(), in: Self.key)
        wraps.view.frame = CGRect(x: 0, y: 0, width: 600, height: 200)
        rich.view.frame = CGRect(x: 0, y: 0, width: 500, height: 400)

        // Act
        let wide = wraps.view.height(cardHeight: 2_000, width: 600)
        let narrow = wraps.view.height(cardHeight: 2_000, width: 300)
        rich.view.frame.size.height = rich.view.height(cardHeight: 2_000)
        rich.view.layoutSubtreeIfNeeded()
        let area = rich.composer.textView.enclosingScrollView?.frame.height ?? 0
        let laidOut = rich.composer.textView.laidOutHeight(width: 500 - 2 * InlineEditorView.textInset)

        // Assert
        #expect(narrow - wide == ComposerLayout.lineHeight, "\(wide) at 600, \(narrow) at 300")
        #expect(area >= laidOut, "the text area \(area) under the laid-out text \(laidOut)")
        #expect(area < laidOut + ComposerLayout.lineHeight)
    }

    /// VoiceOver reads the editor as one group named "Edit message", whose children are its text, its cells and its two
    /// buttons.
    @Test func editorIsOneNamedGroupForVoiceOver() throws {
        // Arrange
        let fixture = ComposerControllerFixture()

        // Act
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)

        // Assert
        #expect(editor.view.isAccessibilityElement())
        #expect(editor.view.accessibilityRole() == .group)
        #expect(editor.view.accessibilityLabel() == L10n.composerEditLabel())
    }
}
