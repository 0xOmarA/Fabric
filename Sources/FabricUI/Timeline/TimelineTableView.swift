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
package final class TimelineTableView: NSTableView {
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
    /// Called each time the table has tiled its rows (a height or the width changed, rows came or went).
    package var onTile: () -> Void = {}
    /// Told once when row views keep leaving their rows with no update (`rowViewsKeepLeaving`).
    package var onRowViewsKeepLeaving: () -> Void = {}

    /// A configured, empty table.
    package init() {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("timeline"))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        style = .plain
        intercellSpacing = .zero
        backgroundColor = .clear
        gridStyleMask = []
        usesAutomaticRowHeights = false
        columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        allowsEmptySelection = true
        allowsMultipleSelection = false
        setAccessibilityLabel(nil)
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

    /// The height of the rows: the last one's bottom. AppKit makes the table itself at least as tall as its clip view,
    /// so a list shorter than its pane is as tall as its rows only here (`TimelineClipView` keeps those rows at the
    /// pane's bottom edge).
    package var rowsHeight: CGFloat {
        numberOfRows > 0 ? rect(ofRow: numberOfRows - 1).maxY : 0
    }

    /// Lets what floats over the rows follow them once they are tiled.
    package override func tile() {
        super.tile()
        if let clip = enclosingScrollView?.contentView as? TimelineClipView {
            clip.followRows(in: clip.bounds)
        }
        onTile()
    }

    /// How deep the table is in `beginUpdates`/`endUpdates` blocks.
    private var updateDepth = 0

    /// Starts a block of row changes.
    package override func beginUpdates() {
        updateDepth += 1
        super.beginUpdates()
    }

    /// Ends a block of row changes; once the outermost ends, has every row's rectangle computed from its height and puts
    /// every row view on its row.
    package override func endUpdates() {
        super.endUpdates()
        updateDepth = max(updateDepth - 1, 0)
        if updateDepth == 0 {
            settleRowRectangles()
            placeRowViews(afterUpdate: true)
        }
    }

    /// Asks for every row's rectangle, so a row inserted out of sight takes its real height now rather than the estimate
    /// AppKit placed the rows on screen by.
    private func settleRowRectangles() {
        for row in 0..<numberOfRows {
            _ = rect(ofRow: row)
        }
    }

    /// Lays the rows out, then puts every row view on its row.
    package override func layout() {
        super.layout()
        if let clip = enclosingScrollView?.contentView as? TimelineClipView {
            clip.followRows(in: clip.bounds)
        }
        placeRowViews()
    }

    /// Prepares the rows around a new scroll position, then puts every row view on its row.
    package override func prepareContent(in rect: NSRect) {
        super.prepareContent(in: rect)
        placeRowViews()
    }

    /// How many row views were found off their row and put back on it, since the table was made (tests and diagnostics).
    package private(set) var rowViewsPutBack = 0

    /// Puts every loaded row view on its row's rectangle (owner's report 2026-11-16). When an update replaces a row
    /// above the rows on screen with one of another height (a message deleted there becoming its removal line; a day
    /// divider or a folded line that history arriving above gives a new identity), AppKit places the row views on screen
    /// inside `endUpdates` by an estimate of the new row's height, and when the row's real height is asked for later the
    /// rows under it move while their views do not: every row view under the replaced row stays off its row by the
    /// difference. That left a blank band where the shift began
    /// and the newest message drawn below the end of the transcript, out of reach of any scroll, until the conversation
    /// was opened again. A row view is always exactly its row's rectangle here, so one found off it after the update
    /// is put back; the moves are counted and logged with no content. Nothing is placed during an update, where the
    /// rectangles are not final.
    ///
    /// A put-back right after an update is expected in normal use: it repairs AppKit's placement of that update, once.
    /// One on a pass with no update before it means the views left their rows again on their own; when that happens on
    /// `restlessPassesBeforeAlarm` passes in a row the table says so once in the log (`rowViewsKeepLeaving`).
    package func placeRowViews(afterUpdate: Bool = false) {
        guard updateDepth == 0 else {
            return
        }
        var moved = 0
        enumerateAvailableRowViews { view, row in
            let rect = self.rect(ofRow: row)
            if view.frame != rect {
                view.frame = rect
                moved += 1
            }
        }
        if afterUpdate || moved == 0 {
            restlessPasses = 0
        } else {
            restlessPasses += 1
            if restlessPasses >= Self.restlessPassesBeforeAlarm, !rowViewsKeepLeaving {
                rowViewsKeepLeaving = true
                onRowViewsKeepLeaving()
                Log.ui.notice("the timeline's row views keep leaving their rows with no update; they are put back each time")
            }
        }
        guard moved > 0 else {
            return
        }
        rowViewsPutBack += moved
        Log.ui.notice("the timeline put \(moved, privacy: .public) row views back on their rows")
    }

    /// The passes in a row, each without an update before it, that found row views off their rows before the table says
    /// so in the log.
    package static let restlessPassesBeforeAlarm = 5
    /// Passes in a row with no update before them that found row views off their rows.
    private var restlessPasses = 0
    /// Whether row views kept leaving their rows with no update (said once in the log; tests and diagnostics).
    package private(set) var rowViewsKeepLeaving = false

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
