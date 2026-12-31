import AppKit
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricStrings
import FabricSync
import FabricTestViews
import FabricWork
import Testing

@testable import FabricUI

/// Slack's edit in place (DESIGN.md C61, `message-actions/033`): the message is edited by a composer of its own in its
/// row, the conversation's box stays live and keeps its draft, Return or Save records one `m.replace`, an unchanged text
/// and Escape record nothing. The tools, Cancel and Save share one row under the text.
@MainActor
struct InlineEditorTests {
    /// Disabled Save keeps the C61 target and the readable C67 disabled-primary pair.
    @Test func disabledSaveUsesTheReadablePrimaryPair() {
        let button = InlineEditorButton(title: "Save", style: .primary)
        button.appearance = NSAppearance(named: .aqua)
        let design = DesignAppearance.light
        let fill = FabricColor.resolved(.primaryDisabledFill, in: design)
        let ink = FabricColor.resolved(.primaryDisabledText, in: design)

        button.isEnabled = false

        #expect(button.intrinsicContentSize.height == 28)
        #expect(button.layer?.backgroundColor == fill.color.cgColor)
        #expect(button.contentTintColor?.cgColor == ink.color.cgColor)
        #expect(ink.contrast(with: fill) >= 4.5)
    }

    /// The main timeline of the fixture's room, where the message shows.
    static let key = TimelineKey(account: ComposerFixture.account, room: ComposerFixture.room, thread: .main)

    /// The message edited: "see you at nine".
    static func message() throws -> EditableMessage {
        EditableMessage(
            event: try EventId("$own"), document: RichDocument(blocks: [.paragraph([.text("see you at nine")])]),
            mentions: DocumentMentions(users: [], room: .absent))
    }

    @Test(arguments: [false, true]) func typingBeforeAcceptanceSavesOnlyToTheOriginalMessage(accepted: Bool) async throws {
        let fixture = ComposerControllerFixture()
        let original = try Self.message()
        let pending = EditableMessage(target: .outgoing(try TransactionId("local")), document: original.document,
                                      mentions: original.mentions, body: nil, kind: .text)
        let editor = InlineEditor(message: pending, from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let text = editor.composer.textView
        text.insertText(" sharp", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        let selection = text.selectedRange()

        editor.save()
        await editor.composer.sendsSettled()
        #expect(fixture.sender.sent.isEmpty && !editor.view.saveButton.isEnabled)
        #expect(editor.composer.notice == .editWaitingForRecording)

        let transaction = try TransactionId("local")
        editor.recorded(try TransactionId("other"))
        #expect(!editor.view.saveButton.isEnabled)
        editor.recorded(transaction)
        let event = try EventId("$accepted")
        if accepted { editor.accepted(as: event) }
        #expect(editor.view.saveButton.isEnabled && editor.composer.notice == nil)
        #expect(text.string == "see you at nine sharp" && text.selectedRange() == selection)
        editor.save()
        await editor.composer.sendsSettled()
        #expect(fixture.sender.sent.count == 1)
        let command = try #require(fixture.sender.sent.first)
        #expect(command.target == (accepted ? .event(event) : .pending(transaction)))
        #expect(command.kind == .edit)
    }

    @Test func oversizedReplacementKeepsTheSelectionAndCanBeShortenedInPlace() async throws {
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let text = editor.composer.textView
        // The text itself fits. The replacement, including its fallback, does not.
        let long = String(repeating: "أ", count: 18_000)
        text.insertText(long, replacementRange: NSRange(location: 0, length: text.string.utf16.count))
        let selected = NSRange(location: 26, length: long.utf16.count - 26)
        text.setSelectedRange(selected)
        editor.save()
        await editor.composer.sendsSettled()

        #expect(fixture.sender.sent.isEmpty)
        #expect(editor.isEditing && text.isEditable && text.selectedRange() == selected)
        #expect(text.string == long && editor.composer.notice == .editTooLarge)
        text.insertText("!", replacementRange: selected)
        #expect(editor.composer.notice == nil)
        editor.save()
        await editor.composer.sendsSettled()
        #expect(fixture.sender.sent.count == 1)
        #expect(fixture.sender.sent.first?.target == .event(try EventId("$own")))
    }

    /// An edit taken away while its save is still being recorded is kept (whether the save lands is not known yet); once
    /// the save lands, the edit no longer edits and is dropped when its room shows again, so no empty editor comes back
    /// over the message. Once a save fails instead, the edit comes back with its text, still editing.
    @Test func leavingDuringSavePreservesTheFailedEditOnly() async throws {
        let landingGate = ComposerGate()
        let failingGate = ComposerGate()
        let landing = ComposerControllerFixture(sendGate: landingGate, openSends: false)
        let failing = ComposerControllerFixture(failing: .diskFull, sendGate: failingGate, openSends: false)
        func changed(_ fixture: ComposerControllerFixture) throws -> InlineEditor {
            let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
            let text = editor.composer.textView
            text.insertText(" sharp", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
            return editor
        }
        let landed = try changed(landing)
        let failed = try changed(failing)
        landed.save()
        failed.save()
        await landingGate.untilWaiting(1)
        await failingGate.untilWaiting(1)
        let keptWhileSaving = (landed.hasChanges, failed.hasChanges)
        landed.close()
        failed.close()

        landingGate.open()
        failingGate.open()
        await landed.composer.sendsSettled()
        await failed.composer.sendsSettled()
        failed.reattach(to: failing.controller)

        #expect(keptWhileSaving == (true, true))
        #expect(landing.sender.sent.count == 1 && !landed.isEditing)
        #expect(failed.isEditing && failed.composer.textView.string == "see you at nine sharp")
    }

    /// Up in the empty box hands the newest own message to the host to edit in place; the box stays a new message.
    @Test func upInTheEmptyBoxHandsTheEditToTheHost() throws {
        let fixture = ComposerControllerFixture()
        let message = try Self.message()
        fixture.host.lastOwnMessage = .message(message)

        fixture.controller.textView.doCommand(by: #selector(NSResponder.moveUp(_:)))

        #expect(fixture.host.editedInPlace == [message])
        #expect(fixture.controller.model.mode == .new)
        #expect(fixture.controller.textView.string.isEmpty)
    }

    /// With a draft in the box, the edit's Save records exactly one `m.replace` of the message with the edited
    /// text and ends the edit; the box keeps its draft and its mode, and its saved draft is never deleted.
    @Test func saveRecordsOneReplacementAndLeavesTheDraftAlone() async throws {
        let fixture = ComposerControllerFixture()
        fixture.type("half a thought")
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var ends = 0
        editor.onEnd = { ends += 1 }
        let view = editor.composer.textView
        view.insertText(" sharp", replacementRange: NSRange(location: view.string.utf16.count, length: 0))

        editor.view.saveButton.performClick(nil)
        await editor.composer.sendsSettled()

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

    /// Save with the text as it was loaded records nothing and ends the edit, as Cancel does; Escape in the edit
    /// records nothing and ends it too.
    @Test func unchangedSaveAndEscapeRecordNothing() async throws {
        let fixture = ComposerControllerFixture()
        let unchanged = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let escaped = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var ends: [String] = []
        unchanged.onEnd = { ends.append("unchanged") }
        escaped.onEnd = { ends.append("escaped") }
        escaped.composer.textView.insertText(" maybe", replacementRange: NSRange(location: 15, length: 0))

        unchanged.view.saveButton.performClick(nil)
        escaped.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
        await unchanged.composer.sendsSettled()
        await escaped.composer.sendsSettled()

        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == ["unchanged", "escaped"])
    }

    /// Cancel Edit ends the row editor and preserves the room draft when the key is reassigned.
    @Test func assignedCancelEditEndsTheEditWithoutSaving() throws {
        let fixture = ComposerControllerFixture()
        fixture.type("room draft")
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let view = editor.composer.textView
        let bindings = ShortcutBindings(commands: ComposerShortcuts.editingCommands)
        view.shortcutBindings = bindings
        let keys = ComposerShortcutActionWindow(view: editor.view, commands: [], bindings: bindings, isInScope: { true }, action: { _ in nil })
        defer { keys.window.close() }
        editor.composer.window = keys.window
        let focused = keys.window.makeFirstResponder(view)
        view.insertText(" maybe", replacementRange: NSRange(location: view.string.utf16.count, length: 0))
        var ends = 0
        editor.onEnd = { ends += 1 }

        let handled = try keys.press(ComposerShortcuts.cancelEdit)

        #expect(focused && handled && ends == 1 && !editor.isEditing)
        #expect(fixture.sender.sent.isEmpty && fixture.controller.textView.string == "room draft")
    }

    /// Cancel Reply leaves the text ready to send as a new message when the key is reassigned.
    @Test func assignedCancelReplyPreservesTheDraft() throws {
        let fixture = ComposerControllerFixture()
        let view = fixture.controller.textView
        let bindings = ShortcutBindings(commands: ComposerShortcuts.editingCommands)
        view.shortcutBindings = bindings
        let surface = ComposerSurfaceTests.surface(fixture)
        let keys = ComposerShortcutActionWindow(view: surface, commands: [], bindings: bindings, isInScope: { true }, action: { _ in nil })
        defer { keys.window.close() }
        fixture.controller.window = keys.window
        let focused = keys.window.makeFirstResponder(view)
        let beganReply = fixture.controller.beginReply(to: try #require(Self.message().event), thread: .main)
        fixture.type("keep this draft")

        let handled = try keys.press(ComposerShortcuts.cancelReply)

        #expect(focused && beganReply && handled && fixture.controller.model.mode == .new)
        #expect(view.string == "keep this draft" && fixture.sender.sent.isEmpty)
    }

    /// Aa shares the draft's formatting order without moving the text or Save.
    @Test func editorToolsStayBesideSaveWithoutMovingTheText() throws {
        let fixture = ComposerControllerFixture()
        let formatting = ComposerFormattingPreference()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: formatting, in: Self.key)
        let view = editor.view
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))
        view.layoutSubtreeIfNeeded()
        let bar = ComposerFormattingRow(target: nil, action: #selector(NSResponder.selectAll(_:)))

        let shown = (aa: view.formattingButton.isUnderlined, box: view.boxHeight(cardHeight: 700), save: view.saveButton.frame,
                     text: editor.composer.textView.enclosingScrollView?.frame, tools: view.formattingRow.frame)
        formatting.shown = false
        view.frame.size.height = view.height(cardHeight: 700)
        view.layoutSubtreeIfNeeded()
        let hidden = (
            aa: view.formattingButton.isUnderlined, row: view.formattingRow.isHidden, box: view.boxHeight(cardHeight: 700),
            text: editor.composer.textView.enclosingScrollView?.frame.minY
        )

        #expect(view.formattingRow.formats == bar.formats && view.formattingRow.style.groupStarts == bar.style.groupStarts)
        #expect(shown.aa && shown.tools.midY == shown.save.midY && shown.tools.maxX < view.cancelButton.frame.minX)
        #expect(shown.save == view.saveButton.frame && shown.text == editor.composer.textView.enclosingScrollView?.frame)
        #expect(!hidden.aa && hidden.row && hidden.text == 9)
        #expect(shown.box == hidden.box)
    }

    @Test func anEditKeepsTheToolsInItsOwnWindow() throws {
        let choice = ComposerFormattingPreference(shown: true)
        let main = ComposerSurfaceBehaviourTests.window()
        let other = ComposerSurfaceBehaviourTests.window()
        defer { main.close(); other.close() }
        let room = ComposerControllerFixture()
        let reply = ComposerControllerFixture()
        let second = ComposerControllerFixture()
        let boxes = [room, reply, second].map { fixture in
            let box = ComposerSurfaceView(formatting: choice)
            let window = fixture.controller === second.controller ? other : main
            fixture.controller.window = window
            window.contentView?.addSubview(box)
            box.bind(fixture.controller)
            return box
        }
        let edit = InlineEditor(message: try Self.message(), from: reply.controller, formatting: choice, in: Self.key)
        main.contentView?.addSubview(edit.view)
        main.makeFirstResponder(edit.composer.textView)
        #expect(boxes.map(\.formattingShown) == [false, false, true])
        other.makeFirstResponder(second.controller.textView)
        #expect(boxes.map(\.formattingShown) == [false, false, true])
        main.makeFirstResponder(room.controller.textView)
        #expect(boxes.map(\.formattingShown) == [true, false, true])
        main.makeFirstResponder(reply.controller.textView)
        #expect(boxes.map(\.formattingShown) == [false, true, true])
        #expect(choice.shown)
    }

    /// With the focus in the editor its bar's glyphs are Slack's dark focused grey and its edge darkens to the message
    /// box's focused edge (`message-actions/033`); without the focus the glyphs grey and the edge is the light resting
    /// one. Both edges are opaque, so all four sides of the box read one colour.
    @Test func focusedEditorDarkensItsBarAndItsEdge() throws {
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let view = editor.view
        let window = ComposerSurfaceBehaviourTests.window()
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))
        window.contentView?.addSubview(view)

        window.makeFirstResponder(editor.composer.textView)
        let focused = (tints: view.formattingRow.cells.map(\.tint), edge: view.edge.focus, state: view.textFocused)
        window.makeFirstResponder(nil)
        let unfocused = (tints: view.formattingRow.cells.map(\.tint), edge: view.edge.focus, state: view.textFocused)
        window.close()
        let alphas = [ColourRole.composerEditEdge, .composerEdgeFocused].flatMap { role in
            [DesignAppearance.light, .dark].map { FabricColor.resolved(role, in: $0).alpha }
        }

        #expect(focused.state && focused.tints.allSatisfy { $0 == .composerFormatGlyph } && focused.edge == .editing, "\(focused)")
        #expect(!unfocused.state && unfocused.tints.allSatisfy { $0 == .composerFormatQuietGlyph } && unfocused.edge == .resting, "\(unfocused)")
        #expect(alphas.allSatisfy { $0 == 1 }, "\(alphas)")
    }

    /// A save the inbox can't record keeps the editor open with the text back in it and says why under the box, as the
    /// message box's notice row would; the view grows by the reason's line while the box and its buttons stay where they
    /// were, and the reason goes once the text changes.
    @Test func failedSaveShowsItsReasonUnderTheBox() async throws {
        let fixture = ComposerControllerFixture(failing: .diskFull)
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        let view = editor.view
        var ends = 0
        editor.onEnd = { ends += 1 }
        let text = editor.composer.textView
        text.insertText(" sharp", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        view.frame = CGRect(x: 0, y: 0, width: 500, height: view.height(cardHeight: 700))
        view.layoutSubtreeIfNeeded()
        let selection = NSRange(location: 4, length: 3)
        text.setSelectedRange(selection)
        let before = (height: view.frame.height, cancel: view.cancelButton.frame.minY)

        view.saveButton.performClick(nil)
        await editor.composer.sendsSettled()
        view.frame.size.height = view.height(cardHeight: 700)
        view.layoutSubtreeIfNeeded()
        let failed = (
            shown: !view.notice.isHidden && !view.noticeGlyph.isHidden, reason: view.notice.stringValue, height: view.frame.height,
            cancel: view.cancelButton.frame.minY, top: view.notice.frame.minY, boxBottom: view.box.frame.maxY, text: text.string, selection: text.selectedRange()
        )
        text.insertText("!", replacementRange: NSRange(location: text.string.utf16.count, length: 0))
        view.layoutSubtreeIfNeeded()

        #expect(failed.shown && failed.reason == L10n.composerSendFailedDiskFull())
        #expect(failed.text == "see you at nine sharp" && failed.selection == selection && ends == 0)
        #expect(failed.top == failed.boxBottom + InlineEditorView.noticeGap)
        #expect(failed.height > before.height && failed.cancel == before.cancel)
        #expect(view.notice.isHidden)
    }

    /// An edit is never a slash command: editing a message into "/leave" records one `m.replace` whose text is "/leave",
    /// and nothing leaves the room.
    @Test func editTypedIntoACommandIsSentAsItsText() async throws {
        let fixture = ComposerControllerFixture()
        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var ends = 0
        editor.onEnd = { ends += 1 }
        editor.composer.textView.selectAll(nil)
        editor.composer.textView.insertText("/leave", replacementRange: editor.composer.textView.selectedRange())

        editor.save()
        await editor.composer.sendsSettled()

        #expect(fixture.sender.sent.count == 1)
        #expect(fixture.sender.sent.first?.kind == .edit && fixture.sender.sent.first?.content["body"] == "* /leave")
        #expect(fixture.host.actions.isEmpty)
        #expect(ends == 1)
    }

    /// Return on an edit whose text was emptied sends nothing and asks the host to delete the message, as Slack asks; the
    /// edit stays open until the host's question is answered.
    @Test func emptiedEditAsksToDeleteTheMessage() async throws {
        let fixture = ComposerControllerFixture()
        let message = try Self.message()
        let editor = InlineEditor(message: message, from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)
        var asked: [EventId] = []
        var ends = 0
        editor.onDeleteRequested = { asked.append($0) }
        editor.onEnd = { ends += 1 }
        editor.composer.textView.selectAll(nil)
        editor.composer.textView.deleteBackward(nil)

        editor.composer.textView.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await editor.composer.sendsSettled()

        #expect(asked == [try #require(message.event)])
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == 0 && editor.composer.model.mode == .edit(message.event, mentions: message.mentions))
    }

    /// Save on a formatted message left as it was records nothing, whatever form the shown revision's document
    /// took (text split into several runs, formats nested inside each other, a list and a code block): the edit compares
    /// against the message as the editor reads it back, and ends as Cancel does.
    @Test func unchangedFormattedEditRecordsNothing() async throws {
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

        let changed = editor.hasChanges
        editor.view.saveButton.performClick(nil)
        await editor.composer.sendsSettled()

        #expect(!changed)
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == 1)
    }

    /// Cancel ends the edit with nothing recorded and takes its suggestions panel with it; a host taking the editor away
    /// (`close()`: another edit, a room switch) closes the panel too and never ends the edit as a save or cancel would.
    @Test func cancelAndCloseTakeTheSuggestionsPanelAway() async throws {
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

        cancelled.view.cancelButton.performClick(nil)
        closed.close()
        closed.composer.textView.doCommand(by: #selector(NSResponder.cancelOperation(_:)))

        #expect(opened == [.visible, .visible])
        #expect(cancelled.composer.popupVisibility == .hidden && closed.composer.popupVisibility == .hidden)
        #expect(fixture.sender.sent.isEmpty)
        #expect(ends == ["cancelled"])
    }

    /// The box measures its text at the width it is about to take, laid out by the text view itself: a line that fits a
    /// 600 pt box wraps in a 300 pt one before the view is narrowed (a live resize), and a list, a quote and a code block
    /// are never cut, the text area as tall as the laid-out text.
    @Test func editorMeasuresItsTextAtTheWidthItIsGiven() throws {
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

        let wide = wraps.view.height(cardHeight: 2_000, width: 600)
        let narrow = wraps.view.height(cardHeight: 2_000, width: 300)
        rich.view.frame.size.height = rich.view.height(cardHeight: 2_000)
        rich.view.layoutSubtreeIfNeeded()
        let area = rich.composer.textView.enclosingScrollView?.frame.height ?? 0
        let laidOut = rich.composer.textView.laidOutHeight(width: 500 - 2 * InlineEditorView.textInset)

        #expect(narrow - wide == ComposerLayout.lineHeight, "\(wide) at 600, \(narrow) at 300")
        #expect(area >= laidOut, "the text area \(area) under the laid-out text \(laidOut)")
        #expect(area < laidOut + ComposerLayout.lineHeight)
    }

    /// VoiceOver reads the editor as one group named "Edit message", whose children are its text, its cells and its two
    /// buttons.
    @Test func editorIsOneNamedGroupForVoiceOver() throws {
        let fixture = ComposerControllerFixture()

        let editor = InlineEditor(message: try Self.message(), from: fixture.controller, formatting: ComposerFormattingPreference(), in: Self.key)

        #expect(editor.view.isAccessibilityElement())
        #expect(editor.view.accessibilityRole() == .group)
        #expect(editor.view.accessibilityLabel() == L10n.composerEditLabel())
    }

    /// Ledger A53: a disabled Save keeps its title at 4.5:1 on its disabled fill, light and dark. AppKit halves a disabled
    /// button's title on top of the `primaryDisabledText` role, which left it near 2.3:1; the title's strongest pixel is
    /// measured against the button's own fill.
    @Test(arguments: [false, true])
    func disabledSaveKeepsItsTitleReadable(dark: Bool) throws {
        let button = InlineEditorButton(title: "Save", style: .primary)
        button.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        button.frame = CGRect(origin: .zero, size: button.intrinsicContentSize)
        button.isEnabled = false

        let grid = try PixelGrid(ComponentGallery.bitmap(of: button))
        let fill = grid.colour(atPoint: CGPoint(x: 3, y: button.bounds.midY))
        let strongest = (0..<grid.height).flatMap { y in (0..<grid.width).map { grid[x: $0, y: y] } }
            .filter { $0.alpha > 0.99 }.map { $0.contrast(with: fill) }.max() ?? 0

        #expect(strongest >= 4.5, "the title's strongest pixel is \(strongest):1 on \(fill)")
    }
}
