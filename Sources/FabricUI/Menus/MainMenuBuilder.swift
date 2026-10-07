package import AppKit
package import FabricStrings

/// Builds the main menu in code (ES 1.8.1: menus in code, no nibs) from `MenuLayout`, with titles from the strings
/// table in the user's language.
///
/// ```swift
/// let built = MainMenuBuilder.build()
/// NSApp.mainMenu = built.menu
/// NSApp.servicesMenu = built.servicesMenu
/// NSApp.windowsMenu = built.windowsMenu
/// ```
package enum MainMenuBuilder {
    /// The main menu.
    package static func build(resolver: L10nResolver = .main) -> BuiltMainMenu {
        let menu = NSMenu(title: "")
        let services = NSMenu(title: resolver.render(.menuServices, arguments: []))
        var windows = NSMenu(title: "")
        var help = NSMenu(title: "")
        for spec in MenuLayout.menus {
            let submenu = self.menu(spec, resolver: resolver, services: services)
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
            if spec.title == .menuWindow { windows = submenu }
            if spec.title == .menuHelp { help = submenu }
        }
        return BuiltMainMenu(menu: menu, servicesMenu: services, windowsMenu: windows, helpMenu: help)
    }

    /// One menu.
    private static func menu(_ spec: MenuSpec, resolver: L10nResolver, services: NSMenu) -> NSMenu {
        let menu = NSMenu(title: resolver.render(spec.title, arguments: []))
        for entry in spec.entries {
            switch entry {
            case .item(let item):
                menu.addItem(self.item(item, resolver: resolver))
            case .submenu(let inner):
                let holder = NSMenuItem(title: resolver.render(inner.title, arguments: []), action: nil, keyEquivalent: "")
                holder.submenu = self.menu(inner, resolver: resolver, services: services)
                menu.addItem(holder)
            case .services:
                let holder = NSMenuItem(title: services.title, action: nil, keyEquivalent: "")
                holder.submenu = services
                menu.addItem(holder)
            case .separator:
                menu.addItem(.separator())
            }
        }
        return menu
    }

    /// One item.
    private static func item(_ spec: MenuItemSpec, resolver: L10nResolver) -> NSMenuItem {
        let title: String =
            switch spec.title {
            case .key(let key): resolver.render(key, arguments: [])
            case .space(let slot): L10n.menuSpace(number: slot.rawValue, resolver: resolver)
            }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: spec.key?.key ?? "")
        item.keyEquivalentModifierMask = spec.key?.modifiers.mask ?? []
        switch spec.action {
        case .fabric(let command):
            item.action = #selector(MenuCommandResponder.performFabricCommand(_:))
            item.representedObject = MenuCommandBox(command)
        case .responderChain(let selector, let tag):
            item.action = NSSelectorFromString(selector)
            item.tag = tag
        case .composer(let selector):
            item.action = NSSelectorFromString(selector)
        case .fontTrait(let trait):
            item.action = #selector(NSFontManager.addFontTrait(_:))
            item.tag = Int(trait.rawValue)
            item.target = NSFontManager.shared
        case .application(let selector):
            item.action = NSSelectorFromString(selector)
            item.target = NSApp
        }
        return item
    }
}

/// The built main menu and the submenus the application object must know.
package struct BuiltMainMenu {
    /// The menu bar.
    package let menu: NSMenu
    /// The Services submenu (`NSApp.servicesMenu`).
    package let servicesMenu: NSMenu
    /// The Window menu (`NSApp.windowsMenu`).
    package let windowsMenu: NSMenu
    /// The Help menu (`NSApp.helpMenu`).
    package let helpMenu: NSMenu
}

/// A menu command as a menu item's represented object.
nonisolated final class MenuCommandBox: NSObject {
    /// The command.
    let command: MenuCommand

    /// A box of `command`.
    init(_ command: MenuCommand) {
        self.command = command
    }
}
