package import AppKit
package import FabricCore
package import FabricUI

/// The questions the window's commands ask the user before they run: confirming Room › Leave, choosing a reaction for
/// Room › React, and naming the person of File › New Message. The running app asks with sheets on the window; tests
/// answer for the user, so a command's effect is checked without a click.
@MainActor
package protocol WindowPrompting: AnyObject {
    /// Asks `question` on `window` and calls `answer` once with the user's choice.
    func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void)
    /// Asks `question` with `option`'s checkbox on `window` and calls `answer` once with the user's choice and whether
    /// the box was checked.
    func confirm(_ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void)
    /// Offers the reactions of `choices` on `window` and calls `answer` once with the one chosen.
    func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void)
    /// Asks on `window` for the Matrix ID of the person to write to and calls `answer` once.
    func askForPerson(on window: NSWindow?, answer: @escaping @MainActor (PersonAnswer) -> Void)
    /// Tells the user `message` on `window` (a link that leads nowhere), with one button that closes it.
    func inform(_ message: String, on window: NSWindow?)
}

extension WindowPrompting {
    /// Asks `question` without the checkbox, answering the option's default (askers that draw no accessory).
    package func confirm(_ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void) {
        confirm(question, on: window) { answer($0, option.isOn) }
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

/// The person File › New Message writes to.
nonisolated package enum PersonAnswer: Sendable, Equatable {
    /// This user.
    case person(UserId)
    /// The user cancelled.
    case cancelled
}

/// The running app's questions: `NSAlert` sheets on the window, the reaction choice as a pop-up menu at the window's
/// centre, with Cancel answering Escape. Without a window nothing can be asked, so the command is cancelled.
package final class SheetPrompts: WindowPrompting {
    /// The asker.
    package init() {}

    /// A yes-or-no sheet.
    package func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) {
        guard let window else {
            answer(.cancelled)
            return
        }
        let alert = Self.alert(asking: question)
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled)
            }
        }
    }

    /// A yes-or-no sheet with `option`'s checkbox and its line as the alert's accessory.
    package func confirm(_ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void) {
        guard let window else {
            answer(.cancelled, option.isOn)
            return
        }
        let alert = Self.alert(asking: question)
        let box = NSButton(checkboxWithTitle: option.title, target: nil, action: nil)
        box.state = option.isOn ? .on : .off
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
        alert.beginSheetModal(for: window) { response in
            MainActor.assumeIsolated {
                answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled, box.state == .on)
            }
        }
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

    /// A pop-up menu of the reactions; dismissing it chooses none.
    package func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) {
        guard let window, let content = window.contentView else {
            answer(.cancelled)
            return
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
    }

    /// A sheet with the message and an OK button; without a window there is nobody to tell.
    package func inform(_ message: String, on window: NSWindow?) {
        guard let window else {
            return
        }
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: AppCopy.ok)
        alert.beginSheetModal(for: window) { _ in }
    }

    /// A sheet with one text field for the Matrix ID; text that is not a Matrix ID asks again.
    package func askForPerson(on window: NSWindow?, answer: @escaping @MainActor (PersonAnswer) -> Void) {
        ask(on: window, detail: AppCopy.newMessageDetail, answer: answer)
    }

    /// Asks for the person, with `detail` under the question.
    private func ask(on window: NSWindow?, detail: String, answer: @escaping @MainActor (PersonAnswer) -> Void) {
        guard let window else {
            answer(.cancelled)
            return
        }
        let alert = NSAlert()
        alert.messageText = AppCopy.newMessageQuestion
        alert.informativeText = detail
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.placeholderString = AppCopy.newMessagePlaceholder
        alert.accessoryView = field
        alert.addButton(withTitle: AppCopy.newMessageConfirm)
        alert.addButton(withTitle: AppCopy.cancel)
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard response == .alertFirstButtonReturn else {
                    answer(.cancelled)
                    return
                }
                switch PersonEntry.read(field.stringValue) {
                case .person(let user): answer(.person(user))
                case .notAMatrixID: self?.ask(on: window, detail: AppCopy.newMessageInvalid, answer: answer)
                }
            }
        }
    }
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
