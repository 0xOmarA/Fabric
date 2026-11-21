package import AppKit
package import FabricComponents
package import FabricSync
internal import FabricStrings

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
        index >= 2 && choices.indices.contains(index) && !(index == choices.count - 1 && choices[index].isEmpty)
    }

    /// The poll to start with `question`: nil until there is a question and two choices (C44: Send is tinted then).
    package func start(question: String) -> PollStartDraft? {
        PollStartDraft(question: question, answers: choices, disclosure: disclosure, allowsMultiple: allowsMultiple)
    }
}

/// The poll editor's band in the composer's glass (DESIGN.md C44): a header row with "Poll" in 13 pt Semibold, the options
/// pull-down (Disclosed, Undisclosed, a separator, "Allow Multiple Answers" as a checked item) and an `xmark` that cancels
/// the poll, then the choice fields, 32 pt fill rows 6 pt apart, each after the second with a trailing
/// `xmark.circle.fill` remove button while it holds a choice. The question is typed in the composer's text area under the
/// band.
package final class ComposerPollEditorRow: ComposerBandView, NSTextFieldDelegate {
    /// The header's height.
    static let headerHeight = ComposerPollChoiceList.headerHeight
    /// A choice field's height.
    static let fieldHeight = ComposerPollChoiceList.fieldHeight
    /// Between two choice fields.
    static let fieldGap = ComposerPollChoiceList.fieldGap

    /// "Poll".
    private let title = NSTextField(labelWithString: L10n.pollEditorTitle())
    /// The options pull-down.
    package let options = NSPopUpButton(frame: .zero, pullsDown: true)
    /// The ✕ that cancels the poll.
    package let close = ComposerSymbolButton(symbol: SymbolUse(.xmark, 12), tint: .composerGlyph, label: L10n.pollEditorCancel())
    /// The choice viewport scrolls without moving the header or question.
    package let choiceList = ComposerPollChoiceList()
    /// The choice fields, in order.
    package private(set) var fields: [NSTextField] = []
    /// The remove buttons, by field.
    package private(set) var removeButtons: [ComposerSymbolButton] = []
    /// The draft shown.
    package private(set) var draft = ComposerPollDraft()

    /// A field's text changed: index and text.
    package var choiceChanged: @MainActor (Int, String) -> Void = { _, _ in }
    /// A remove button was pressed.
    package var choiceRemoved: @MainActor (Int) -> Void = { _ in }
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
        title.font = FabricFont.font(size: 13, weight: .semibold, design: .standard)
        title.textColor = FabricColor.color(.composerText)
        options.isBordered = false
        options.font = FabricFont.font(.composerFillQuote)
        options.setVoiceOverLabel(L10n.pollEditorOptions())
        for view in [title, options, close] as [NSView] {
            addSubview(view)
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Shows `draft`: the pull-down's checks, and a field per choice with its placeholder and remove button.
    package func show(_ draft: ComposerPollDraft) {
        self.draft = draft
        rebuildOptions()
        while fields.count < draft.choices.count {
            let field = ComposerPollChoiceField(fill: FabricColor.color(.tileFill), focusInk: FabricColor.color(.link))
            field.font = FabricFont.font(.composerFillQuote)
            field.identifier = NSUserInterfaceItemIdentifier("fabric.part.poll-choice")
            field.delegate = self
            field.tag = fields.count
            choiceList.choices.addSubview(field)
            fields.append(field)
            let remove = ComposerSymbolButton(symbol: SymbolUse(.xmarkCircleFill, 12), tint: .composerGlyph, label: L10n.pollEditorRemoveChoice())
            remove.tag = removeButtons.count
            remove.target = self
            remove.action = #selector(removeChoice(_:))
            choiceList.choices.addSubview(remove)
            removeButtons.append(remove)
        }
        for (index, field) in fields.enumerated() {
            let shown = index < draft.choices.count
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

    /// A remove button was pressed.
    @objc private func removeChoice(_ sender: NSButton) {
        choiceRemoved(sender.tag)
    }

    /// A field's text changed.
    package func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else {
            return
        }
        choiceChanged(field.tag, field.stringValue)
    }

    /// Keyboard traversal scrolls the newly focused choice into view.
    package func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? ComposerPollChoiceField else { return }
        field.showsFocus = true
        choiceList.choices.scrollToVisible(field.frame)
    }

    /// Ends the previous field's focus decoration when its native editor resigns.
    package func controlTextDidEndEditing(_ notification: Notification) {
        (notification.object as? ComposerPollChoiceField)?.showsFocus = false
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
        let inset = ComposerLayout.textInset
        let width = max(bounds.width - 2 * inset, 0)
        let headerMid = Self.headerHeight / 2
        title.sizeToFit()
        title.frame = CGRect(x: inset, y: headerMid - title.frame.height / 2, width: title.frame.width, height: title.frame.height)
        options.sizeToFit()
        options.frame = CGRect(x: title.frame.maxX + 8, y: headerMid - options.frame.height / 2, width: options.frame.width, height: options.frame.height)
        close.frame = CGRect(x: bounds.width - inset - 24, y: headerMid - 12, width: 24, height: 24)
        choiceList.place(width: bounds.width, bandHeight: bounds.height, fields: draft.choices.count)
        var y: CGFloat = 0
        for (index, field) in fields.enumerated() where !field.isHidden {
            let removeRoom: CGFloat = removeButtons[index].isHidden ? 0 : 28
            field.frame = CGRect(x: inset, y: y, width: max(width - removeRoom, 0), height: Self.fieldHeight)
            removeButtons[index].frame = CGRect(x: inset + width - 24, y: y + (Self.fieldHeight - 24) / 2, width: 24, height: 24)
            y += Self.fieldHeight + Self.fieldGap
        }
        LayoutMirror(self).apply(to: [title, options, close])
        LayoutMirror(width: bounds.width, direction: userInterfaceLayoutDirection).apply(to: fields + removeButtons)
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
