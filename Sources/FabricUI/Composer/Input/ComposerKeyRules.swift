package import AppKit
package import FabricPresentation
package import FabricRichText

/// What the composer does with a command the text system sends through `doCommand(by:)` (ES 1.8.6 rules 1, 2
/// and 4).
///
/// The rules are a pure function of the key and the composer's state, so each is a unit test: while text is
/// marked nothing is interpreted (Return only commits the composition, C103); while the autocomplete popup is
/// visible the arrows, Tab, Return and Escape belong to it (I18N-03); Return sends and Shift-Return or
/// Option-Return insert a newline unless the setting swaps them, and Command-Return always sends; Return on a
/// line of three backticks opens a code block and on a closing fence ends it; Up in an empty composer edits the
/// last own message; Escape cancels a reply or edit, otherwise returns focus to where it came from. In a block the keys
/// are Slack's (DESIGN.md 3.11.12): the new-line key continues a list with its next item and a quote or code block with
/// its next line, and on an empty item, or an empty last line of a quote or code block, leaves the block (a `>` explicitly
/// entered on an empty line keeps that line in the quote, and an empty
/// nested item moves out one level first); Down or Right at the very end of a quote or code block leaves it for a plain
/// line after it; Backspace at the start of an empty item, of a quote's first line or in an empty code block takes the
/// block away; Tab and Shift-Tab nest and un-nest a list item, and do nothing where it cannot move. Anywhere else Tab
/// stays in the box and types nothing, as Slack's message box does: it completes a mention or an emoji only while the
/// popup offers one, and never sends the keyboard elsewhere mid-sentence (A140: the rest of a sentence went into search
/// and nothing was sent). Shift-Tab still moves the focus back, so the keyboard has a way out besides Escape.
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
        case .page(let direction): return .scrollTranscript(direction)
        case .down, .right: return arrowAction(in: context)
        case .deleteBackward: return deleteAction(in: context)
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
            switch context.caretLine {
            case .insideCodeBlock: return .passToTextSystem
            case .listItem(let nesting):
                if key == .tab {
                    return nesting.canIndent ? .indentItem : .ignore
                }
                return nesting.depth > 0 ? .outdentItem : .ignore
            case .ordinary, .codeFence, .quote, .divider: return key == .tab ? .ignore : .moveFocus(.backward)
            }
        case .other:
            return .passToTextSystem
        }
    }

    /// Down or Right: at the very end of a quote or code block, out of it (a plain line after it, or the empty last
    /// line itself made plain); anywhere else, the text system's move.
    private static func arrowAction(in context: ComposerKeyContext) -> ComposerKeyAction {
        switch context.caretLine {
        case .quote, .insideCodeBlock(.code):
            guard context.place.atDocumentEnd else {
                return .passToTextSystem
            }
            return context.place.lineIsEmpty ? .leaveBlock : .leaveBlockAfter
        case .ordinary, .codeFence, .insideCodeBlock(.closingFence), .listItem, .divider:
            return .passToTextSystem
        }
    }

    /// Backspace outdents a nested item and removes the first or empty item's marker before joining lines.
    /// The first quote line and an empty code block can also return to plain text.
    private static func deleteAction(in context: ComposerKeyContext) -> ComposerKeyAction {
        let place = context.place
        guard place.atLineStart else {
            return .passToTextSystem
        }
        switch context.caretLine {
        case .listItem(let nesting):
            if nesting.depth > 0 { return .outdentItem }
            return place.lineIsEmpty || place.firstLineOfBlock ? .removeBlock : .passToTextSystem
        case .quote: return place.firstLineOfBlock || place.lineIsEmpty ? .removeBlock : .passToTextSystem
        case .insideCodeBlock(.code): return place.lineIsEmpty && place.firstLineOfBlock && place.lastLineOfBlock ? .removeBlock : .passToTextSystem
        case .divider: return .removeBlock
        case .ordinary, .codeFence, .insideCodeBlock(.closingFence): return .passToTextSystem
        }
    }

    /// The popup's command for a key, when the key belongs to it.
    private static func popupCommand(for key: ComposerKey) -> AutocompleteCommand? {
        switch key {
        case .up: .previous
        case .down: .next
        case .tab, .returnKey(.plain): .accept
        case .escape: .dismiss
        case .returnKey, .backtab, .right, .deleteBackward, .page, .other: nil
        }
    }

    /// Return with a chord: the send setting first, as Slack sends from any line, then fences for a new line.
    private static func returnAction(_ chord: ReturnChord, in context: ComposerKeyContext) -> ComposerKeyAction {
        if chord == .unsupported { return .passToTextSystem }
        if case .command = chord {
            return .send
        }
        let place = context.place
        let sends: Bool =
            switch (context.returnSetting, chord) {
            case (.returnSends, .plain), (.returnInsertsNewline, .shift), (.returnInsertsNewline, .option): true
            case (.returnSends, .shift), (.returnSends, .option), (.returnInsertsNewline, .plain): false
            case (_, .command): true
            case (_, .unsupported): false
            }
        guard !sends else {
            return .send
        }
        switch context.caretLine {
        case .codeFence(let language):
            return .openCodeBlock(language)
        case .insideCodeBlock(.closingFence):
            return .closeCodeBlock
        case .listItem(let nesting):
            guard place.lineIsEmpty else {
                return .insertNewline
            }
            return nesting.depth > 0 ? .outdentItem : .leaveBlock
        case .insideCodeBlock(.code):
            // Two empty lines at a code block's end leave it, as Slack's third new-line key does.
            return place.lineIsEmpty && place.lastLineOfBlock && place.lineAboveIsEmpty ? .leaveCodeBlock : .insertNewline
        case .quote:
            return place.lineIsEmpty && place.lastLineOfBlock && !place.keepsEmptyQuoteLine ? .leaveBlock : .insertNewline
        case .ordinary, .divider:
            return .insertNewline
        }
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
    /// Right arrow.
    case right
    /// Backspace.
    case deleteBackward
    /// Tab.
    case tab
    /// Shift-Tab.
    case backtab
    /// Escape.
    case escape
    /// An unmodified Page Up or Page Down.
    case page(ReadingDirection)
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
        case #selector(NSResponder.moveRight(_:)): self = .right
        case #selector(NSResponder.deleteBackward(_:)): self = .deleteBackward
        case #selector(NSResponder.insertTab(_:)): self = .tab
        case #selector(NSResponder.insertBacktab(_:)): self = .backtab
        case #selector(NSResponder.cancelOperation(_:)): self = .escape
        case #selector(NSResponder.scrollPageUp(_:)) where MenuModifiers(modifiers).isEmpty: self = .page(.up)
        case #selector(NSResponder.scrollPageDown(_:)) where MenuModifiers(modifiers).isEmpty: self = .page(.down)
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
    /// An unrelated chord containing Return, such as Slack's Create Snippet.
    case unsupported

    /// The chord of a Return selector sent while `modifiers` were held.
    init(_ selector: Selector, modifiers: NSEvent.ModifierFlags) {
        switch MenuModifiers(modifiers) {
        case .command: self = .command
        case .option: self = .option
        case .shift: self = .shift
        case [] where selector == #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): self = .option
        case [] where selector == #selector(NSResponder.insertLineBreak(_:)): self = .shift
        case []: self = .plain
        default: self = .unsupported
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
    /// Where in its line and block the caret stands.
    package let place: CaretPlace

    /// A context from its parts.
    package init(
        composition: CompositionState, content: ComposerContentState, popup: PopupVisibility, returnSetting: ReturnKeySetting,
        caretLine: CaretLine, reply: ReplyState, place: CaretPlace = .middle
    ) {
        self.composition = composition
        self.content = content
        self.popup = popup
        self.returnSetting = returnSetting
        self.caretLine = caretLine
        self.reply = reply
        self.place = place
    }
}

/// Where the caret stands in its line and its block; with text selected, nowhere in particular (`middle`), so no key
/// of a block acts on a selection.
nonisolated package struct CaretPlace: Equatable {
    /// Whether the caret's line holds nothing.
    package var lineIsEmpty: Bool
    /// Whether the caret is at its line's start.
    package var atLineStart: Bool
    /// Whether the caret is at the end of everything in the box.
    package var atDocumentEnd: Bool
    /// Whether the caret's line is the first of its block.
    package var firstLineOfBlock: Bool
    /// Whether the caret's line is the last of its block.
    package var lastLineOfBlock: Bool
    /// Whether the line above the caret's, in the same block, holds nothing.
    package var lineAboveIsEmpty: Bool
    /// Whether a `>` explicitly marked this line as quoted.
    package var keepsEmptyQuoteLine: Bool

    /// A place of its parts.
    package init(
        lineIsEmpty: Bool, atLineStart: Bool, atDocumentEnd: Bool, firstLineOfBlock: Bool, lastLineOfBlock: Bool, lineAboveIsEmpty: Bool = false,
        keepsEmptyQuoteLine: Bool = false
    ) {
        self.lineIsEmpty = lineIsEmpty
        self.atLineStart = atLineStart
        self.atDocumentEnd = atDocumentEnd
        self.firstLineOfBlock = firstLineOfBlock
        self.lastLineOfBlock = lastLineOfBlock
        self.lineAboveIsEmpty = lineAboveIsEmpty
        self.keepsEmptyQuoteLine = keepsEmptyQuoteLine
    }

    /// Inside a line with text around the caret, or a selection.
    package static let middle = CaretPlace(lineIsEmpty: false, atLineStart: false, atDocumentEnd: false, firstLineOfBlock: false, lastLineOfBlock: false)
}

/// How a list item may move: its depth and whether Tab can nest it one level deeper (only under an item at least as
/// deep, and above the deepest level).
nonisolated package struct ListNesting: Equatable {
    /// 0 for a top-level item.
    package let depth: Int
    /// Whether Tab nests it.
    package let canIndent: Bool

    /// A nesting of its parts.
    package init(depth: Int, canIndent: Bool) {
        self.depth = depth
        self.canIndent = canIndent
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
    /// A bulleted or numbered list item.
    case listItem(ListNesting)
    /// A quote line.
    case quote
    /// A divider's line: Backspace takes the divider away.
    case divider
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
    /// Scroll the transcript by one page while the caret stays in the field.
    case scrollTranscript(ReadingDirection)
    /// Move focus along the key-view loop.
    case moveFocus(FocusDirection)
    /// A command for the autocomplete popup.
    case popup(AutocompleteCommand)
    /// The caret's line leaves its block and becomes a plain line (an empty item, an empty last line of a quote or
    /// code block).
    case leaveBlock
    /// A plain line is added after the block the caret ends, and the caret goes there.
    case leaveBlockAfter
    /// The empty line above the caret's goes and the caret's empty line leaves the code block for a plain one.
    case leaveCodeBlock
    /// The caret's line loses its block: Backspace at its start.
    case removeBlock
    /// The list item nests one level deeper.
    case indentItem
    /// The list item moves out one level.
    case outdentItem
    /// Nothing happens: a key that cannot act here, and must not move the focus either.
    case ignore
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
