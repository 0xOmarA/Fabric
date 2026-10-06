package import AppKit

/// The room list's table (ES 1.8.4): fixed row heights, one column of row views, and `refusesFirstResponder`, so a
/// click selects a room without taking keyboard focus from the composer while Tab and the key-view loop still reach
/// the list for keyboard navigation.
///
/// It reports when it gains and loses keyboard focus, because keyboard focus is what freezes reorders.
package final class RoomListTableView: NSTableView {
    /// Told when the table gains or loses keyboard focus.
    package var onKeyboardFocus: (RowFocus) -> Void = { _ in }
    /// Whether the table holds keyboard focus, tracked from its own responder calls.
    package private(set) var keyboardFocus = RowFocus.unfocused

    /// A configured, empty table.
    package init(identifier: String) {
        super.init(frame: .zero)
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(identifier))
        column.resizingMask = .autoresizingMask
        addTableColumn(column)
        headerView = nil
        style = .plain
        intercellSpacing = .zero
        usesAutomaticRowHeights = false
        columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        allowsEmptySelection = true
        allowsMultipleSelection = false
        allowsTypeSelect = true
        refusesFirstResponder = true
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// Refuses keyboard focus offered by a mouse press and accepts it otherwise (Tab, the key-view loop, a focus
    /// coordinator): the behaviour ES 1.8.4 asks of `refusesFirstResponder`, stated here so it does not depend on how
    /// a given AppKit release reads that property for tables.
    package override var acceptsFirstResponder: Bool {
        switch NSApplication.shared.currentEvent?.type {
        case .leftMouseDown?, .rightMouseDown?, .otherMouseDown?: false
        default: true
        }
    }

    /// The loaded row views are the table's accessibility children (ES 1.8.9: one element per row, labelled and with
    /// the row's actions); AppKit's own row proxies would expose only cell views, which these tables do not use.
    package override func accessibilityChildren() -> [Any]? {
        loadedRowViews()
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
            keyboardFocus = .focused
            onKeyboardFocus(.focused)
        }
        return accepted
    }

    /// Records keyboard focus leaving.
    package override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted {
            keyboardFocus = .unfocused
            onKeyboardFocus(.unfocused)
        }
        return accepted
    }
}
