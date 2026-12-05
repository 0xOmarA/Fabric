package import AppKit
package import FabricComponents
package import FabricPlatform
internal import FabricStrings

/// Binds the kit's native conversation table to the application's row types and copy.
package final class RoomListTableView: SidebarListTable, SuiteListDragging {
    /// Routes isolated test input to the table’s regular drag data source.
    var localDrag: ((String, Int) -> String?)?
    package func suiteDrag(phase: String, row: Int) -> String? { localDrag?(phase, row) }
    /// Cancels a live channel drag when Escape reaches the table.
    var cancelDrag: () -> Bool = { false }

    override package func cancelOperation(_ sender: Any?) {
        if !cancelDrag() { super.cancelOperation(sender) }
    }

    /// Captures the logical sidebar row before a dialog takes the keyboard.
    var dialogFocus: () -> (() -> Void)? = { nil }

    /// The application receives its row focus value when the table gains or loses the keyboard.
    package var onKeyboardFocus: (RowFocus) -> Void = { _ in }

    /// Left and Right operate on the current section.
    package var onDisclosureKey: (SectionDisclosure) -> Bool = { _ in false }
    /// Up and Down can place the cursor on a section header as well as a conversation.
    package var onStepKey: (RowStep) -> Bool = { _ in false }

    /// Whether the table holds the keyboard cursor.
    package var keyboardFocus: RowFocus { hasKeyboardFocus ? .focused : .unfocused }

    /// Keeps the sidebar's first-click rule and its localized reorder action.
    package init(identifier: String) {
        super.init(identifier: identifier, updateTitle: L10n.roomListUpdate())
        routesFirstClick = { responder, event in
            guard let view = responder as? NSView else { return false }
            // A section heading's + and More actions, and a row's actions bar, take their own clicks, so the table neither
            // selects nor folds.
            if view.identifier == SidebarSectionHeaderView.buttonIdentifier || view.identifier == RoomListRowView.actionsIdentifier { return true }
            guard view is RoomListRowView || view is SidebarSectionHeaderView || view is SidebarAddRowView else { return false }
            return SidebarFirstClick.takes(event, in: view)
        }
        onFocusChanged = { [weak self] focused in self?.onKeyboardFocus(focused ? .focused : .unfocused) }
        onShortcutKey = { [weak self] event in self?.takeSidebarShortcut(event) == true }
        onArrowKey = { [weak self] key in
            guard let self else { return false }
            return switch key {
            case .leftArrow: onDisclosureKey(.collapse)
            case .rightArrow: onDisclosureKey(.expand)
            case .upArrow: onStepKey(.up)
            case .downArrow: onStepKey(.down)
            default: false
            }
        }
    }

    /// Views are built in code only.
    package required init?(coder: NSCoder) { nil }

    /// Up and Down step through rows and section headers, Left collapses the focused section and Right expands it,
    /// Return opens the row or toggles the header under the cursor; every other key is the table's.
    private func takeSidebarShortcut(_ event: NSEvent) -> Bool {
        if let move = NavigationShortcuts.sidebarMovement.first(where: { matchesSidebarKey(event, command: $0.1) }) {
            if !isCurrentSidebarKey(event, command: move.1) || onStepKey(move.0) { return true }
        } else if matchesSidebarKey(event, command: NavigationShortcuts.openSidebarRow) {
            if !isCurrentSidebarKey(event, command: NavigationShortcuts.openSidebarRow) || onOpenKey() { return true }
        } else if event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            switch event.specialKey {
            case .leftArrow? where onDisclosureKey(.collapse): return true
            case .rightArrow? where onDisclosureKey(.expand): return true
            default: break
            }
        }
        return false
    }

    /// Also recognizes a removed default so AppKit cannot run the old action after it moves.
    private func matchesSidebarKey(_ event: NSEvent, command: ShortcutCommand) -> Bool {
        command.defaultKeys.contains { $0.matches(event) } || isCurrentSidebarKey(event, command: command)
    }

    /// Keys still assigned to this sidebar action.
    private func isCurrentSidebarKey(_ event: NSEvent, command: ShortcutCommand) -> Bool {
        ShortcutBindings.shared.keys(for: command).contains { $0.matches(event) }
    }
}

/// What Left and Right ask of a section from the keyboard.
package enum SectionDisclosure: Sendable, Equatable {
    /// Left: collapse it.
    case collapse
    /// Right: expand it.
    case expand
}

/// A step of Up or Down through the list.
package enum RowStep: Sendable, Equatable {
    /// Up: the row above.
    case up
    /// Down: the row below.
    case down
}
