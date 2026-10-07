package import AppKit
package import FabricRichText

/// What the composer does with a command the text system sends through `doCommand(by:)` (ES 1.8.6 rules 1, 2
/// and 4).
///
/// The rules are a pure function of the key and the composer's state, so each is a unit test: while text is
/// marked nothing is interpreted (Return only commits the composition, C103); while the autocomplete popup is
/// visible the arrows, Tab, Return and Escape belong to it (I18N-03); Return sends and Shift-Return or
/// Option-Return insert a newline unless the setting swaps them, and Command-Return always sends; Return on a
/// line of three backticks opens a code block and on a closing fence ends it; Up in an empty composer edits the
/// last own message; Escape cancels a reply or edit, otherwise returns focus to where it came from.
///
/// ```swift
/// switch ComposerKeyRules.action(for: ComposerKey(selector, modifiers: event.modifierFlags), in: context) {
/// case .send: controller.send()
/// case .passToTextSystem: super.doCommand(by: selector)
/// ...
/// }
/// ```
nonisolated package enum ComposerKeyRules {
    /// The action for `key` in `context`.
    package static func action(for key: ComposerKey, in context: ComposerKeyContext) -> ComposerKeyAction {
        if case .composing = context.composition {
            if case .returnKey = key {
                return .commitComposition
            }
            return .passToTextSystem
        }
        if case .visible = context.popup, let command = popupCommand(for: key) {
            return .popup(command)
        }
        switch key {
        case .returnKey(let chord): return returnAction(chord, in: context)
        case .up:
            guard case .empty = context.content else {
                return .passToTextSystem
            }
            return .editLastMessage
        case .escape:
            guard case .replyingOrEditing = context.reply else {
                return .returnFocus
            }
            return .cancelReplyOrEdit
        case .tab, .backtab:
            if case .insideCodeBlock = context.caretLine {
                return .passToTextSystem
            }
            return .moveFocus(key == .tab ? .forward : .backward)
        case .down, .other:
            return .passToTextSystem
        }
    }

    /// The popup's command for a key, when the key belongs to it.
    private static func popupCommand(for key: ComposerKey) -> AutocompleteCommand? {
        switch key {
        case .up: .previous
        case .down: .next
        case .tab, .returnKey(.plain): .accept
        case .escape: .dismiss
        case .returnKey, .backtab, .other: nil
        }
    }

    /// Return with a chord: fences first, then the send setting.
    private static func returnAction(_ chord: ReturnChord, in context: ComposerKeyContext) -> ComposerKeyAction {
        if case .command = chord {
            return .send
        }
        switch context.caretLine {
        case .codeFence(let language): return .openCodeBlock(language)
        case .insideCodeBlock(.closingFence): return .closeCodeBlock
        case .insideCodeBlock(.code): return .insertNewline
        case .ordinary: break
        }
        let sends: Bool =
            switch (context.returnSetting, chord) {
            case (.returnSends, .plain), (.returnInsertsNewline, .shift), (.returnInsertsNewline, .option): true
            case (.returnSends, .shift), (.returnSends, .option), (.returnInsertsNewline, .plain): false
            case (_, .command): true
            }
        return sends ? .send : .insertNewline
    }
}

/// A key as the composer sees it: the command selector the text system chose, with the modifiers of its event.
nonisolated package enum ComposerKey: Equatable {
    /// Return, Enter or a line-break command, with the chord that was held.
    case returnKey(ReturnChord)
    /// Up arrow.
    case up
    /// Down arrow.
    case down
    /// Tab.
    case tab
    /// Shift-Tab.
    case backtab
    /// Escape.
    case escape
    /// Any other command, left to the text system.
    case other

    /// The key of a `doCommand(by:)` selector sent while `modifiers` were held.
    package init(_ selector: Selector, modifiers: NSEvent.ModifierFlags) {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertLineBreak(_:)),
            #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            self = .returnKey(ReturnChord(selector, modifiers: modifiers))
        case #selector(NSResponder.moveUp(_:)): self = .up
        case #selector(NSResponder.moveDown(_:)): self = .down
        case #selector(NSResponder.insertTab(_:)): self = .tab
        case #selector(NSResponder.insertBacktab(_:)): self = .backtab
        case #selector(NSResponder.cancelOperation(_:)): self = .escape
        default: self = .other
        }
    }
}

/// The modifier held with Return.
nonisolated package enum ReturnChord: Equatable {
    /// No modifier.
    case plain
    /// Shift.
    case shift
    /// Option (also the text system's `insertNewlineIgnoringFieldEditor:`).
    case option
    /// Command.
    case command

    /// The chord of a Return selector sent while `modifiers` were held.
    init(_ selector: Selector, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            self = .command
        } else if modifiers.contains(.option) || selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)) {
            self = .option
        } else if modifiers.contains(.shift) || selector == #selector(NSResponder.insertLineBreak(_:)) {
            self = .shift
        } else {
            self = .plain
        }
    }
}

/// The composer's state that decides what a key does.
nonisolated package struct ComposerKeyContext: Equatable {
    /// Whether an input method is composing.
    package let composition: CompositionState
    /// Whether the composer holds any text.
    package let content: ComposerContentState
    /// Whether the autocomplete popup shows.
    package let popup: PopupVisibility
    /// What Return does.
    package let returnSetting: ReturnKeySetting
    /// What the caret's line is.
    package let caretLine: CaretLine
    /// Whether the composer replies to or edits a message.
    package let reply: ReplyState

    /// A context from its parts.
    package init(
        composition: CompositionState, content: ComposerContentState, popup: PopupVisibility, returnSetting: ReturnKeySetting,
        caretLine: CaretLine, reply: ReplyState
    ) {
        self.composition = composition
        self.content = content
        self.popup = popup
        self.returnSetting = returnSetting
        self.caretLine = caretLine
        self.reply = reply
    }
}

/// Whether an input method has marked text in the composer.
nonisolated package enum CompositionState: Equatable {
    /// Marked text exists: the input method owns the keys.
    case composing
    /// Nothing is marked.
    case committed
}

/// Whether the composer is empty.
nonisolated package enum ComposerContentState: Equatable {
    /// No text at all.
    case empty
    /// Some text.
    case hasText
}

/// Whether the autocomplete popup is on screen.
nonisolated package enum PopupVisibility: Equatable {
    /// Hidden: keys go to the composer.
    case hidden
    /// Visible: arrows, Tab, Return and Escape go to the popup.
    case visible
}

/// What Return does (the setting that swaps Return and Shift-Return).
nonisolated package enum ReturnKeySetting: Sendable, Equatable {
    /// Return sends; Shift-Return and Option-Return insert a newline.
    case returnSends
    /// Return inserts a newline; Shift-Return and Option-Return send.
    case returnInsertsNewline
}

/// What the line holding the caret is.
nonisolated package enum CaretLine: Equatable {
    /// An ordinary line.
    case ordinary
    /// A plain line of exactly three backticks and an optional language: Return opens a code block.
    case codeFence(CodeLanguage)
    /// A line of a code block.
    case insideCodeBlock(CodeLineKind)
}

/// A line inside a code block.
nonisolated package enum CodeLineKind: Equatable {
    /// Code.
    case code
    /// Exactly three backticks: Return ends the code block.
    case closingFence
}

/// Whether the composer replies to or edits a message.
nonisolated package enum ReplyState: Equatable {
    /// A new message.
    case none
    /// A reply or an edit, which Escape cancels.
    case replyingOrEditing
}

/// What the composer does with a key.
nonisolated package enum ComposerKeyAction: Equatable {
    /// Let `NSTextView` handle the command.
    case passToTextSystem
    /// Make the marked text permanent and send nothing (Return during composition).
    case commitComposition
    /// Send the message.
    case send
    /// Insert a newline.
    case insertNewline
    /// Turn the fence line into an empty code block in `language`.
    case openCodeBlock(CodeLanguage)
    /// Remove the closing fence and continue in a plain line.
    case closeCodeBlock
    /// Edit the last own message.
    case editLastMessage
    /// Cancel the reply or edit.
    case cancelReplyOrEdit
    /// Give focus back to the previous owner.
    case returnFocus
    /// Move focus along the key-view loop.
    case moveFocus(FocusDirection)
    /// A command for the autocomplete popup.
    case popup(AutocompleteCommand)
}

/// A direction along the key-view loop.
nonisolated package enum FocusDirection: Equatable {
    /// The next key view.
    case forward
    /// The previous key view.
    case backward
}

/// A command for the autocomplete popup.
nonisolated package enum AutocompleteCommand: Equatable {
    /// Select the previous suggestion.
    case previous
    /// Select the next suggestion.
    case next
    /// Insert the selected suggestion.
    case accept
    /// Close the popup.
    case dismiss
}
