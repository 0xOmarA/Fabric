import AppKit
import FabricAppRole
import FabricComponents
import FabricPresentation
import FabricStrings
import FabricTestViews
import FabricUI
import Testing

/// The running app's reaction and delete questions drawn as Slack draws them (DESIGN.md C50, C68): the emoji picker
/// anchored to the control that asked, searchable, and the "Delete message" modal with the message's preview, both in
/// the window, never a system menu at the window's middle or an alert sheet.
@MainActor
@Suite(.serialized)
struct SlackPromptTests {
    /// Add Reaction opens Slack's emoji picker from its button, not a menu of six emoji at the window's middle: the
    /// picker's leading edge is the button's and it sits under it, 4 pt apart; typing searches every emoji by name;
    /// choosing one answers it and takes the picker down.
    @Test func reactionPickerOpensFromItsButtonAndSearches() throws {
        let (window, content) = Self.window()
        let button = NSButton(frame: NSRect(x: 100, y: 560, width: 32, height: 32))
        content.addSubview(button)
        let prompts = SheetPrompts(sheets: QueuedSheets(), windows: .unrequested)
        var answers: [ReactionChoice] = []

        let shown = prompts.chooseReaction(from: ["🎉"], anchor: button, on: window) { answers.append($0) }
        let picker = try #require(EmojiPickerController.showing(in: window))
        let frame = picker.pickerView.frame
        let listed = { (layout: EmojiGridLayout) in
            (layout.headings.first?.title, layout.items.filter { $0.frame.minY < (layout.headings.dropFirst().first?.frame.minY ?? .infinity) }.map(\.entry.emoji))
        }
        let frequent = listed(picker.pickerView.grid.layout)
        picker.pickerView.filter("thumbs")
        let found = listed(picker.pickerView.grid.layout)
        let thumbs = try #require(picker.pickerView.grid.layout.items.first { $0.entry.emoji == "👍" }?.entry)
        picker.choose(thumbs)

        #expect(frame.minX == button.frame.minX)
        #expect(frame.maxY == button.frame.minY - 4)
        #expect(frame.size == EmojiPickerController.size)
        #expect(frequent.0 == L10n.emojiPickerFrequentlyUsed() && frequent.1.first == "🎉")
        #expect(found.0 == L10n.emojiPickerResults() && found.1.contains("👍") && found.1.contains("👎"))
        #expect(answers == [.chosen("👍")])
        #expect(!picker.isShown && !shown.isShown)
        window.close()
    }

    /// Dismissing the reaction prompt (its account left) takes the picker down and answers cancelled once.
    @Test func dismissedReactionPickerCancels() throws {
        let (window, content) = Self.window()
        let button = NSButton(frame: NSRect(x: 100, y: 100, width: 32, height: 32))
        content.addSubview(button)
        let prompts = SheetPrompts(sheets: QueuedSheets(), windows: .unrequested)
        var answers: [ReactionChoice] = []
        let shown = prompts.chooseReaction(from: [], anchor: button, on: window) { answers.append($0) }
        let picker = try #require(EmojiPickerController.showing(in: window))

        shown.dismiss()

        #expect(!picker.isShown && EmojiPickerController.showing(in: window) == nil)
        #expect(answers == [.cancelled])
        window.close()
    }

    /// Deleting asks with Slack's "Delete message" modal in the window, not an alert sheet: its title, Slack's sentence and
    /// the message's preview (sender, time and words); Cancel answers cancelled, Delete confirmed, each taking it down.
    @Test func deleteAsksWithSlacksModal() throws {
        let (window, _) = Self.window()
        let sheets = QueuedSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        let preview = MessagePreview(sender: "Noor Haddad", senderID: "@noor:example.org", time: "9:23 AM", text: "The Find button needs one more point of padding.")
        var answers: [PromptAnswer] = []

        prompts.confirmMessage(preview, words: .delete, on: window) { answers.append($0) }
        let first = try #require(DeleteMessageModal.showing(in: window))
        let card = first.card
        let parts = card.parts
        card.cancelButton.performClick(nil)
        prompts.confirmMessage(preview, words: .delete, on: window) { answers.append($0) }
        let second = try #require(DeleteMessageModal.showing(in: window))
        second.card.deleteButton.performClick(nil)

        #expect(sheets.sheets.isEmpty)
        #expect(card.preview == preview)
        #expect(card.frame.width == 520)
        #expect(parts.cancel.maxX + 12 == parts.delete.minX && parts.delete.height == 36)
        #expect(parts.title.minY < parts.sentence.minY && parts.sentence.maxY < parts.preview.minY && parts.preview.maxY < parts.delete.minY)
        #expect(card.deleteButton.style == .destructive && card.deleteButton.title == "Delete" && card.cancelButton.title == "Cancel")
        #expect(answers == [.cancelled, .confirmed])
        #expect(!first.isShown && !second.isShown)
        window.close()
    }

    @Test func undoSendExplainsDraftRecoveryAndStartsOnCancel() throws {
        let (window, _) = Self.window()
        let prompts = SheetPrompts(sheets: QueuedSheets(), windows: .unrequested)
        let preview = MessagePreview(sender: "Noor", senderID: "@noor:example.org", time: "9:23 AM", text: "Please use the proof.")
        var answers: [PromptAnswer] = []
        prompts.confirmMessage(preview, words: .undoSend, on: window) { answers.append($0) }
        let card = try #require(DeleteMessageModal.showing(in: window)).card
        #expect(card.words.question == L10n.undoSendModalSentence())
        #expect(card.deleteButton.title == L10n.undoSendModalConfirm())
        #expect(window.firstResponder === card.cancelButton)
        #expect(card.parts.sentence.maxY <= card.parts.preview.minY)
        _ = card.key(try Self.key(36, "\r", in: window))
        #expect(answers == [.cancelled])
        #expect(DeleteMessageModal.showing(in: window) == nil)
    }

    /// A confirmation that is already open follows the window down to its minimum supported width.
    @Test func deleteDialogReflowsAtTheMinimumWidth() throws {
        let (window, _) = Self.window()
        let preview = MessagePreview(sender: "Jules", senderID: "@jules:example.org", time: "4:04 AM", text: "Release checklist")
        let modal = try #require(DeleteMessageModal.show(preview, in: window) { _ in })
        defer { modal.close(confirmed: false) }
        let wide = modal.card.parts
        window.setContentSize(NSSize(width: 472, height: 480))
        window.layoutIfNeeded()
        let card = modal.card
        #expect(modal.scrim.bounds.insetBy(dx: 15, dy: 15).contains(card.frame))
        #expect(card.bounds.contains(card.parts.close) && card.bounds.contains(card.parts.delete))
        #expect(card.parts.sentence.width < wide.sentence.width)
        #expect(card.parts.sentence.maxY < card.parts.preview.minY)
        #expect(card.parts.preview.maxY < card.parts.cancel.minY)
    }

    /// The modal holds the keyboard while it shows and gives it back when it closes, as the sheet it replaced did: Delete
    /// has it first, as in Slack; Tab and Shift-Tab move it round ✕, Cancel and Delete, never to the composer behind; a
    /// typed letter is the modal's; Return presses the button with the keyboard, so Return at open deletes. After Cancel,
    /// and after Delete, the composer has the keyboard again.
    @Test func deleteModalHoldsTheKeyboardAndGivesItBack() throws {
        let (window, content) = Self.window()
        let composer = NSTextView(frame: NSRect(x: 20, y: 20, width: 400, height: 40))
        content.addSubview(composer)
        window.makeFirstResponder(composer)
        let prompts = SheetPrompts(sheets: QueuedSheets(), windows: .unrequested)
        let preview = MessagePreview(sender: "Noor Haddad", senderID: "@noor:example.org", time: "9:23 AM", text: "Padding.")
        var answers: [PromptAnswer] = []

        prompts.confirmMessage(preview, words: .delete, on: window) { answers.append($0) }
        let card = try #require(DeleteMessageModal.showing(in: window)).card
        let first = window.firstResponder
        let typed = card.key(try Self.key(0, "a", in: window))
        _ = card.key(try Self.key(48, "\t", in: window))
        let afterTab = window.firstResponder
        _ = card.key(try Self.key(48, "\t", shift: true, in: window))
        let afterBackTab = window.firstResponder
        _ = card.key(try Self.key(48, "\t", in: window))
        _ = card.key(try Self.key(48, "\t", in: window))
        let onCancel = window.firstResponder
        _ = card.key(try Self.key(36, "\r", in: window))
        let afterCancel = window.firstResponder
        prompts.confirmMessage(preview, words: .delete, on: window) { answers.append($0) }
        let second = try #require(DeleteMessageModal.showing(in: window)).card
        _ = second.key(try Self.key(36, "\r", in: window))
        let afterDelete = window.firstResponder

        #expect(first === card.deleteButton)
        #expect(typed && composer.string.isEmpty)
        #expect(afterTab === card.closeButton && afterBackTab === card.deleteButton && onCancel === card.cancelButton)
        #expect(answers == [.cancelled, .confirmed])
        #expect(afterCancel === composer, "\(String(describing: afterCancel))")
        #expect(afterDelete === composer, "\(String(describing: afterDelete))")
        window.close()
    }

    /// Unpin asks with Slack's "Remove pinned item" modal: its words, a green Remove Pinned Item with the keyboard at
    /// open, so Return confirms; Escape cancels.
    @Test func unpinAsksWithSlacksRemovePinnedItemModal() throws {
        let (window, _) = Self.window()
        let prompts = SheetPrompts(sheets: QueuedSheets(), windows: .unrequested)
        let preview = MessagePreview(sender: "Noor Haddad", senderID: "@noor:example.org", time: "9:23 AM", text: "Padding.")
        var answers: [PromptAnswer] = []

        prompts.confirmMessage(preview, words: .unpin, on: window) { answers.append($0) }
        let card = try #require(DeleteMessageModal.showing(in: window)).card
        let first = window.firstResponder
        _ = card.key(try Self.key(53, "\u{1b}", in: window))
        prompts.confirmMessage(preview, words: .unpin, on: window) { answers.append($0) }
        let second = try #require(DeleteMessageModal.showing(in: window)).card
        _ = second.key(try Self.key(36, "\r", in: window))

        #expect(card.words == .unpin)
        #expect(card.accessibilityLabel() == L10n.unpinModalTitle())
        #expect(card.deleteButton.title == L10n.unpinModalConfirm() && card.deleteButton.style == .primary)
        #expect(first === card.deleteButton)
        #expect(answers == [.cancelled, .confirmed])
        window.close()
    }

    /// A key-down of `code` typing `text`.
    static func key(_ code: UInt16, _ text: String, shift: Bool = false, in window: NSWindow) throws -> NSEvent {
        try #require(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: shift ? [.shift] : [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code))
    }

    /// An offscreen window with a plain content view.
    /// A question's answer goes the moment its confirming button ends it, not when the sheets later say it ended: over the
    /// details sheet AppKit took the prompt away and never called its completion until the details closed, so the first
    /// answer of every two-step question (Permissions' which permission, then its level; a role's person, then the role)
    /// was dropped (B11, 2026-11-28). The sheets here end a sheet without ever answering, as AppKit did.
    @Test func aChosenOptionIsAnsweredWhenItsButtonEndsThePrompt() throws {
        let (window, _) = Self.window()
        let sheets = SilentSheets()
        let prompts = SheetPrompts(sheets: sheets, windows: .unrequested)
        var answers: [OptionAnswer] = []
        let question = Confirmation(message: "Permissions", detail: "Choose a permission.", confirmTitle: "Next")
        _ = prompts.chooseOption(question, options: ["Invite people", "Remove people"], selected: nil, on: window) { answers.append($0) }
        let sheet = try #require(sheets.shown.first)
        let popUp = try #require(TestViews.all(in: sheet.contentView).compactMap { $0 as? NSPopUpButton }.first)
        let next = try #require(TestViews.all(in: sheet.contentView).compactMap { $0 as? NSButton }.first { $0.title == "Next" })

        popUp.selectItem(withTitle: "Invite people")
        _ = popUp.target.map { popUp.sendAction(popUp.action, to: $0) }
        next.performClick(nil)

        #expect(answers == [.chosen(0)], "\(answers)")
        #expect(sheets.shown.isEmpty)
        window.close()
    }

    static func window() -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        window.contentView = content
        return (window, content)
    }
}

/// Sheets that take a sheet away when it is ended but never call its completion, as AppKit did for a prompt over the
/// details sheet in a copy that was not the active app (B11, 2026-11-28).
@MainActor
final class SilentSheets: WindowSheets, SheetHolding {
    private(set) var shown: [NSWindow] = []

    /// The sheet shown on top.
    var attachedSheet: NSWindow? {
        shown.last
    }

    /// Every sheet shown.
    var sheets: [NSWindow] {
        shown
    }

    func begin(_ sheet: SheetWindow, on window: NSWindow) {
        shown.append(sheet)
    }

    /// Shows `sheet`; `ended` is never called.
    func begin(_ sheet: SheetWindow, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        shown.append(sheet)
    }

    func holder(of window: NSWindow) -> any SheetHolding {
        self
    }

    /// Takes `sheet` away without answering.
    func endSheet(_ sheet: NSWindow, returnCode: NSApplication.ModalResponse) {
        shown.removeAll { $0 === sheet }
    }
}
