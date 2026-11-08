package import AppKit

/// The timeline's table (ES 1.8.5): view-based, one column, row views only (no cell views), variable row heights
/// that are always a cache lookup, and no animation.
///
/// Typing while the timeline holds keyboard focus is handed to `onTyping` (the focus coordinator forwards it to the
/// active composer, first character included, ES 1.8.7); navigation keys and anything with a command key stay with
/// the table and the menus. A click on a message's text reaches the text view, so text can be selected inside a
/// row without selecting the row.
package final class TimelineTableView: NSTableView {
    /// Takes a typed key event while the table holds keyboard focus; returns whether it consumed it.
    package var onTyping: (NSEvent) -> TypingDisposition = { _ in .notHandled }
    /// Told when the table gains or loses keyboard focus.
    package var onKeyboardFocus: (RowFocus) -> Void = { _ in }
    /// Whether the table is the window's first responder, tracked from its own responder calls.
    package private(set) var keyboardFocus = RowFocus.unfocused
    /// A message edited in place, over its row (DESIGN.md C61): drawn above the rows, first to take clicks over its
    /// frame, and after its row among the accessibility children.
    package var inlineEditCover: NSView? {
        didSet {
            guard inlineEditCover !== oldValue else {
                return
            }
            oldValue?.removeFromSuperview()
            if let inlineEditCover {
                inlineEditCover.wantsLayer = true
                inlineEditCover.layer?.zPosition = 1
                addSubview(inlineEditCover)
            }
        }
    }
    /// Called each time the table has tiled its rows (a height or the width changed, rows came or went).
    package var onTile: () -> Void = {}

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

    /// Hands printable keys without command or control modifiers to `onTyping`.
    package override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .control, .function])
        if modifiers.isEmpty, let characters = event.characters, !characters.isEmpty,
            characters.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
            case .handled = onTyping(event)
        {
            return
        }
        super.keyDown(with: event)
    }

    /// The loaded row views are the table's accessibility children (ES 1.8.9: one element per row, labelled and with
    /// the row's actions); AppKit's own row proxies would expose only cell views, which these tables do not use. A
    /// message edited in place follows them.
    package override func accessibilityChildren() -> [Any]? {
        guard let inlineEditCover, !inlineEditCover.isHidden else {
            return loadedRowViews()
        }
        return loadedRowViews() + [inlineEditCover]
    }

    /// Places what floats over the rows once they are tiled.
    package override func tile() {
        super.tile()
        onTile()
    }

    /// A click over a message edited in place reaches the editor before the rows under it.
    package override func hitTest(_ point: NSPoint) -> NSView? {
        if let inlineEditCover, !inlineEditCover.isHidden {
            // `point` is in the clip view's coordinates, which share the table's orientation.
            let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
            if inlineEditCover.frame.contains(local), let hit = inlineEditCover.hitTest(local) {
                return hit
            }
        }
        return super.hitTest(point)
    }

    /// The row views AppKit has loaded, in row order.
    private func loadedRowViews() -> [Any] {
        var views: [Int: NSTableRowView] = [:]
        enumerateAvailableRowViews { view, row in
            views[row] = view
        }
        return views.keys.sorted().compactMap { views[$0] }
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

/// Whether a forwarded key event was consumed.
nonisolated package enum TypingDisposition: Sendable, Equatable {
    /// The receiver took it.
    case handled
    /// The table handles it as usual.
    case notHandled
}
