package import AppKit
internal import FabricComponents
internal import FabricStrings
internal import FabricTextLayout

/// A supported conversation command shared by the row's swipe strip and context menu (DESIGN.md 3.4.5).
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

    /// The kit action, invoking the host's live command lookup on release.
    func buttonAction(perform: @escaping @MainActor () -> Void) -> RowSwipeActionsView.Action {
        let image = kind.symbol.flatMap { FabricSymbol.image(SymbolUse($0, 13, .semibold)) }
        return .init(title: kind.title, image: image, fill: kind.colour, ink: RowSwipeKind.titleInk, reachesOthers: kind == .leave, perform: perform)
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
        case .markRead: L10n.cardMarkAsRead()
        case .markUnread: L10n.cardMarkAsUnread()
        case .hideAlerts: L10n.cardHideAlerts()
        case .showAlerts: L10n.cardShowAlerts()
        case .leave: L10n.menuLeaveRoom()
        }
    }

    /// The matching context item keeps its existing confirmation wording for Leave.
    package var menuTitle: String {
        self == .leave ? L10n.menuLeaveConversation() : title
    }

    /// Its symbol; every action has one, so the actions beside each other read alike (the owner's report 6 of
    /// 2026-11-22).
    package var symbol: SymbolName? {
        switch self {
        case .markRead: .messageFill
        case .markUnread: .messageBadgeFilledFill
        case .hideAlerts: .bellSlashFill
        case .showAlerts: .bellFill
        case .leave: .rectanglePortraitAndArrowRight
        }
    }

    /// Whether it is drawn in the destructive style.
    package var destructive: Bool {
        self == .leave
    }
}
