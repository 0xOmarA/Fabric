package import AppKit
internal import FabricComponents
package import FabricCore
internal import FabricStrings

/// Builds the Dock menu synchronously, without reading the store or opening a window.
package enum DockMenuBuilder {
    /// Account departure ends tracking of the menu while it can still name a conversation.
    package static let menuIdentifier = NSUserInterfaceItemIdentifier("fabric.dockMenu")

    /// Failed conversations route to the oldest undelivered message in their account. New Message
    /// follows the same availability as the menu bar.
    package static func menu(
        _ facts: DockMenuFacts, open: @escaping (AccountKey, RoomId) -> Void, newMessage: @escaping () -> Void
    ) -> NSMenu {
        let menu = NSMenu()
        menu.identifier = menuIdentifier
        menu.autoenablesItems = false
        if !facts.accountsReadable {
            let notice = NSMenuItem(title: AppCopy.dockAccountsUnreadable, action: nil, keyEquivalent: "")
            notice.isEnabled = false
            menu.addItem(notice)
            menu.addItem(.separator())
        }

        let failed = facts.undelivered
        if !failed.isEmpty {
            menu.addItem(.sectionHeader(title: L10n.dockNotDelivered()))
            for room in failed {
                let item = NSMenuItem(title: room.name) { open(room.account, room.room) }
                if facts.accounts.count > 1 {
                    item.subtitle = facts.accounts.first { $0.key == room.account }?.name
                }
                menu.addItem(item)
            }
            menu.addItem(.separator())
        }

        let compose = NSMenuItem(title: L10n.menuNewMessage(), perform: newMessage)
        compose.isEnabled = facts.newMessageEnabled
        menu.addItem(compose)
        return menu
    }
}
