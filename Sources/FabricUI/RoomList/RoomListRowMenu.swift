package import AppKit
internal import FabricStrings

/// A row's swipe actions (DESIGN.md 3.4.5, `outlineView(_:rowActionsForRow:edge:)`): the leading edge's Mark as Read
/// or Mark as Unread, as the menu item flips, and the trailing edge's Hide Alerts or Show Alerts and Leave. Each
/// follows its menu item's fact, so the window builds them from the same facts as the row's menu; a held, knocked or
/// invited row has none.
///
/// The list offers a swipe only while its window is the key window: a swipe over Fabric's window while another app is
/// active reveals nothing and acts on nothing, so no receipt or leave starts from a gesture over a window the person
/// has not brought forward (`RoomListViewController.swipeActions(forRow:edge:)`).
///
/// ```swift
/// RowSwipe(.markRead) { markRead(room) }.rowAction()
/// ```
@MainActor
package struct RowSwipe {
    /// Which action.
    package let kind: RowSwipeKind
    /// What it does.
    package let perform: @MainActor () -> Void

    /// A swipe of `kind` that runs `perform`.
    package init(_ kind: RowSwipeKind, perform: @escaping @MainActor () -> Void) {
        self.kind = kind
        self.perform = perform
    }

    /// The table's row action: the title, the symbol and the colour of 3.4.5, Leave in the destructive style.
    package func rowAction() -> NSTableViewRowAction {
        let perform = perform
        let action = NSTableViewRowAction(style: kind.destructive ? .destructive : .regular, title: kind.title) { _, _ in
            MainActor.assumeIsolated {
                perform()
            }
        }
        if let symbol = kind.symbol {
            action.image = FabricSymbol.image(SymbolUse(symbol, 15, .medium))
        }
        if let colour = kind.colour {
            action.backgroundColor = colour
        }
        return action
    }
}

/// The swipe actions of 3.4.5.
nonisolated package enum RowSwipeKind: Sendable, Hashable, CaseIterable {
    /// Leading, on an unread or marked row.
    case markRead
    /// Leading, on a read row.
    case markUnread
    /// Trailing, while alerts show.
    case hideAlerts
    /// Trailing, while alerts are hidden.
    case showAlerts
    /// Trailing, last.
    case leave

    /// The edge it is on.
    package var edge: NSTableView.RowActionEdge {
        switch self {
        case .markRead, .markUnread: .leading
        case .hideAlerts, .showAlerts, .leave: .trailing
        }
    }

    /// Its title, the menu item's.
    package var title: String {
        switch self {
        case .markRead: L10n.menuMarkAsRead()
        case .markUnread: L10n.menuMarkAsUnread()
        case .hideAlerts: L10n.menuHideAlerts()
        case .showAlerts: L10n.menuShowAlerts()
        case .leave: L10n.menuLeaveRoom()
        }
    }

    /// Its symbol; Leave shows its word alone.
    package var symbol: SymbolName? {
        switch self {
        case .markRead: .messageFill
        case .markUnread: .messageBadgeFilledFill
        case .hideAlerts: .bellSlashFill
        case .showAlerts: .bellFill
        case .leave: nil
        }
    }

    /// Whether it is drawn in the destructive style.
    package var destructive: Bool {
        self == .leave
    }
}
