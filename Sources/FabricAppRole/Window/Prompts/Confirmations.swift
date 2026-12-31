package import AppKit
package import FabricCore
internal import FabricComponents
package import FabricPresentation
package import FabricRuntime
package import FabricSync
package import FabricUI
internal import FabricRichText
internal import FabricStrings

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
    /// Offers a reaction from `anchor` (the control the request came from; the window's middle when nil): Slack's emoji
    /// picker with `choices` as Frequently used and every emoji, searchable (DESIGN.md C50); `answer` hears once.
    @discardableResult
    func chooseReaction(from choices: [String], anchor: NSView?, source: CGRect?, on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void)
        -> ShownPrompt
    /// Confirms a single action on a message. The preview and its action stay together.
    @discardableResult
    func confirmMessage(
        _ preview: MessagePreview, words: MessageConfirmationWords, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void
    ) -> ShownPrompt
    /// Shows on `window` the position Location is about to send, with a field for its description, and calls `answer`
    /// once: nothing is sent unless the user confirms.
    @discardableResult
    func confirmLocation(_ position: LocationPreview, on window: NSWindow?, answer: @escaping @MainActor (LocationAnswer) -> Void) -> ShownPrompt
    /// Asks on `window` for a link's words, starting as `text`, and its address (the composer's Add Link) and calls
    /// `answer` once.
    @discardableResult
    func askForLink(text: String, existingAddress: String?, on window: NSWindow?, answer: @escaping @MainActor (LinkAnswer) -> Void) -> ShownPrompt
    /// Asks on `window` for a link to open (File › Open Link…) and calls `answer` once.
    @discardableResult
    func askForLinkToOpen(on window: NSWindow?, answer: @escaping @MainActor (OpenLinkAnswer) -> Void) -> ShownPrompt
    /// Focuses the editor for Forward… immediately. The account supplies eligible rooms and the checked original together.
    @discardableResult
    func chooseConversation(
        _ request: ForwardRequest, on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt
    /// Tells the user `message` on `window` (a link that leads nowhere), with one button that closes it.
    @discardableResult
    func inform(_ message: String, on window: NSWindow?) -> ShownPrompt
    /// Tells the user `title`, what did not happen, with `detail`, why and what to do, under it, and one button that
    /// closes it (a refused moderation, C-425).
    @discardableResult
    func inform(_ title: String, detail: String, on window: NSWindow?) -> ShownPrompt
    /// Tells the user `message` on `window` with Try Again beside Cancel (a download that failed for a reason that may
    /// pass) and calls `answer` once with the button pressed; Escape and dismissal answer Cancel.
    @discardableResult
    func informRetrying(_ message: String, on window: NSWindow?, answer: @escaping @MainActor (RetryAnswer) -> Void) -> ShownPrompt
    /// Shows `alert` (DESIGN 3.24.8, an account suspended or locked) on `window` and calls `answer` once with the button
    /// pressed; Escape and dismissal answer OK.
    @discardableResult
    func alert(_ alert: RestrictionAlert, on window: NSWindow?, answer: @escaping @MainActor (RestrictionAlertButton) -> Void) -> ShownPrompt
    /// Asks on `window` for a day of `calendar` no later than `latest` (Jump to Date…) and calls `answer` once.
    @discardableResult
    func chooseDate(latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateAnswer) -> Void) -> ShownPrompt
    /// Asks on `window` for the first and the last day of `calendar` to search, no later than `latest`, starting on
    /// `initial` (the results page's Custom Range…), and calls `answer` once.
    @discardableResult
    func chooseDateRange(
        initial: ClosedRange<Date>, latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateRangeAnswer) -> Void
    ) -> ShownPrompt
    /// Asks `question` on `window` with a field for an optional reason (Remove…, Ban…, Report…) and calls `answer` once
    /// with the reason typed, empty for none.
    @discardableResult
    func askWithReason(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void) -> ShownPrompt
    /// Asks `question` on `window` with `options` in a menu, `selected` chosen at first, and calls `answer` once.
    @discardableResult
    func chooseOption(
        _ question: Confirmation, options: [String], selected: Int?, on window: NSWindow?, answer: @escaping @MainActor (OptionAnswer) -> Void
    ) -> ShownPrompt
    /// Asks `question` on `window` with one text field holding `initial` (`placeholder` while empty) and calls `answer`
    /// once with the text.
    @discardableResult
    func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt
    /// Asks for one value, using `validation` to explain invalid text before the question can close.
    @discardableResult
    func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?,
        validating validation: @escaping @MainActor (String) -> String?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt
    /// Asks for exactly one member of the room before opening the role question.
    @discardableResult
    func chooseRoleMember(
        _ question: Confirmation, picker: RoomRoleMemberPicker, on window: NSWindow?, answer: @escaping @MainActor (PersonSuggestion?) -> Void
    ) -> ShownPrompt
}

/// A question or message a `WindowPrompting` shows, until it is answered or dismissed.
@MainActor
package final class ShownPrompt {
    /// Takes the prompt down, while it shows.
    private var takeDown: (@MainActor () -> Void)?
    /// Hear that the prompt is gone (answered or dismissed), in the order they asked.
    private var gone: [@MainActor () -> Void] = []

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

    /// Runs `body` once the prompt is gone, answered or dismissed, after the bodies asked for before it.
    package func whenGone(_ body: @escaping @MainActor () -> Void) {
        guard isShown else {
            body()
            return
        }
        gone.append(body)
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

    /// Tells the listeners, once, that the prompt is gone.
    private func end() {
        let listeners = gone
        gone = []
        for listener in listeners {
            listener()
        }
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

    /// Offers the reactions without an anchor (askers that draw no picker).
    @discardableResult
    package func chooseReaction(
        from choices: [String], anchor: NSView?, source: CGRect?, on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void
    ) -> ShownPrompt {
        chooseReaction(from: choices, on: window, answer: answer)
    }

    /// Hosts without a preview still ask the same question as the visible window.
    @discardableResult
    package func confirmMessage(
        _ preview: MessagePreview, words: MessageConfirmationWords, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void
    ) -> ShownPrompt {
        let question = Confirmation(message: words.title, detail: words.question, confirmTitle: words.confirm,
                                    destructive: words.confirmStyle == .destructive, defaultButton: words.defaultButton)
        return confirm(question, on: window, answer: answer)
    }

    /// Asks the question without a field (askers that draw none): no reason.
    @discardableResult
    package func askWithReason(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void) -> ShownPrompt {
        confirm(question, on: window) { choice in
            answer(choice == .confirmed ? .confirmed(reason: "") : .cancelled)
        }
    }

    /// Chooses nothing (askers that draw no menu).
    @discardableResult
    package func chooseOption(
        _ question: Confirmation, options: [String], selected: Int?, on window: NSWindow?, answer: @escaping @MainActor (OptionAnswer) -> Void
    ) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }

    /// Asks nothing (askers that draw no field).
    @discardableResult
    package func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }

    /// Asks through an existing test or headless presenter and handles only a valid answer.
    @discardableResult
    package func askForText(
        _ question: Confirmation, placeholder: String, initial: String, on window: NSWindow?,
        validating validation: @escaping @MainActor (String) -> String?, answer: @escaping @MainActor (ReasonAnswer) -> Void
    ) -> ShownPrompt {
        askForText(question, placeholder: placeholder, initial: initial, on: window) { result in
            if case .confirmed(let text) = result, validation(text) != nil {
                answer(.cancelled)
            } else {
                answer(result)
            }
        }
    }

    /// A presenter without a member picker does not select a room member.
    @discardableResult
    package func chooseRoleMember(
        _ question: Confirmation, picker: RoomRoleMemberPicker, on window: NSWindow?, answer: @escaping @MainActor (PersonSuggestion?) -> Void
    ) -> ShownPrompt {
        answer(nil)
        return .gone
    }

    /// Opens no link (askers that draw no field).
    @discardableResult
    package func askForLinkToOpen(on window: NSWindow?, answer: @escaping @MainActor (OpenLinkAnswer) -> Void) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }

    /// Chooses no day (askers that draw no calendar).
    @discardableResult
    package func chooseDate(latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateAnswer) -> Void) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }

    /// Chooses no days (askers that draw no calendar).
    @discardableResult
    package func chooseDateRange(
        initial: ClosedRange<Date>, latest: Date, calendar: Calendar, on window: NSWindow?, answer: @escaping @MainActor (DateRangeAnswer) -> Void
    ) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }

    /// Chooses no conversation (askers that draw no chooser).
    @discardableResult
    package func chooseConversation(
        _ request: ForwardRequest, on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt {
        answer(.cancelled)
        return .gone
    }

}

/// The recipient field owns the keyboard before either store read completes.
/// The account only publishes into this request while its prompt is still open.
@MainActor
package final class ForwardRequest {
    let initial: ForwardSubject
    package var ready: ([ConversationChoice], ForwardSubject) -> Void = { _, _ in }

    init(_ initial: ForwardSubject) {
        self.initial = initial
    }
}

/// A checkbox a question offers above its buttons: Remove Guest Account…'s "Leave conversations", with its line under
/// it.
nonisolated package struct ConfirmationOption: Sendable, Equatable {
    /// The checkbox's title.
    package let title: String
    /// The line under it.
    package let line: String
    /// Whether it starts checked.
    package let isOn: Bool

    package init(title: String, line: String, isOn: Bool) {
        self.title = title
        self.line = line
        self.isOn = isOn
    }
}

/// How a question with a menu treats its original option.
nonisolated package enum OptionPromptBehavior: Sendable, Equatable {
    /// The initial choice already has meaning and can be confirmed.
    case choose
    /// The initial choice is the saved value. One option opens an additional prompt directly.
    case edit(alternate: Int)
}

/// A question that confirms or cancels one command.
nonisolated package struct Confirmation: Sendable, Equatable {
    /// The question.
    package let message: String
    /// What confirming does.
    package let detail: String
    /// The exact accounts to review before sending to a group.
    package let recipients: [String]
    /// The title of the confirming button.
    package let confirmTitle: String
    /// Whether confirming destroys something that cannot be brought back (signing out deletes the account's message
    /// keys): the confirming button is Slack's red and Return does not press it (HIG Alerts).
    package let destructive: Bool
    /// Which button Return presses: Cancel for a question whose safe answer is no.
    package let defaultButton: PromptDefaultButton
    /// Whether the confirming action reaches outside this Mac.
    package let reach: FirstClickReach
    /// The line under the question's field, when it asks with one; empty for none.
    package let fieldLine: String
    /// Whether the original selection can be confirmed.
    package let optionBehavior: OptionPromptBehavior
    /// The bounds of a native stepper beside a numeric field, when the question has one.
    package let stepperRange: ClosedRange<Int64>?
    /// A wider measurement for a choice prompt that starts a form.
    package let chooserWidth: CGFloat?

    /// The answers that have named commands in this question.
    nonisolated package enum ShortcutContext: Sendable, Equatable {
        /// Removing a damaged local file in Settings.
        case damagedFileRemoval
        /// Signing out a device from the open account's Devices pane.
        case deviceSignOut
        /// Sending an unrecognized slash command as a message.
        case sendAsText
        /// Attaching a paste that exceeds the message limit.
        case sendAsFile

        /// The configurable commands of the native answer buttons.
        var commands: (cancel: ShortcutCommand, confirm: ShortcutCommand) {
            switch self {
            case .damagedFileRemoval: (SearchCallFileShortcuts.cancelDamagedRemoval, SearchCallFileShortcuts.confirmDamagedRemoval)
            case .deviceSignOut: (SearchCallFileShortcuts.cancelDeviceSignOut, SearchCallFileShortcuts.confirmDeviceSignOut)
            case .sendAsText: (ComposerShortcuts.cancelPrompt, ComposerShortcuts.sendUnknownCommand)
            case .sendAsFile: (ComposerShortcuts.cancelPrompt, ComposerShortcuts.sendLongPaste)
            }
        }
    }

    /// The scoped commands of this question, when it has them.
    package let shortcuts: ShortcutContext?
    /// The dismissing button's title where the question words it itself ("Keep Invitation"), nil for the app's Cancel.
    package let cancelTitle: String?
    /// How wide the confirming button is (the account departures share one width, B-78).
    package let confirmSpan: PromptConfirmSpan

    /// A question from its texts.
    package init(
        message: String, detail: String, confirmTitle: String, destructive: Bool = false, defaultButton: PromptDefaultButton = .confirm,
        reach: FirstClickReach = .others,
        fieldLine: String = "", optionBehavior: OptionPromptBehavior = .choose, stepperRange: ClosedRange<Int64>? = nil,
        chooserWidth: CGFloat? = nil, shortcuts: ShortcutContext? = nil, cancelTitle: String? = nil, confirmSpan: PromptConfirmSpan = .ownTitle,
        identifying member: UserId? = nil, recipients: [String] = []
    ) {
        self.confirmSpan = confirmSpan
        self.cancelTitle = cancelTitle
        self.message = message
        self.recipients = recipients
        // Keep the actual account on its own line even when the display name fills the heading.
        self.detail = member.map { "\u{2068}\($0.rawValue)\u{2069}\n" + detail } ?? detail
        self.confirmTitle = confirmTitle
        self.destructive = destructive
        self.defaultButton = defaultButton
        self.reach = reach
        self.fieldLine = fieldLine
        self.optionBehavior = optionBehavior
        self.stepperRange = stepperRange
        self.chooserWidth = chooserWidth
        self.shortcuts = shortcuts
    }
}

/// What the user pressed on a failure said with Try Again.
nonisolated package enum RetryAnswer: Sendable, Equatable {
    case tryAgain
    /// Cancel, Escape or a dismissal.
    case cancelled
}

/// A prompting that has no failure sheet of its own says the failure with OK alone, and nothing is asked again.
extension WindowPrompting {
    /// `inform` of the title and its detail as one message.
    @discardableResult
    package func inform(_ title: String, detail: String, on window: NSWindow?) -> ShownPrompt {
        inform(detail.isEmpty ? title : title + " " + detail, on: window)
    }

    /// `inform`, answering Cancel.
    @discardableResult
    package func informRetrying(_ message: String, on window: NSWindow?, answer: @escaping @MainActor (RetryAnswer) -> Void) -> ShownPrompt {
        let shown = inform(message, on: window)
        answer(.cancelled)
        return shown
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
    case chosen(RoomId)
    /// This conversation, after the comment written, formatted as the composer sends it.
    case chosenWithComment(RoomId, comment: FirstMessage)
    /// The user chose none.
    case cancelled
}

/// The answer to a question asked with a reason field.
nonisolated package enum ReasonAnswer: Sendable, Equatable {
    /// Confirmed, with the reason typed (empty for none).
    case confirmed(reason: String)
    case cancelled
}

/// The option chosen in a menu question.
nonisolated package enum OptionAnswer: Sendable, Equatable {
    /// The option at this index.
    case chosen(Int)
    case cancelled
}

/// The day Jump to Date… opens the conversation at.
nonisolated package enum DateAnswer: Sendable, Equatable {
    /// A moment of this day.
    case chosen(Date)
    /// The user chose none.
    case cancelled
}

/// The answer to the results page's Custom Range….
nonisolated package enum DateRangeAnswer: Sendable, Equatable {
    /// The first and the last day to search, both in.
    case chosen(ClosedRange<Date>)
    /// The user chose none.
    case cancelled
}

/// The running app's questions: Slack's own confirm dialogs (`PromptSheet`) as sheets on the window, never the system's
/// alert; the reaction choice as Slack's emoji picker anchored to the control it came from (`EmojiPickerController`); the delete
/// question as Slack's "Delete message" modal (`DeleteMessageModal`), Escape cancelling each. Without a window nothing
/// can be asked, so the command is cancelled. Before a prompt begins, its window is brought forward where it must be
/// (`windows`, `PromptWindows`): while the run asks for the built-in display beside another one, a closed or never-shown
/// window is placed there and shown, since AppKit would otherwise run the sheet as a window of its own on the main
/// display. On a miniaturised window or one that went away with the hidden app the prompt waits and shows when the
/// window comes back. With no target (no request, or one display) the prompt begins on its window as it is, as it
/// always did: on a closed window AppKit runs it at once as a window of its own, on a miniaturised or hidden one it
/// waits for the window.
///
/// A dismissed question, message or person prompt ends its sheet as Cancel does, whether the sheet shows or still waits
/// in the window's queue behind another sheet (`AccountUIScope.end(_:on:)`), so it never comes up after its account
/// left.
package final class SheetPrompts: WindowPrompting {
    /// Where the sheets begin: AppKit's in the running app.
    private let sheets: any WindowSheets
    /// What brings an ordered-out window forward before a prompt begins on it.
    private let windows: PromptWindows
    /// The skin tone the reaction picker draws in and keeps, the message boxes' own.
    package var emojiPreferences = ComposerFormattingPreference()

    /// The asker, beginning its sheets through `sheets` once `windows` brought their window forward where it must.
    package init(sheets: any WindowSheets = AppKitSheets(), windows: PromptWindows) {
        self.sheets = sheets
        self.windows = windows
    }

    /// A yes-or-no sheet.
    @discardableResult
    package func confirm(_ question: Confirmation, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let sheet = Self.sheet(asking: question)
        let shown = begin(sheet, on: window) { response in
            answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled)
        }
        return shown
    }

    /// A yes-or-no sheet with `option`'s checkbox and its line under the question.
    @discardableResult
    package func confirm(
        _ question: Confirmation, option: ConfirmationOption, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer, Bool) -> Void
    ) -> ShownPrompt {
        guard let window else {
            answer(.cancelled, option.isOn)
            return .gone
        }
        let sheet = PromptSheet(question: Self.words(of: question), option: PromptOption(title: option.title, line: option.line, isOn: option.isOn))
        _ = sheet.view
        let box = sheet.checkbox
        return begin(sheet, on: window) { response in
            answer(response == .alertFirstButtonReturn ? .confirmed : .cancelled, box?.isOn ?? option.isOn)
        }
    }

    /// The sheet that asks `question`: Cancel outlined, then the confirming button filled. A destructive question's
    /// confirming button is Slack's red and gives up Return, so only a deliberate click confirms it; Cancel keeps Escape.
    package static func sheet(asking question: Confirmation) -> PromptSheet {
        let sheet = PromptSheet(question: words(of: question))
        _ = sheet.view
        if let commands = question.shortcuts?.commands {
            sheet.registerAnswerShortcuts(cancel: commands.cancel, confirm: commands.confirm)
        }
        return sheet
    }

    /// The sheet's words of `question`, with its own dismissing title or the app's Cancel.
    static func words(of question: Confirmation) -> PromptQuestion {
        PromptQuestion(
            title: question.message, detail: question.detail, confirm: question.confirmTitle, cancel: question.cancelTitle ?? AppCopy.cancel,
            destructive: question.destructive,
            defaultButton: question.defaultButton, reach: question.reach, fieldLine: question.fieldLine, confirmSpan: question.confirmSpan,
            recipients: question.recipients)
    }

    /// Begins `sheet` on `window` through the window's sheets, its presses ending it there, once the window is brought
    /// forward where it must be (`PromptWindows.bringForward(toAskOn:)`); `ended` hears the response once. The prompt it
    /// returns ends the sheet as Cancel does when dismissed.
    func begin(_ sheet: PromptSheet, on window: NSWindow, ended: @escaping @MainActor (NSApplication.ModalResponse) -> Void) -> ShownPrompt {
        windows.bringForward(toAskOn: window)
        let holder = sheets.holder(of: window)
        let sheetWindow = sheet.window
        // Over a sheet (the details sheet), a prompt shows at once as its child: an AppKit sheet begun on it as the
        // question before was ending stayed off screen, so a two-step question never showed its second step (B11).
        if window is SheetWindow {
            sheetWindow.presentsAtOnce = true
        } else if window is ShellWindow, sheetWindow.centeredSize == nil {
            // Slack's dialog shows and goes in one frame, only the dim behind it fading, where AppKit's sheet slid and faded.
            let size = sheet.preferredContentSize
            sheetWindow.centeredSize = size == .zero ? sheetWindow.frame.size : size
        }
        let shown = self.shown(sheetWindow, on: window)
        let answer = PromptAnswerOnce { response in
            shown.answered()
            ended(response)
        }
        // The answer goes as the prompt's own button ends it, once the sheet is taken away: over the details sheet AppKit
        // took the prompt away but called its completion only when the details closed, which dropped the first answer
        // of every two-step question (B11, 2026-11-28). A later completion, or one for a prompt dismissed, answers once.
        sheet.onEnd = { [weak holder, weak sheetWindow] response in
            if let holder, let sheetWindow {
                holder.endSheet(sheetWindow, returnCode: response)
            }
            answer.give(response)
        }
        sheets.begin(sheetWindow, on: window) { response in
            answer.give(response)
        }
        return shown
    }

    /// The prompt of `sheet` on `window`: dismissing it ends the sheet as Cancel does.
    private func shown(_ sheet: NSWindow, on window: NSWindow) -> ShownPrompt {
        ShownPrompt { [weak self, weak sheet, weak window] in
            guard let self, let sheet, let window else {
                return
            }
            end(sheet, on: window)
        }
    }

    /// Ends `sheet` on `window` as Cancel does, while it is one of the window's sheets, shown or queued.
    private func end(_ sheet: NSWindow, on window: NSWindow) {
        AccountUIScope.end(sheet, on: sheets.holder(of: window))
    }

    /// The emoji picker from the window's middle (Room › React with no row to anchor to), once the window is brought forward
    /// where it must be (`PromptWindows.bringForward(toAskOn:)`).
    @discardableResult
    package func chooseReaction(from choices: [String], on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void) -> ShownPrompt {
        chooseReaction(from: choices, anchor: nil, on: window, answer: answer)
    }

    /// Slack's emoji picker anchored to `anchor`, the message boxes' picker, `choices` as Frequently Used; choosing none,
    /// Escape or a click outside, answers cancelled. Dismissing the prompt takes the picker down.
    @discardableResult
    package func chooseReaction(
        from choices: [String], anchor: NSView?, source: CGRect? = nil, on window: NSWindow?, answer: @escaping @MainActor (ReactionChoice) -> Void
    ) -> ShownPrompt {
        guard let window, let content = window.contentView else {
            answer(.cancelled)
            return .gone
        }
        windows.bringForward(toAskOn: window)
        let slot = PromptSlot()
        let picker = EmojiPickerController(preferences: emojiPreferences, presentation: .onScreen, frequentlyUsed: choices)
        picker.onChoose = { emoji in
            slot.shown?.answered()
            answer(.chosen(emoji))
        }
        picker.onCancel = {
            slot.shown?.answered()
            answer(.cancelled)
        }
        let size = EmojiPickerController.size
        let rect = anchor == nil ? NSRect(x: content.bounds.midX - size.width / 2, y: content.bounds.midY, width: 0, height: 0) : source
        picker.show(from: anchor ?? content, placement: .reaction(rect: rect))
        guard picker.isShown else {
            answer(.cancelled)
            return .gone
        }
        let shown = ShownPrompt { [weak picker] in
            picker?.close()
        }
        slot.shown = shown
        return shown
    }

    /// The preview, wording and initial keyboard action belong to the same request.
    @discardableResult
    package func confirmMessage(
        _ preview: MessagePreview, words: MessageConfirmationWords, on window: NSWindow?, answer: @escaping @MainActor (PromptAnswer) -> Void
    ) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        windows.bringForward(toAskOn: window)
        let slot = PromptSlot()
        guard
            let modal = DeleteMessageModal.show(preview, words: words, in: window, answer: { confirmed in
                slot.shown?.answered()
                answer(confirmed ? .confirmed : .cancelled)
            })
        else {
            answer(.cancelled)
            return .gone
        }
        let shown = ShownPrompt { [weak modal] in
            modal?.close(confirmed: false)
        }
        slot.shown = shown
        return shown
    }

    /// Slack's "Forward this message" modal over the window: a search for the conversation, a comment, the message
    /// forwarded, then Copy Link and Forward; without a window or a conversation nothing is chosen. Dismissing the prompt
    /// cancels it.
    @discardableResult
    package func chooseConversation(
        _ request: ForwardRequest, on window: NSWindow?, answer: @escaping @MainActor (ConversationAnswer) -> Void
    ) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        windows.bringForward(toAskOn: window)
        let slot = PromptSlot()
        guard
            let modal = ForwardMessageModal.show([], subject: request.initial, in: window, answer: { result in
                slot.shown?.answered()
                switch result {
                case .forward(let room, .some(let comment)): answer(.chosenWithComment(room, comment: comment))
                case .forward(let room, .none): answer(.chosen(room))
                case .cancelled: answer(.cancelled)
                }
            })
        else {
            answer(.cancelled)
            return .gone
        }
        request.ready = { [weak modal] choices, message in
            guard let modal, modal.isShown else { return }
            modal.card.offer(Self.recipients(choices, about: message), message: message)
        }
        let shown = ShownPrompt { [weak modal] in
            modal?.close(.cancelled)
        }
        slot.shown = shown
        return shown
    }

    private static func recipients(_ choices: [ConversationChoice], about message: ForwardSubject) -> [ForwardRecipient] {
        let names = ConversationChoice.display(choices)
        // Resolve common prefixes before filtering. Selecting or narrowing to
        // one result must not hide the part that distinguishes its address.
        var identities: [RoomId: String] = [:]
        for index in choices.indices { identities[choices[index].room] = names[index].identity }
        let labels = RoomListItem.addressLabels(identities, own: message.own)
        return choices.indices.map { index in
            ForwardRecipient(
                room: choices[index].room, name: names[index].title, face: choices[index].face, identity: labels[choices[index].room],
                own: choices[index].own, presence: choices[index].presence, addresses: choices[index].addresses)
        }
    }

    /// The restriction alert as Slack's one-button alert: Contact Server Support… before OK when the alert offers it.
    @discardableResult
    package func alert(_ alert: RestrictionAlert, on window: NSWindow?, answer: @escaping @MainActor (RestrictionAlertButton) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.ok)
            return .gone
        }
        let other = alert.buttons.contains(.contactServerSupport) ? RestrictionAlertButton.contactServerSupport.title : nil
        let sheet = PromptSheet(alert: alert.title, detail: alert.message, ok: RestrictionAlertButton.ok.title, other: other)
        _ = sheet.view
        return begin(sheet, on: window) { response in
            answer(response == .alertSecondButtonReturn ? .contactServerSupport : .ok)
        }
    }

    /// A sheet with the message and an OK button; without a window there is nobody to tell.
    @discardableResult
    package func inform(_ message: String, on window: NSWindow?) -> ShownPrompt {
        guard let window else {
            return .gone
        }
        let sheet = PromptSheet(message: message, ok: AppCopy.ok)
        _ = sheet.view
        return begin(sheet, on: window) { _ in }
    }

    /// Slack's one-button alert: the title in the sheet's title, the detail under it and OK; without a window there is
    /// nobody to tell.
    @discardableResult
    package func inform(_ title: String, detail: String, on window: NSWindow?) -> ShownPrompt {
        guard let window else {
            return .gone
        }
        let sheet = PromptSheet(alert: title, detail: detail, ok: AppCopy.ok, other: nil)
        _ = sheet.view
        return begin(sheet, on: window) { _ in }
    }

    /// A sheet with the message, Try Again and Cancel; without a window there is nobody to ask.
    @discardableResult
    package func informRetrying(_ message: String, on window: NSWindow?, answer: @escaping @MainActor (RetryAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let sheet = PromptSheet(question: PromptQuestion(title: message, detail: "", confirm: L10n.mediaOpenTryAgain(), cancel: AppCopy.cancel, destructive: false))
        _ = sheet.view
        return begin(sheet, on: window) { response in
            answer(response == .alertFirstButtonReturn ? .tryAgain : .cancelled)
        }
    }
}

/// The composer's Add Link as Slack asks it.
extension SheetPrompts {
    /// Slack's Add link dialog's width.
    package static let linkSheetWidth: CGFloat = 520

    /// Start at the address when the words are already present. Removing a link keeps the original words.
    @discardableResult
    package func askForLink(text: String, existingAddress: String? = nil, on window: NSWindow?, answer: @escaping @MainActor (LinkAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let words = FormTextBox(dialogInput: text, placeholder: "")
        let address = FormTextBox(dialogInput: existingAddress ?? "", placeholder: L10n.composerLinkExample())
        let title = existingAddress == nil ? L10n.composerLinkTitle() : L10n.composerLinkEditTitle()
        let question = PromptQuestion(title: title, detail: "", confirm: L10n.composerLinkSave(), cancel: AppCopy.cancel, reach: .onlyHere)
        let sheet = PromptSheet(
            question: question, fields: [(L10n.composerLinkText(), words), (L10n.composerLinkAddress(), address)], focused: text.isEmpty ? 0 : 1,
            width: Self.linkSheetWidth, other: existingAddress == nil ? nil : L10n.composerLinkRemove())
        _ = sheet.view
        sheet.registerAnswerShortcuts(cancel: ComposerShortcuts.cancelPrompt, confirm: ComposerShortcuts.applyLink)
        // Use the space reserved below Link. Don't move the editor or announce
        // an error on each keystroke while the user is finishing an address.
        sheet.errorLabel?.textColor = FabricColor.color(.metaText)
        sheet.errorLabel?.maximumNumberOfLines = 1
        sheet.errorLabel?.lineBreakMode = .byTruncatingTail
        // A bare address should never keep showing the old destination. Stop following it as soon as
        // the user supplies their own label.
        let showsEmail = "mailto:" + text == existingAddress
        var followsAddress = text == existingAddress || showsEmail
        words.onChange = { _ in followsAddress = false }
        address.onChange = { [weak sheet, weak address, weak words] text in
            let link = ComposerTypingRules.linkAddress(text)
            if followsAddress {
                words?.field.stringValue = showsEmail && text.hasPrefix("mailto:") ? String(text.dropFirst("mailto:".count)) : text
            }
            sheet?.confirmButton?.isEnabled = link != nil
            let hint: String?
            if let link {
                hint = link.inferred ? L10n.composerLinkDestination(address: link.url.shownAddress) : nil
            } else {
                hint = text.isEmpty ? nil : L10n.composerLinkInvalid()
            }
            sheet?.errorLabel?.stringValue = hint ?? ""
            sheet?.errorLabel?.isHidden = hint == nil
            sheet?.errorLabel?.toolTip = hint
            address?.field.setAccessibilityHelp(hint ?? L10n.composerLinkExample())
        }
        address.onChange?(address.field.stringValue)
        sheet.confirms = { _ in ComposerTypingRules.linkAddress(address.field.stringValue) != nil }
        for box in [words, address] {
            box.onReturn = { [weak sheet] in
                sheet?.confirmButton?.performClick(nil)
            }
        }
        return begin(sheet, on: window) { response in
            if response == .alertSecondButtonReturn, existingAddress != nil {
                answer(.remove)
                return
            }
            guard response == .alertFirstButtonReturn, let link = ComposerTypingRules.linkAddress(address.field.stringValue) else {
                answer(.cancelled)
                return
            }
            answer(.link(link.url, text: words.field.stringValue))
        }
    }
}

/// The composer's Location as a sheet that waits for the user.
extension SheetPrompts {
    /// The Location sheet on `window`: the position and how far off it may be, a Description field with the focus, and
    /// Send Location; Return in the field sends.
    @discardableResult
    package func confirmLocation(_ position: LocationPreview, on window: NSWindow?, answer: @escaping @MainActor (LocationAnswer) -> Void) -> ShownPrompt {
        guard let window else {
            answer(.cancelled)
            return .gone
        }
        let description = FormTextBox(placeholder: L10n.locationDescriptionPlaceholder())
        let sheet = PromptSheet(
            question: PromptQuestion(
                title: position.title, detail: L10n.locationConfirmDetail(coordinates: position.coordinates, metres: position.metres),
                confirm: L10n.locationSend(), cancel: AppCopy.cancel),
            fields: [(L10n.locationDescription(), description)])
        _ = sheet.view
        description.onReturn = { [weak sheet] in
            sheet?.confirmButton?.performClick(nil)
        }
        return begin(sheet, on: window) { response in
            answer(response == .alertFirstButtonReturn ? .send(description: description.field.stringValue) : .cancelled)
        }
    }
}

/// The position the Location sheet shows before anything is sent.
nonisolated package struct LocationPreview: Sendable, Equatable {
    /// The coordinates as the message's `geo:` URI writes them, "51.5007, -0.1246".
    package let coordinates: String
    /// How many metres the position may be off, rounded up.
    package let metres: Int
    /// The name of the conversation it goes to.
    package let conversation: String
    /// Whether it goes into a thread of that conversation (Location chosen in the thread's message box), not its main
    /// timeline.
    package let inThread: Bool

    /// The preview of `fix`, to be sent to the conversation named `conversation`, into a thread of it when `inThread`.
    package init(_ fix: LocationFix, conversation: String, inThread: Bool = false) {
        coordinates = "\(Self.degrees(fix.latitude)), \(Self.degrees(fix.longitude))"
        metres = Int(fix.accuracy.rounded(.up))
        self.conversation = conversation
        self.inThread = inThread
    }

    /// The sheet's title: where the position goes, in words ("Send your location to the thread in “Design review”?").
    package var title: String {
        inThread ? L10n.locationConfirmTitleThread(conversation: conversation) : L10n.locationConfirmTitle(conversation: conversation)
    }

    /// `value` with at most five decimals and no trailing zeros, as RFC 5870 coordinates are written.
    private static func degrees(_ value: Double) -> String {
        let rounded = (value * 100_000).rounded() / 100_000
        return rounded == rounded.rounded() ? String(Int(rounded)) : String(rounded)
    }
}

/// The user's answer to the Location sheet.
nonisolated package enum LocationAnswer: Sendable, Equatable {
    /// Send the position, with this description (empty for none).
    case send(description: String)
    /// Send nothing.
    case cancelled
}

/// The prompt of a picker or modal that answers later, filled in once it is made.
@MainActor
private final class PromptSlot {
    var shown: ShownPrompt?
}

/// A prompt's answer, given once: by its own button or by the sheets ending it, whichever comes first.
@MainActor
final class PromptAnswerOnce {
    /// Hears the answer, until it is given.
    private var answer: (@MainActor (NSApplication.ModalResponse) -> Void)?

    /// An answer `answer` hears once.
    init(_ answer: @escaping @MainActor (NSApplication.ModalResponse) -> Void) {
        self.answer = answer
    }

    /// Gives `response`, the first time only.
    func give(_ response: NSApplication.ModalResponse) {
        let listener = answer
        answer = nil
        listener?(response)
    }
}
