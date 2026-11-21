package import AppKit
package import FabricComponents
internal import FabricStrings

/// Binds the kit's native conversation table to the application's row types and copy.
package final class RoomListTableView: SidebarListTable {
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
            guard let view = responder as? NSView, view is RoomListRowView || view is SidebarSectionHeaderView else { return false }
            return SidebarFirstClick.takes(event, in: view)
        }
        onFocusChanged = { [weak self] focused in self?.onKeyboardFocus(focused ? .focused : .unfocused) }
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
