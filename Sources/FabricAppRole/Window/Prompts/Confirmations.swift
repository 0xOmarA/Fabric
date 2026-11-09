package import AppKit
package import FabricCore
package import FabricUI

/// The questions the window's commands ask the user before they run: confirming Room › Leave, choosing a reaction for
/// Room › React, and naming the person of File › New Message. The running app asks with sheets on the window; tests
/// answer for the user, so a command's effect is checked without a click.
///
/// Each question or message stays until it is answered or `ShownPrompt.dismiss()` takes it down: an account's prompts
/// are asked through its `AccountUIScope`, which dismisses them when the account leaves (3.19).
@MainActor
package protocol WindowPrompting: AnyObject {
    /// Asks `question` on `window` and calls `answer` once with the user's choice.
    @discardableResult
    func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt
    /// Asks `question` with `option`'s checkbox on `window` and calls `answer` once with the user's choice and whether
    /// the box was checked.
    @discardableResult
    func confirm(
        _ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void
    ) -> ShownPrompt
    /// Offers the reactions of `choices` on `window` and calls `answer` once with the one chosen.
    @discardableResult
    func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt
    /// Asks on `window` for the Matrix ID of the person to write to and calls `answer` once.
    @discardableResult
    func askForPerson(on window: NSWindow?, answer: @escaping @MainActor (PersonAnswer) -> Void) -> ShownPrompt
    /// Offers the conversations of `choices` on `window` (Forward…'s chooser, DESIGN.md 3.8.5) and calls `answer` once with
    /// the one chosen.
    @discardableResult
    func chooseConversation(from choices: [ConversationChoice], on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void)
        -> ShownPrompt
    /// Tells the user `message` on `window` (a link that leads nowhere), with one button that closes it.
    @discardableResult
    func inform(_ message: String, on window: NSWindow?) -> ShownPrompt
}

/// A question or message a `WindowPrompting` shows, until it is answered or dismissed.
@MainActor
package final class ShownPrompt {
    /// Takes the prompt down, while it shows.
    private var takeDown: (@MainActor () -> Void)?
    /// Hears that the prompt is gone (answered or dismissed).
    private var gone: (@MainActor () -> Void)?

    /// A prompt that `takeDown` takes down; nil for one that is already gone (answered at once, or never shown).
    package init(takeDown: (@MainActor () -> Void)? = nil) {
        self.takeDown = takeDown
    }

    /// A prompt that is already gone.
    package static var gone: ShownPrompt {
        ShownPrompt()
    }

    /// Whether the prompt still shows.
    package var isShown: Bool {
        takeDown != nil
    }

    /// Runs `body` once the prompt is gone, answered or dismissed.
    package func whenGone(_ body: @escaping @MainActor () -> Void) {
        guard isShown else {
            body()
            return
        }
        gone = body
    }

    /// Takes the prompt down as Cancel would, once; its answer, if it still comes, is the caller's to drop.
    package func dismiss() {
        let down = takeDown
        takeDown = nil
        down?()
        end()
    }

    /// The prompt was answered: nothing is left to take down.
    package func answered() {
        takeDown = nil
        end()
    }

    /// Tells the listener, once, that the prompt is gone.
    private func end() {
        let listener = gone
        gone = nil
        listener?()
    }
}

extension WindowPrompting {
    /// Asks `question` without the checkbox, answering the option's default (askers that draw no accessory).
    @discardableResult
    package func confirm(
        _ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void
    ) -> ShownPrompt {
        confirm(question, on: window) { answer($0, option.isOn) }
    }

    /// Chooses no conversation (askers that draw no chooser).
    @discardableResult
    package func chooseConversation(
        from choices: [ConversationChoice], on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }
}

/// A checkbox a question offers with its buttons (the alert's accessory): Remove Guest Account…'s "Leave
/// conversations", with its line under it.
nonisolated package struct ConfirmationOption: Sendable, Equatable {
    /// The checkbox's title.
    package let title: String
    /// The line under it.
    package let line: String
    /// Whether it starts checked.
    package let isOn: Bool

    /// An option from its parts.
    package init(title: String, line: String, isOn: Bool) {
        self.title = title
        self.line = line
        self.isOn = isOn
    }
}

/// A question that confirms or cancels one command.
nonisolated package struct Confirmation: Sendable, Equatable {
    /// The question.
    package let message: String
    /// What confirming does.
    package let detail: String
    /// The title of the confirming button.
    package let confirmTitle: String
    /// Whether confirming destroys something that cannot be brought back (signing out deletes the account's message
    /// keys): the confirming button is marked destructive and Return does not press it (HIG Alerts).
    package let destructive: Bool

    /// A question from its texts.
    package init(message: String, detail: String, confirmTitle: String, destructive: Bool = false) {
        self.message = message
        self.detail = detail
        self.confirmTitle = confirmTitle
        self.destructive = destructive
    }
}

/// The reaction the user chose.
nonisolated package enum ReactionChoice: Sendable, Equatable {
    /// This key, byte for byte as offered.
    case chosen(String)
    /// The user chose none.
    case cancelled
}

/// The conversation Forward… sends its copy to.
nonisolated package enum ConversationAnswer: Sendable, Equatable {
    /// This conversation.
    case chosen(RoomId)
    /// The user chose none.
    case cancelled
}

/// The person File › New Message writes to.
nonisolated package enum PersonAnswer: Sendable, Equatable {
    /// This user.
    case person(UserId)
    /// The user cancelled.
    case cancelled
}

/// The running app's questions: `NSAlert` sheets on the window, the reaction choice as a pop-up menu at the window's
/// centre, with Cancel answering Escape. Without a window nothing can be asked, so the command is cancelled.
///
/// A dismissed question, message or person prompt ends its sheet as Cancel does, whether the sheet shows or still waits
/// in the window's queue behind another sheet (`AccountUIScope.end(_:on:)`), so it never comes up after its account
/// left.
package final class SheetPrompts: WindowPrompting {
    /// Where the sheets begin: AppKit's in the running app.
    private let sheets: any WindowSheets

    /// The asker, beginning its sheets through `sheets`.
    package init(sheets: any WindowSheets = AppKitSheets()) {
        self.sheets = sheets
    }

    /// A yes-or-no sheet.
    @discardableResult
    package func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let alert = Self.alert(asking: question)
        let shown = self.shown(alert, on: window)
        sheets.begin(alert, on: window) { response in
            shown.answered()
            answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled)
        }
        return shown
    }

    /// A yes-or-no sheet with `option`'s checkbox and its line as the alert's accessory.
    @discardableResult
    package func confirm(
        _ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void
    ) -> ShownPrompt {
        guard let window else {
            answer(.cancelled, option.isOn)
            return .gone
        }
        let alert = Self.alert(asking: question)
        let box = Self.optionBox(option)
        let line = NSTextField(wrappingLabelWithString: option.line)
        line.font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        line.textColor = FabricColor.color(.metaText)
        let accessory = NSStackView(views: [box, line])
        accessory.orientation = .vertical
        accessory.alignment = .leading
        accessory.spacing = 4
        accessory.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)
        accessory.frame = NSRect(x: 0, y: 0, width: 260, height: accessory.fittingSize.height)
        alert.accessoryView = accessory
        let shown = self.shown(alert, on: window)
        sheets.begin(alert, on: window) { response in
            shown.answered()
            answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled, box.state == .on)
        }
        return shown
    }

    /// The checkbox of `option` in the alert's accessory: a system checkbox underneath (VoiceOver, Space and the click
    /// stay AppKit's) that draws Slack's mark (`PrefsChoiceMark`, C69) in place of the system's, as every checkbox
    /// Fabric shows does.
    package static func optionBox(_ option: ConfirmationOption) -> NSButton {
        let box = NSButton(checkboxWithTitle: option.title, target: nil, action: nil)
        box.image = PrefsChoiceMark.image(.checkbox, on: false, contrast: .standard)
        box.alternateImage = PrefsChoiceMark.image(.checkbox, on: true, contrast: .standard)
        box.imagePosition = .imageLeading
        box.state = option.isOn ? .on : .off
        return box
    }

    /// The alert that asks `question`: the confirming button first, then Cancel. A destructive question's confirming
    /// button is marked destructive and gives up Return, so only a deliberate click confirms it; Cancel keeps Escape.
    package static func alert(asking question: Confirmation) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = question.message
        alert.informativeText = question.detail
        let confirm = alert.addButton(withTitle: question.confirmTitle)
        alert.addButton(withTitle: AppCopy.cancel)
        if question.destructive {
            confirm.hasDestructiveAction = true
            confirm.keyEquivalent = ""
        }
        return alert
    }

    /// The prompt of `alert` on `window`: dismissing it ends the sheet as Cancel does.
    private func shown(_ alert: NSAlert, on window: NSWindow) -> ShownPrompt {
        ShownPrompt { [weak self, weak alert, weak window] in
            guard let self, let alert, let window else {
                return
            }
            end(alert, on: window)
        }
    }

    /// Ends `alert`'s sheet on `window` as Cancel does, while it is one of the window's sheets, shown or queued.
    private func end(_ alert: NSAlert, on window: NSWindow) {
        AccountUIScope.end(alert.window, on: sheets.holder(of: window))
    }

    /// A pop-up menu of the reactions; dismissing it chooses none. The menu tracks until it closes, so nothing is left
    /// to take down afterwards.
    @discardableResult
    package func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt {
        guard let window, let content = window.contentView else {
            answer(.cancelled)
            return .gone
        }
        let menu = NSMenu(title: AppCopy.react)
        let picker = ReactionMenuTarget()
        for key in choices {
            let item = NSMenuItem(title: key, action: #selector(ReactionMenuTarget.choose(_:)), keyEquivalent: "")
            item.target = picker
            item.representedObject = key
            menu.addItem(item)
        }
        let point = NSPoint(x: content.bounds.midX, y: content.bounds.midY)
        menu.popUp(positioning: nil, at: point, in: content)
        answer(picker.chosen.map(ReactionChoice.chosen) ?? .cancelled)
        return .gone
    }

    /// A sheet asking which conversation the copy goes to, the conversations in a pop-up button under the question, then
    /// Forward and Cancel; without a window or a conversation nothing is chosen.
    @discardableResult
    package func chooseConversation(
        from choices: [ConversationChoice], on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt {
        guard let window, !choices.isEmpty else {
            answer(.cancelled)
            return .gone
        }
        let alert = Self.alert(asking: Confirmation(message: AppCopy.forwardQuestion, detail: AppCopy.forwardDetail, confirmTitle: AppCopy.forwardConfirm))
        let conversations = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 260, height: 26), pullsDown: false)
        // Items are added one by one: two conversations may share a name, which `addItems(withTitles:)` would merge.
        for choice in choices {
            conversations.menu?.addItem(NSMenuItem(title: choice.name, action: nil, keyEquivalent: ""))
        }
        conversations.setAccessibilityLabel(AppCopy.forwardQuestion)
        alert.accessoryView = conversations
        let shown = self.shown(alert, on: window)
        sheets.begin(alert, on: window) { response in
            shown.answered()
            let index = conversations.indexOfSelectedItem
            guard response == .alertFirstButtonReturn, choices.indices.contains(index) else {
                answer(.cancelled)
                return
            }
            answer(.chosen(choices[index].room))
        }
        return shown
    }

    /// A sheet with the message and an OK button; without a window there is nobody to tell.
    @discardableResult
    package func inform(_ message: String, on window: NSWindow?) -> ShownPrompt {
        guard let window else {
            return .gone
        }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: AppCopy.ok)
        let shown = self.shown(alert, on: window)
        sheets.begin(alert, on: window) { _ in
            shown.answered()
        }
        return shown
    }

    /// A sheet with one text field for the Matrix ID; text that is not a Matrix ID asks again, and dismissing the prompt
    /// takes down whichever of its sheets shows.
    @discardableResult
    package func askForPerson(on window: NSWindow?, answer: @escaping @MainActor (PersonAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let slot = AlertSlot()
        let shown = ShownPrompt { [weak self, weak window] in
            guard let self, let window, let alert = slot.alert else {
                return
            }
            end(alert, on: window)
        }
        ask(on: window, detail: AppCopy.newMessageDetail, slot: slot, shown: shown, answer: answer)
        return shown
    }

    /// Asks for the person on `window`, with `detail` under the question; `slot` holds the sheet showing.
    private func ask(on window: NSWindow, detail: String, slot: AlertSlot, shown: ShownPrompt, answer: @escaping @MainActor (PersonAnswer) -> Void) {
        let alert = NSAlert()
        alert.messageText = AppCopy.newMessageQuestion
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = AppCopy.newMessagePlaceholder
        alert.accessoryView = field
        alert.addButton(withTitle: AppCopy.newMessageConfirm)
        alert.addButton(withTitle: AppCopy.cancel)
        alert.window.initialFirstResponder = field
        slot.alert = alert
        sheets.begin(alert, on: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else {
                shown.answered()
                answer(.cancelled)
                return
            }
            switch PersonEntry.read(field.stringValue) {
            case .person(let user):
                shown.answered()
                answer(.person(user))
            case .notAMatrixID:
                self?.ask(on: window, detail: AppCopy.newMessageInvalid, slot: slot, shown: shown, answer: answer)
            }
        }
    }
}

/// The sheet of New Message's person prompt that shows now (it asks again after text that is not a Matrix ID).
@MainActor
private final class AlertSlot {
    /// The alert showing.
    weak var alert: NSAlert?
}

/// Reads what the user typed as the person of New Message.
nonisolated package enum PersonEntry {
    /// The Matrix ID in `text` (surrounding spaces ignored), or that it is not one.
    package static func read(_ text: String) -> PersonEntryReading {
        guard let user = try? UserId(text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return .notAMatrixID
        }
        return .person(user)
    }
}

/// What the typed text of New Message names.
nonisolated package enum PersonEntryReading: Sendable, Equatable {
    /// This user.
    case person(UserId)
    /// The text is not a Matrix ID; the sheet asks again.
    case notAMatrixID
}

/// The target of the reaction menu's items: remembers the key chosen while the menu tracked.
private final class ReactionMenuTarget: NSObject {
    /// The key chosen, if any.
    var chosen: String?

    /// An item was chosen.
    @objc func choose(_ sender: NSMenuItem) {
        chosen = sender.representedObject as? String
    }
}
