package import AppKit
internal import Foundation
internal import FabricStrings

/// The main window's toolbar (DESIGN.md 3.3): Filter, the sidebar's tracking separator, Compose, the title chip in the
/// centre, the call item [D26] and the inspector's tracking separator, with Show Sidebar at the front only while the
/// sidebar is collapsed.
///
/// Which items it holds follows the window's state (3.3's state table and 3.29's call states): with no conversation
/// shown only Filter, Compose and, while collapsed, Show Sidebar; over a conversation the chip and, where 3.29's call
/// facts hold, the call item, which reads Join for the account's call in this conversation; over a store that cannot
/// open nothing at all. The enabled states are set from the state, never by AppKit's validation, so the toolbar and the
/// menu bar read one fact.
///
/// ```swift
/// let toolbar = MainToolbar(chip: chip)
/// window.toolbar = toolbar.toolbar
/// toolbar.apply(.conversation(compose: .enabled, call: .menu(.enabled)))
/// ```
package final class MainToolbar: NSObject, NSToolbarDelegate {
    /// The toolbar.
    package let toolbar: NSToolbar
    /// The title chip, the centred item's view.
    package let chip: TitleChipView
    /// The Filter menu's menu, which W14.4 fills.
    package let filterMenu = NSMenu(title: L10n.toolbarFilter())
    /// The call item's menu: Video Call, Voice Call, a separator and Share My Screen….
    package let callMenu = NSMenu(title: L10n.toolbarVideoCall())
    /// The state shown.
    package private(set) var state = ToolbarState.noConversation(compose: .enabled)
    /// Runs when the Join item is pressed.
    package var onJoin: () -> Void = {}
    /// Whether the sidebar is collapsed, which adds Show Sidebar at the front.
    package private(set) var sidebar = SidebarPresence.shown
    /// The items built, by identifier.
    private var built: [NSToolbarItem.Identifier: NSToolbarItem] = [:]

    /// The identifier of the Filter menu.
    package static let filter = NSToolbarItem.Identifier("fabric.toolbar.filter")
    /// The identifier of Compose.
    package static let compose = NSToolbarItem.Identifier("fabric.toolbar.compose")
    /// The identifier of the title chip.
    package static let titleChip = NSToolbarItem.Identifier("fabric.toolbar.titleChip")
    /// The identifier of the call item [D26], as its menu.
    package static let call = NSToolbarItem.Identifier("fabric.toolbar.call")
    /// The identifier of the call item while it reads Join.
    package static let join = NSToolbarItem.Identifier("fabric.toolbar.join")

    /// A toolbar whose centred item is `chip`.
    package init(chip: TitleChipView) {
        self.chip = chip
        // Each window's toolbar is its own: toolbars sharing an identifier form a family whose items AppKit keeps in step.
        toolbar = NSToolbar(identifier: "FabricMainToolbar-\(UUID().uuidString)")
        super.init()
        toolbar.delegate = self
        toolbar.allowsUserCustomization = false
        toolbar.autosavesConfiguration = false
        toolbar.displayMode = .iconOnly
        toolbar.centeredItemIdentifiers = [Self.titleChip]
        let video = NSMenuItem(title: L10n.toolbarVideoCall(), action: FabricMenuAction.startVideoCall.selector, keyEquivalent: "")
        let voice = NSMenuItem(title: L10n.toolbarVoiceCall(), action: FabricMenuAction.startVoiceCall.selector, keyEquivalent: "")
        let share = NSMenuItem(title: L10n.menuShareMyScreen(), action: FabricMenuAction.shareMyScreen.selector, keyEquivalent: "")
        callMenu.items = [video, voice, .separator(), share]
    }

    /// The identifiers the toolbar holds in `state` with the sidebar `sidebar`, in order.
    package static func identifiers(for state: ToolbarState, sidebar: SidebarPresence) -> [NSToolbarItem.Identifier] {
        var items: [NSToolbarItem.Identifier] = []
        if case .collapsed = sidebar {
            items.append(.toggleSidebar)
        }
        switch state {
        case .hidden:
            return []
        case .noConversation:
            items += [filter, .sidebarTrackingSeparator, compose]
        case .conversation(_, let call):
            items += [filter, .sidebarTrackingSeparator, compose, .flexibleSpace, titleChip, .flexibleSpace]
            switch call {
            case .hidden: break
            case .menu: items.append(Self.call)
            case .join: items.append(join)
            }
            items.append(.inspectorTrackingSeparator)
        }
        return items
    }

    /// Shows `state`.
    package func apply(_ state: ToolbarState) {
        self.state = state
        rebuild()
    }

    /// The sidebar collapsed or came back.
    package func sidebarChanged(_ presence: SidebarPresence) {
        guard presence != sidebar else {
            return
        }
        sidebar = presence
        rebuild()
    }

    /// The identifiers the toolbar holds now.
    package var currentIdentifiers: [NSToolbarItem.Identifier] {
        toolbar.items.map(\.itemIdentifier)
    }

    /// The item of `identifier` if the toolbar holds it.
    package func item(_ identifier: NSToolbarItem.Identifier) -> NSToolbarItem? {
        toolbar.items.first { $0.itemIdentifier == identifier }
    }

    /// Brings the toolbar's items and enabled states to the state.
    private func rebuild() {
        let wanted = Self.identifiers(for: state, sidebar: sidebar)
        toolbar.isVisible = !wanted.isEmpty
        if currentIdentifiers != wanted {
            while !toolbar.items.isEmpty {
                toolbar.removeItem(at: 0)
            }
            for (index, identifier) in wanted.enumerated() {
                toolbar.insertItem(withItemIdentifier: identifier, at: index)
            }
        }
        applyEnabledStates()
    }

    /// The enabled states the state names.
    private func applyEnabledStates() {
        let compose: ItemEnablement
        switch state {
        case .hidden: return
        case .noConversation(let enablement): compose = enablement
        case .conversation(let enablement, let call):
            compose = enablement
            switch call {
            case .hidden: break
            case .menu(let enablement): item(Self.call)?.isEnabled = enablement == .enabled
            case .join(let join):
                let joinItem = item(Self.join)
                joinItem?.isEnabled = join.enablement == .enabled
                joinItem?.toolTip = L10n.toolbarJoin()
                switch join.purpose {
                case .answer: joinItem?.view?.setAccessibilityHelp(L10n.toolbarJoinAnswersHint())
                case .showCall: joinItem?.view?.setAccessibilityHelp(L10n.toolbarJoinShowsCallHint())
                }
            }
        }
        item(Self.compose)?.isEnabled = compose == .enabled
    }

    /// The Join item's press.
    @objc private func joinPressed(_ sender: Any?) {
        onJoin()
    }

    // MARK: NSToolbarDelegate

    /// Builds the item of `itemIdentifier`.
    package func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        if let existing = built[itemIdentifier] {
            return existing
        }
        let item: NSToolbarItem
        switch itemIdentifier {
        case Self.filter:
            let menuItem = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            menuItem.menu = filterMenu
            menuItem.showsIndicator = false
            menuItem.image = FabricSymbol.image(.filter)
            menuItem.label = L10n.toolbarFilter()
            item = menuItem
        case Self.compose:
            let compose = NSToolbarItem(itemIdentifier: itemIdentifier)
            compose.image = FabricSymbol.image(.compose)
            compose.label = L10n.toolbarNewMessage()
            compose.action = FabricMenuAction.newMessage.selector
            compose.autovalidates = false
            compose.visibilityPriority = .high
            item = compose
        case Self.titleChip:
            let chipItem = NSToolbarItem(itemIdentifier: itemIdentifier)
            chipItem.view = chip
            chipItem.isBordered = false
            chipItem.label = chip.content.name
            item = chipItem
        case Self.call:
            let callItem = NSMenuToolbarItem(itemIdentifier: itemIdentifier)
            callItem.menu = callMenu
            callItem.showsIndicator = false
            callItem.image = FabricSymbol.image(.videoCall)
            callItem.label = L10n.toolbarVideoCall()
            callItem.autovalidates = false
            callItem.visibilityPriority = .high
            item = callItem
        case Self.join:
            let joinItem = NSToolbarItem(itemIdentifier: itemIdentifier)
            joinItem.title = L10n.toolbarJoin()
            joinItem.label = L10n.toolbarJoin()
            joinItem.isBordered = true
            joinItem.style = .prominent
            joinItem.target = self
            joinItem.action = #selector(joinPressed(_:))
            joinItem.autovalidates = false
            joinItem.visibilityPriority = .high
            item = joinItem
        default:
            return nil
        }
        built[itemIdentifier] = item
        return item
    }

    /// Every item the toolbar may hold.
    package func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, Self.filter, .sidebarTrackingSeparator, Self.compose, .flexibleSpace, Self.titleChip, Self.call, Self.join, .inspectorTrackingSeparator]
    }

    /// The items of the toolbar's first state.
    package func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        Self.identifiers(for: state, sidebar: sidebar)
    }
}

/// What the toolbar shows (DESIGN.md 3.3's states).
nonisolated package enum ToolbarState: Sendable, Equatable {
    /// The store cannot open: no toolbar.
    case hidden
    /// No conversation is shown (a locked account included, whose Compose is disabled).
    case noConversation(compose: ItemEnablement)
    /// A conversation, a preview or an invite is shown: the chip, and the call item as 3.29's call facts say.
    case conversation(compose: ItemEnablement, call: CallToolbarItem)
}

/// Whether a toolbar item is enabled.
nonisolated package enum ItemEnablement: Sendable, Equatable {
    /// Enabled.
    case enabled
    /// Disabled for a temporary state.
    case disabled
}

/// The call item [D26] in each of 3.29's call states.
nonisolated package enum CallToolbarItem: Sendable, Equatable {
    /// Not in the toolbar: a placing fact fails, a preview, an invite or a held conversation is shown.
    case hidden
    /// The `video` menu item: enabled, or disabled offline or while another conversation's call is under way.
    case menu(ItemEnablement)
    /// The green Join item for the account's call in this conversation.
    case join(JoinItem)
}

/// The Join item: what it does and whether it is enabled.
nonisolated package struct JoinItem: Sendable, Equatable {
    /// What pressing it does.
    package let purpose: JoinPurpose
    /// Whether it is enabled (only an answer offline is not).
    package let enablement: ItemEnablement

    /// A Join item for `purpose`, `enablement`.
    package init(purpose: JoinPurpose, enablement: ItemEnablement) {
        self.purpose = purpose
        self.enablement = enablement
    }
}

/// What the Join item does.
nonisolated package enum JoinPurpose: Sendable, Equatable {
    /// Answers the call ringing for the user, as the ring mirror's Accept does.
    case answer
    /// Brings the call window forward, as Window › Call Window does.
    case showCall
}

/// Whether the sidebar is shown.
nonisolated package enum SidebarPresence: Sendable, Equatable {
    /// Shown, at any width.
    case shown
    /// Collapsed: Show Sidebar is the toolbar's first item.
    case collapsed
}
