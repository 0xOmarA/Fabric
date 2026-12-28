package import AppKit
package import FabricComponents
internal import FabricCore
package import FabricSync
internal import FabricStrings
internal import FabricTextLayout

/// The poll the composer's poll editor is writing (DESIGN.md C44, "Poll editor"): its choices, whether results show while
/// it is open, and whether a vote may choose several answers. The question is the composer's own text.
///
/// The choices always end with one empty field, "Choice 3" at first, which becomes a choice when typed into and is
/// followed by a new empty field, up to twenty choices; there are never fewer than three fields.
///
/// ```swift
/// var draft = ComposerPollDraft()
/// draft.setChoice(0, "Tuesday"); draft.setChoice(1, "Wednesday")
/// draft.start(question: "Which day?")  // a PollStartDraft with two answers
/// ```
nonisolated package struct ComposerPollDraft: Sendable, Equatable {
    /// The fields' texts, the last one empty while fewer than twenty choices are written.
    package private(set) var choices: [String] = ["", "", ""]
    /// Whether results show while the poll is open.
    package var disclosure: PollStartDisclosure = .disclosed
    /// Whether a vote may choose several answers.
    package var allowsMultiple = false

    /// A new poll with three empty fields, disclosed, one answer per vote.
    package init() {}

    /// Keep the exact field order, including any unfinished blanks between answers. Each field is
    /// encoded separately so punctuation, line breaks and comment delimiters stay inside the value.
    var storedFields: String {
        let options = [disclosure == .disclosed ? "open" : "end", allowsMultiple ? "many" : "one"]
        return (options + choices.map { Data($0.utf8).base64EncodedString() }).joined(separator: ",")
    }

    init?(storedFields: Substring) {
        let fields = storedFields.split(separator: ",", omittingEmptySubsequences: false)
        guard (5...PollStartDraft.mostAnswers + 2).contains(fields.count),
            fields[0] == "open" || fields[0] == "end", fields[1] == "many" || fields[1] == "one" else { return nil }
        var answers: [String] = []
        for field in fields.dropFirst(2) {
            guard let data = Data(base64Encoded: String(field)), let answer = String(data: data, encoding: .utf8) else { return nil }
            answers.append(answer)
        }
        choices = answers
        disclosure = fields[0] == "open" ? .disclosed : .undisclosed
        allowsMultiple = fields[1] == "many"
    }

    package var answers: [String] {
        choices.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Writes `text` into the field at `index`; typing into the last empty field adds a new empty one after it, up to
    /// twenty.
    package mutating func setChoice(_ index: Int, _ text: String) {
        guard choices.indices.contains(index) else {
            return
        }
        choices[index] = text
        if index == choices.count - 1, !text.isEmpty, choices.count < PollStartDraft.mostAnswers {
            choices.append("")
        }
    }

    /// Removes the field at `index`, a field after the second that is not the trailing empty one.
    package mutating func removeChoice(_ index: Int) {
        guard removable(index) else {
            return
        }
        choices.remove(at: index)
        if choices.last?.isEmpty == false, choices.count < PollStartDraft.mostAnswers {
            choices.append("")
        }
        while choices.count < 3 {
            choices.append("")
        }
    }

    /// Whether the field at `index` has a remove button: a field after the second, not the trailing empty one.
    package func removable(_ index: Int) -> Bool {
        index >= ComposerPollChoiceList.firstRemovableChoice && choices.indices.contains(index)
            && !(index == choices.count - 1 && choices[index].isEmpty)
    }

    /// The poll to start with `question`: nil until there is a question and two choices (C44: Send is tinted then).
    package func start(question: String) -> PollStartDraft? {
        PollStartDraft(question: question, answers: choices, disclosure: disclosure, allowsMultiple: allowsMultiple)
    }
}

/// The poll editor's band in the composer's glass (DESIGN.md C44): a header row with "Poll" in 13 pt Semibold, the options
/// pull-down (Disclosed, Undisclosed, a separator, "Allow Multiple Answers" as a checked item) and an `xmark` that cancels
/// the poll, then the choice fields, 32 pt fill rows 6 pt apart, each after the second with a trailing
/// `xmark.circle.fill` remove button while it holds a choice. The question stays above the scrollable answers.
package final class ComposerPollEditorRow: ComposerBandView, NSTextFieldDelegate {
    static let headerHeight = ComposerPollChoiceList.headerHeight
    static let fieldHeight = ComposerPollChoiceList.fieldHeight
    /// Between two choice fields.
    static let fieldGap = ComposerPollChoiceList.fieldGap

    /// "Poll".
    private let title = ComposerPickerText.label(
        font: FabricFont.font(size: ComposerPickerText.titleSize, weight: .semibold, design: .standard),
        ink: FabricColor.color(.composerText), text: "Answer choices")
    /// The options pull-down.
    package let options = ComposerPollHeader.options(font: FabricFont.font(.composerFillQuote), spoken: L10n.pollEditorOptions())
    /// The ✕ that cancels the poll.
    package let close = IconButton(symbol: SymbolUse(.xmark, ComposerPollHeader.glyphSize), tint: .iconButtonGlyph, label: L10n.pollEditorCancel(), shape: .composer)
    /// The choice viewport scrolls without moving the header or question.
    package let choiceList = ComposerPollChoiceList()
    /// The choice fields, in order.
    package private(set) var fields: [NSTextField] = []
    /// The remove buttons, by field.
    package private(set) var removeButtons: [IconButton] = []
    package private(set) var draft = ComposerPollDraft()
    /// Tracks the native field editor before any text has been changed.
    private var focusObservation: NSKeyValueObservation?
    /// The one choice that currently owns the native editor.
    private weak var focusedChoice: ComposerPollChoiceField?
    /// Sidebar navigation can move focus before the room hands off its draft.
    var lastAnswer: DraftEditingPosition.Answer?
    private var answerSelection: NotificationObservation?

    var editingAnswer: DraftEditingPosition.Answer? {
        guard let field = focusedChoice, let editor = field.currentEditor() as? NSTextView else { return lastAnswer }
        return DraftEditingPosition.Answer(index: field.tag, selection: editor.selectedRange())
    }

    func resume(_ answer: DraftEditingPosition.Answer, in window: NSWindow) -> NSTextView? {
        guard fields.indices.contains(answer.index) else { return nil }
        let field = fields[answer.index]
        let length = field.stringValue.utf16.count
        guard FormKit.window(of: field) === window, !field.isHiddenOrHasHiddenAncestor,
              answer.selection.location <= length, answer.selection.length <= length - answer.selection.location,
              window.makeFirstResponder(field), let editor = field.currentEditor() as? NSTextView else { return nil }
        editor.setSelectedRange(answer.selection)
        choiceList.choices.scrollToVisible(field.frame)
        return editor
    }

    /// A field's text changed: index and text.
    package var choiceChanged: @MainActor (Int, String) -> Void = { _, _ in }
    /// A remove button was pressed.
    package var choiceRemoved: (@MainActor (Int) -> Void)?
    /// An option of the pull-down was chosen.
    package var optionChosen: @MainActor (ComposerPollOption) -> Void = { _ in }
    /// Return in a choice field.
    package var returnPressed: @MainActor () -> Void = {}
    /// Escape in a choice field.
    package var escapePressed: @MainActor () -> Void = {}

    /// The band's height for `draft`: the header, the fields and their gaps, 6 pt under them and the rule.
    package static func height(of draft: ComposerPollDraft) -> CGFloat {
        headerHeight + ComposerPollChoiceList.contentHeight(fields: draft.choices.count) + ComposerPollChoiceList.footerHeight
    }

    /// An empty editor.
    package init() {
        super.init(ruled: true)
        identifier = NSUserInterfaceItemIdentifier("fabric.part.poll-editor")
        close.identifier = NSUserInterfaceItemIdentifier("fabric.part.poll-cancel")
        addSubview(choiceList)
        for view in [title, options, close] as [NSView] {
            addSubview(view)
        }
    }

    /// Follows keyboard traversal even before the choice emits an editing notification.
    override package func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservation = FormKit.window(of: self)?.observe(\.firstResponder, options: [.initial]) { [weak self] window, _ in
            MainActor.assumeIsolated { self?.updateChoiceFocus(window.firstResponder) }
        }
        if focusObservation == nil { focusChoice(nil) }
    }

    /// Shows `draft`: the pull-down's checks, and a field per choice with its placeholder and remove button.
    package func show(_ draft: ComposerPollDraft) {
        self.draft = draft
        showChoicePosition()
        rebuildOptions()
        while fields.count < draft.choices.count {
            let field = ComposerPollChoiceField(fill: FabricColor.color(.tileFill), focusInk: FabricColor.color(.link))
            field.font = FabricFont.font(.composerFillQuote)
            field.identifier = NSUserInterfaceItemIdentifier("fabric.part.poll-choice")
            field.delegate = self
            choiceList.choices.addSubview(field)
            fields.append(field)
            let remove = IconButton(
                symbol: SymbolUse(.xmarkCircleFill, ComposerPollHeader.glyphSize), tint: .iconButtonGlyph, label: L10n.pollEditorRemoveChoice(), shape: .composer)
            remove.target = self
            remove.action = #selector(removeChoice(_:))
            choiceList.choices.addSubview(remove)
            removeButtons.append(remove)
        }
        for (index, field) in fields.enumerated() {
            let shown = index < draft.choices.count
            field.tag = index
            removeButtons[index].tag = index
            field.isHidden = !shown
            removeButtons[index].isHidden = !shown || !draft.removable(index)
            guard shown else {
                continue
            }
            if field.stringValue != draft.choices[index] {
                field.stringValue = draft.choices[index]
            }
            let placeholder = L10n.pollEditorChoice(number: index + 1)
            field.placeholderString = placeholder
            field.setVoiceOverLabel(placeholder)
        }
        needsLayout = true
    }

    /// The pull-down's items: its title, Disclosed and Undisclosed (the chosen one checked), a separator and Allow
    /// Multiple Answers, checked when on.
    private func rebuildOptions() {
        let menu = NSMenu()
        let heading = NSMenuItem(title: draft.disclosure == .disclosed ? L10n.pollEditorDisclosed() : L10n.pollEditorUndisclosed(), action: nil, keyEquivalent: "")
        menu.addItem(heading)
        for (option, title, on) in [
            (ComposerPollOption.disclosed, L10n.pollEditorDisclosed(), draft.disclosure == .disclosed),
            (.undisclosed, L10n.pollEditorUndisclosed(), draft.disclosure == .undisclosed),
        ] {
            menu.addItem(item(option, title: title, on: on))
        }
        menu.addItem(.separator())
        menu.addItem(item(.multipleAnswers, title: L10n.pollEditorMultipleAnswers(), on: draft.allowsMultiple))
        options.menu = menu
    }

    /// A pull-down item for `option`.
    private func item(_ option: ComposerPollOption, title: String, on: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(chooseOption(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = option.rawValue
        item.state = on ? .on : .off
        return item
    }

    /// The pull-down's items after its title, in order (tests read and choose them without popping the menu up).
    package var optionItems: [NSMenuItem] {
        Array((options.menu?.items ?? []).dropFirst())
    }

    /// An option was chosen.
    @objc private func chooseOption(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let option = ComposerPollOption(rawValue: raw) else {
            return
        }
        optionChosen(option)
    }

    /// Retires only the removed choice's controls so surviving choices keep their native editors.
    @objc private func removeChoice(_ sender: NSButton) {
        let index = sender.tag
        guard let choiceRemoved, draft.removable(index) else { return }
        let window = FormKit.window(of: self)
        let removed = fields[index]
        if focusedChoice === removed || window?.firstResponder === sender {
            let adjacent = draft.choices.indices.contains(index + 1) ? index + 1 : index - 1
            window?.makeFirstResponder(fields[adjacent])
        }
        fields.remove(at: index).removeFromSuperview()
        removeButtons.remove(at: index).removeFromSuperview()
        lastAnswer = nil
        choiceRemoved(index)
        if let focusedChoice {
            layoutSubtreeIfNeeded()
            choiceList.choices.scrollToVisible(focusedChoice.frame)
        }
    }

    /// A field's text changed.
    package func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else {
            return
        }
        choiceChanged(field.tag, field.stringValue)
        needsLayout = true
    }

    /// Keyboard traversal scrolls the newly focused choice into view.
    package func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? ComposerPollChoiceField else { return }
        focusChoice(field)
    }

    /// Ends the previous field's focus decoration when its native editor resigns.
    package func controlTextDidEndEditing(_ notification: Notification) {
        if let field = notification.object as? ComposerPollChoiceField, field === focusedChoice {
            focusChoice(nil)
        }
    }

    /// Finds the native control that holds the first responder or owns the shared field editor.
    private func updateChoiceFocus(_ responder: NSResponder?) {
        let field = fields.first { field in
            guard let responder, !field.isHidden else { return false }
            return field === responder || field.currentEditor() === responder
        }
        focusChoice(field as? ComposerPollChoiceField)
    }

    /// A keyboard move replaces the former outline and keeps the current choice in view.
    private func focusChoice(_ field: ComposerPollChoiceField?) {
        guard focusedChoice !== field else { return }
        focusedChoice?.showsFocus = false
        focusedChoice = field
        answerSelection = nil
        showChoicePosition()
        if let field {
            field.showsFocus = true
            choiceList.choices.scrollToVisible(field.frame)
            answerSelection = NotificationObservation(center: .default, duringPostOf: [NSTextView.didChangeSelectionNotification]) { [weak self, weak field] object in
                guard let self, let field, let editor = object as? NSTextView,
                      editor === field.currentEditor(), !editor.hasMarkedText() else { return }
                lastAnswer = DraftEditingPosition.Answer(index: field.tag, selection: editor.selectedRange())
            }
        }
    }

    private func showChoicePosition() {
        if let focusedChoice {
            title.stringValue = "Choice \(focusedChoice.tag + 1) of \(draft.choices.count)"
        } else {
            title.stringValue = "Answer choices"
        }
        needsLayout = true
    }

    /// Return in a field sends the poll when it is ready; Escape cancels it, as in the composer's text area.
    package func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            returnPressed()
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            escapePressed()
            return true
        default:
            return false
        }
    }

    /// The header across the top, the fields under it at the text's inset, each remove button at its field's trailing end.
    override package func layout() {
        super.layout()
        let direction = userInterfaceLayoutDirection
        ComposerPollHeader.place(width: bounds.width, title: title, options: options, close: close, direction: direction)
        let previous = focusedChoice?.frame
        let viewportHeight = choiceList.bounds.height
        choiceList.place(width: bounds.width, bandHeight: bounds.height, fields: draft.choices.count)
        choiceList.placeChoices(fields: fields, removeButtons: removeButtons, direction: direction)
        if let field = focusedChoice, field.frame != previous || choiceList.bounds.height != viewportHeight {
            choiceList.choices.scrollToVisible(field.frame)
        }
    }
}

/// An item of the poll editor's options pull-down.
nonisolated package enum ComposerPollOption: String, Sendable, CaseIterable {
    /// Results show while the poll is open.
    case disclosed
    /// Results show once the poll ends.
    case undisclosed
    /// Toggles whether a vote may choose several answers.
    case multipleAnswers
}
