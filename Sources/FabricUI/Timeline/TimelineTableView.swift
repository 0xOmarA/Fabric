package import FabricComponents
package import AppKit
internal import FabricCore

/// The timeline's table (ES 1.8.5): view-based, one column, row views that draw everything (each with one cell view that
/// exists only for Accessibility, `TimelineRowCell`), variable row heights that are always a cache lookup, and no
/// animation.
///
/// Typing while the timeline holds keyboard focus is handed to `onTyping` (the focus coordinator forwards it to the
/// active composer, first character included, ES 1.8.7); navigation keys and anything with a command key stay with
/// the table and the menus. A click on a message's text reaches the text view, so text can be selected inside a
/// row without selecting the row.
package final class TimelineTableView: TimelineTableSurface {
    /// Takes a typed key event while the table holds keyboard focus; returns whether it consumed it.
    package var onTyping: (NSEvent) -> TypingDisposition = { _ in .notHandled }
    /// Takes Return or Space on the selected message (DESIGN.md 3.8.5, 3.29.8): Return opens a thread root's thread,
    /// Space a media message in its viewer; answers whether the key did something, and Space otherwise types.
    package var onSelectionKey: (TranscriptKey) -> Bool = { _ in false }
    /// Takes a default navigation key before a row has been selected.
    var onInitialMessageKey: (NSEvent) -> Bool = { _ in false }
    /// Told before the reader scrolls with a wheel or navigation key.
    var onReadingScroll: () -> Void = {}
    /// Told when the table gains or loses keyboard focus.
    package var onKeyboardFocus: (RowFocus) -> Void = { _ in }
    /// Escape with no message chosen: true when it marked the conversation read (R10), false to let the key go on.
    package var onEscape: () -> Bool = { false }
    /// Whether the table is the window's first responder, tracked from its own responder calls.
    package private(set) var keyboardFocus = RowFocus.unfocused
    /// Whether a pointer press is being handled: while it is, the table takes no selection (`TimelineSelection`).
    package private(set) var pointer = PointerPress.idle
    /// Told once when row views keep leaving their rows with no update (`rowViewsKeepLeaving`).
    package var onRowViewsKeepLeaving: () -> Void = {}

    /// Connects native row-placement diagnostics to the app.
    override package init() {
        super.init()
        onPlacementRepair = { moved in
            Log.ui.notice("the timeline put \(moved, privacy: .public) row views back on their rows")
        }
        onRepeatedPlacement = { [weak self] in
            self?.onRowViewsKeepLeaving()
            Log.ui.notice("the timeline's row views keep leaving their rows with no update; they are put back each time")
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// With a message selected, Return and Space go to `onSelectionKey` and Escape clears the selection (3.8.5); then
    /// printable keys without command or control modifiers go to `onTyping`.
    package override func keyDown(with event: NSEvent) {
        // A cleared or replaced assignment must not fall back to AppKit's old table command.
        if tableDefaultWasReassigned(event) || (selectedRow < 0 && onInitialMessageKey(event)) {
            return
        }
        // Tab and Shift-Tab enter the chosen message's controls, a poll's answers and End Poll… (C44); a message without
        // any lets the key go on as usual.
        if selectedRow >= 0, event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
            event.charactersIgnoringModifiers == "\t" || event.charactersIgnoringModifiers == "\u{19}",
            let message = rowView(atRow: selectedRow, makeIfNecessary: false) as? TimelineRowView,
            message.enterPollControls(last: event.modifierFlags.contains(.shift) || event.charactersIgnoringModifiers == "\u{19}")
        {
            return
        }
        // Escape with no message chosen marks the conversation read while it has unread messages (R10); with nothing
        // to mark it goes on as before.
        if selectedRow < 0, ShellWindow.isEscape(event), onEscape() {
            return
        }
        if selectedRow >= 0, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            switch event.charactersIgnoringModifiers {
            case "\r", "\u{3}":
                if onSelectionKey(.return) {
                    return
                }
            case " ":
                if onSelectionKey(.space) {
                    return
                }
            case "\u{1b}":
                deselectAll(nil)
                return
            default:
                break
            }
        }
        let modifiers = event.modifierFlags.intersection([.command, .control, .function])
        if modifiers.isEmpty, let characters = event.characters, !characters.isEmpty,
            characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
            case .handled = onTyping(event)
        {
            // The typing went on in the message box: the message the arrows chose is no longer where the person is.
            deselectAll(nil)
            return
        }
        switch event.specialKey {
        case .upArrow?, .downArrow?, .pageUp?, .pageDown?, .home?, .end?:
            onReadingScroll()
        default:
            break
        }
        super.keyDown(with: event)
    }

    /// Whether an AppKit table key was cleared or moved in the shortcut settings.
    private func tableDefaultWasReassigned(_ event: NSEvent) -> Bool {
        guard ShellWindow.holding(self) != nil else { return false }
        let commands = MessageListCommand.entryCommands.map(\.shortcut) + [MessageShortcuts.markRead]
        return commands.contains { command in
            command.defaultKeys.contains { $0.matches(event) }
                && !ShortcutBindings.shared.keys(for: command).contains { $0.matches(event) }
        }
    }

    /// Escape with no message chosen (a chosen one is let go of first, in `keyDown(with:)`): the conversation is marked
    /// read while it has unread messages; otherwise the cancel goes on up the responder chain as before.
    package override func cancelOperation(_ sender: Any?) {
        guard selectedRow < 0, onEscape() else {
            super.cancelOperation(sender)
            return
        }
    }

    /// A pointer press on a message selects nothing, as a click on a message in Slack shows nothing (owner, 2026-11-13):
    /// the table handles the press as usual inside `press` (a double click still opens media, `clickedRow` still names
    /// the row), but the selection it proposes is refused while the press lasts and a selection the arrows made goes.
    /// The parts that act (links, pills, reactions, the replies bar) and the message's text take their own clicks.
    package override func mouseDown(with event: NSEvent) {
        press {
            super.mouseDown(with: event)
        }
    }

    /// Runs `handling` as the handling of a pointer press: a selection made before goes, and none is taken while it runs.
    package func press(_ handling: () -> Void) {
        pointer = .pressing
        defer { pointer = .idle }
        deselectAll(nil)
        handling()
    }

    /// Scrolling with the pointer ends a selection the arrows made, so no message stays chosen out of the person's sight.
    package override func scrollWheel(with event: NSEvent) {
        onReadingScroll()
        if !selectedRowIndexes.isEmpty {
            deselectAll(nil)
        }
        super.scrollWheel(with: event)
    }

    // No `accessibilityChildren` override: AppKit serves the table's rows to an assistive application as rows of its
    // own, each holding the row's cell (`TimelineRowCell`, where the message's element is). A table that answered its
    // row views itself listed no children at all out of process. A message edited in place lists its editor among its
    // own parts (`TimelineRowView.inlineEditor`).

    /// A secondary click the table keeps for itself (on a control in a row, such as a reaction pill, which the table
    /// does not hand a right click, or a control-click) opens the context menu of the message under the pointer, as
    /// one anywhere else on the message does.
    package override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0, let message = rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView else {
            return super.menu(for: event)
        }
        return message.menu(for: event)
    }

    /// Records keyboard focus arriving.
    package override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            focusChanged(.focused)
        }
        return accepted
    }

    /// Records keyboard focus leaving.
    package override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            focusChanged(.unfocused)
        }
        return accepted
    }

    /// Updates the focus state, redraws the selected row's focus ring and tells the owner.
    private func focusChanged(_ focus: RowFocus) {
        keyboardFocus = focus
        enumerateAvailableRowViews { view, _ in
            (view as? TimelineRowView)?.tableKeyboardFocus = focus
        }
        onKeyboardFocus(focus)
    }

    /// Lets a message's text view take a click inside a row.
    package override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        responder is MessageTextView || super.validateProposedFirstResponder(responder, for: event)
    }
}

/// A key the transcript gives the selected message.
nonisolated package enum TranscriptKey: Sendable, Equatable {
    /// Return: open a thread root's thread.
    case `return`
    /// Space: open a media message in its viewer.
    case space
}

/// Whether a forwarded key event was consumed.
nonisolated package enum TypingDisposition: Sendable, Equatable {
    /// The receiver took it.
    case handled
    /// The table handles it as usual.
    case notHandled
}

/// Whether the timeline's table is handling a pointer press.
nonisolated package enum PointerPress: Sendable, Equatable {
    /// No press.
    case idle
    /// A press is being handled.
    case pressing
}

/// Which selections the timeline's table takes: those of the arrow keys and of assistive applications (VoiceOver, the
/// acceptance driver), never one a pointer press proposes.
package enum TimelineSelection {
    /// The rows of `proposed` that the table selects while `pointer` is as given: none during a press.
    package static func allowed(_ proposed: IndexSet, pointer: PointerPress) -> IndexSet {
        switch pointer {
        case .pressing: IndexSet()
        case .idle: proposed
        }
    }
}
