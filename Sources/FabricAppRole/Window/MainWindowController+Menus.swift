internal import AppKit
internal import FabricAccount
internal import FabricCore
internal import FabricPresentation
internal import FabricUI

/// The menus the window opens for an account (DESIGN.md 3.19): a context menu (the room list's, a message's, a space
/// tile's), the hover bar's and the header's menus, and the rail's account and profile menus name the account's
/// conversations, people and user ID; the Settings window's pop-ups name the account of its pane, and the Dock menu
/// every account's conversations. While one is open, main-actor work goes on, so an account can leave under it: each
/// menu that begins tracking is registered with the scope of every account it may name, and the account's departure
/// ends its tracking (`NSMenu.cancelTracking()`) as Escape would, so no menu of an account that left stays open with
/// its names, and no other account's departure ends a menu that does not name it.
extension MainWindowController {
    /// The identifier of the account tile's menu, which names every signed-in account.
    static let accountMenuIdentifier = NSUserInterfaceItemIdentifier("fabric.accountMenu")

    /// `menu` began tracking: unless it belongs to the menu bar, it is registered with the scope of each account it may
    /// name (`accountsNamed(by:)`).
    func menuBegan(_ menu: NSMenu) {
        openMenus.removeAll { $0.menu == nil || $0.menu === menu }
        guard !isInMenuBar(menu) else {
            return
        }
        let named = accountsNamed(by: menu).map { scopes.scope(of: $0) }
        let registrations = named.compactMap { scope in
            scope.own(.menu) { [weak menu] in
                menu?.cancelTracking()
            }
        }
        guard !registrations.isEmpty else {
            return
        }
        openMenus.append(OpenMenu(menu: menu, registrations: registrations))
    }

    /// `menu` ended tracking: its registrations end, and no departure touches it any more.
    func menuEnded(_ menu: NSMenu) {
        for open in openMenus where open.menu === menu {
            open.registrations.forEach { $0.end() }
        }
        openMenus.removeAll { $0.menu == nil || $0.menu === menu }
    }

    /// The accounts `menu` may name: every signed-in account for the account tile's menu and the Dock menu (and its
    /// Show All Mentions submenu); for a menu that opened in the Settings window, the account of an account's pane,
    /// every signed-in account for the panes that list or choose among the accounts (Notifications and Privacy &
    /// Security with their Account pop-up, Agents, Storage, Sync) and none for the panes of the Mac's own settings; otherwise
    /// the account the window shows.
    func accountsNamed(by menu: NSMenu) -> [AccountKey] {
        if menu.identifier == Self.accountMenuIdentifier || menu.identifier == DockMenuBuilder.menuIdentifier {
            return signedInAccounts.map(\.key)
        }
        if let settings, let settingsWindow = settings.window, menuWindow(menu) === settingsWindow {
            switch settings.model.pane {
            case .account(let account, _): return [account]
            case .notifications, .privacyAndSecurity, .agents, .storage, .sync: return signedInAccounts.map(\.key)
            case .appearance, .messagesAndMedia, .shortcuts, .accessibility, .calls, .softwareUpdates, .advanced: return []
            }
        }
        return session.map { [$0.surface.key] } ?? []
    }

    /// Whether `menu` is the menu bar or one of its menus, which name nothing of an account but the shown conversation's
    /// facts and stay open across a departure.
    private func isInMenuBar(_ menu: NSMenu) -> Bool {
        Self.holds(menuBar.menu, menu)
    }

    /// Whether `tree` is `menu` or holds it among its submenus at any depth.
    private static func holds(_ tree: NSMenu, _ menu: NSMenu) -> Bool {
        tree === menu || tree.items.contains { item in item.submenu.map { holds($0, menu) } ?? false }
    }
}

/// A menu open now and its registrations with the scopes of the accounts it names.
@MainActor
final class OpenMenu {
    /// The menu, while it exists.
    weak var menu: NSMenu?
    /// Its registrations, which end when its tracking ends.
    let registrations: [AccountPresentation]

    /// `menu`, registered as `registrations`.
    init(menu: NSMenu, registrations: [AccountPresentation]) {
        self.menu = menu
        self.registrations = registrations
    }
}
