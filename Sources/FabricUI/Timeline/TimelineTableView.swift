package import AppKit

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
    /// Told when the table gains or loses keyboard focus.
    package var onKeyboardFocus: (RowFocus) -> Void = { _ in }
    /// Whether the table is the window's first responder, tracked from its own responder calls.
    package private(set) var keyboardFocus = RowFocus.unfocused
    /// Called each time the table has tiled its rows (a height or the width changed, rows came or went).
    package var onTile: () -> Void = {}
    /// The editor of a message edited in place, which floats over its row outside the table's own views, and the row it
    /// edits while that row is shown: VoiceOver finds the editor among the rows, right after its row.
    package var inlineEditor: (row: () -> Int?, element: NSView)?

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
            return
        }
        super.keyDown(with: event)
    }

    /// The loaded row views, for code in this process that walks the views (the accessibility audit, tests): a message
    /// edited in place has its editor right after its row. An assistive application is not answered from here: AppKit
    /// gives it its own element for each row and cell, and finds the message in the row's cell (`TimelineRowCell`).
    package override func accessibilityChildren() -> [Any]? {
        var views: [Int: NSTableRowView] = [:]
        enumerateAvailableRowViews { view, row in
            views[row] = view
        }
        let rows = views.keys.sorted()
        var children: [Any] = rows.compactMap { views[$0] }
        if let inlineEditor, !inlineEditor.element.isHiddenOrHasHiddenAncestor, let edited = inlineEditor.row() {
            let after = rows.firstIndex { $0 > edited } ?? rows.count
            children.insert(inlineEditor.element, at: after)
        }
        return children
    }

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

    /// Lets what floats over the rows follow them once they are tiled.
    package override func tile() {
        super.tile()
        onTile()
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
