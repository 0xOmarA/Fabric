package import AppKit
package import FabricStrings

/// Builds the menu bar in code (ES 1.8.1: menus in code, no nibs) from `MenuLayout`, with titles from the strings table
/// in the user's language.
///
/// A Fabric item sends its `FabricMenuActions` selector with no target, so AppKit walks the responder chain from the
/// focused view to the window's delegate, the window's `FabricMenuRouter`, which hands it to the registered responder;
/// with none registered AppKit finds no target and the item is disabled (DESIGN.md 3.29's stub validation).
///
/// ```swift
/// let bar = MainMenuBuilder.build()
/// bar.facts = windowController           // the View, Conversation and Help menus ask it from menuNeedsUpdate(_:)
/// NSApp.mainMenu = bar.menu
/// ```
package enum MainMenuBuilder {
    /// The menu bar.
    package static func build(resolver: L10nResolver = .main, bindings: ShortcutBindings = .shared) -> FabricMenuBar {
        let bar = FabricMenuBar(resolver: resolver, bindings: bindings)
        for spec in MenuLayout.menus {
            let submenu = menu(spec, resolver: resolver, bar: bar)
            let item = NSMenuItem(title: submenu.title, action: nil, keyEquivalent: "")
            item.submenu = submenu
            bar.menu.addItem(item)
        }
        return bar
    }

    /// One menu, registered with `bar` under its role.
    private static func menu(_ spec: MenuSpec, resolver: L10nResolver, bar: FabricMenuBar) -> NSMenu {
        let menu = NSMenu(title: resolver.render(spec.title, arguments: []))
        for entry in spec.entries {
            switch entry {
            case .item(let item):
                menu.addItem(self.item(item, resolver: resolver, bar: bar))
            case .submenu(let inner):
                let holder = NSMenuItem(title: resolver.render(inner.title, arguments: []), action: nil, keyEquivalent: "")
                holder.submenu = self.menu(inner, resolver: resolver, bar: bar)
                menu.addItem(holder)
            case .services:
                let holder = NSMenuItem(title: bar.servicesMenu.title, action: nil, keyEquivalent: "")
                holder.submenu = bar.servicesMenu
                menu.addItem(holder)
            case .tags:
                let holder = NSMenuItem(title: resolver.render(.menuTags, arguments: []), action: nil, keyEquivalent: "")
                holder.identifier = FabricMenuBar.tagsIdentifier
                holder.submenu = bar.tagsMenu
                menu.addItem(holder)
            case .separator:
                menu.addItem(.separator())
            }
        }
        for command in ShortcutRegistry.registered where command.menu == spec.role {
            menu.addItem(item(command.menuItem, resolver: resolver, bar: bar))
        }
        bar.adopt(menu, as: spec.role)
        return menu
    }

    /// One item.
    private static func item(_ spec: MenuItemSpec, resolver: L10nResolver, bar: FabricMenuBar) -> NSMenuItem {
        let title: String =
            switch spec.title {
            case .key(let key): resolver.render(key, arguments: [])
            case .space(let space): L10n.menuSpace(number: space.rawValue, resolver: resolver)
            case .pinned(let pin): L10n.menuGoToPinned(number: pin.rawValue, resolver: resolver)
            }
        let equivalent = spec.shortcutID.flatMap { bar.bindings.keys(for: $0).first { !$0.modifiers.isEmpty } }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: equivalent?.key ?? "")
        item.keyEquivalentModifierMask = equivalent?.modifiers.mask ?? []
        item.representedObject = spec.shortcutID
        switch spec.action {
        case .fabric(let action, let tag):
            item.action = action.selector
            item.tag = tag
        case .responderChain(let selector, let tag):
            item.action = NSSelectorFromString(selector)
            item.tag = tag
        case .fontTrait(let trait):
            item.action = #selector(NSFontManager.addFontTrait(_:))
            item.tag = Int(trait.rawValue)
            item.target = NSFontManager.shared
        case .shortcut:
            item.target = bar
            item.action = #selector(FabricMenuBar.performShortcut(_:))
            item.isHidden = equivalent == nil
        case .application(let selector):
            item.action = NSSelectorFromString(selector)
            item.target = NSApp
        }
        return item
    }
}

/// The built menu bar: the menus AppKit must know, and the delegate of the menus whose items the shell shows, hides or
/// titles each time they open (DESIGN.md 3.29: View › Show Sidebar or Hide Sidebar, Show Details or Hide Details and the
/// space items, the Conversation menu's gated items and Tags ›, Help › Contact Server Support…).
@MainActor
package final class FabricMenuBar: NSObject, NSMenuDelegate, NSMenuItemValidation {
    /// The identifier of Conversation › Tags ›.
    nonisolated package static let tagsIdentifier = NSUserInterfaceItemIdentifier("fabric.menu.tags")

    /// The menu bar.
    package let menu = NSMenu(title: "")
    /// The Services submenu (`NSApp.servicesMenu`).
    package let servicesMenu: NSMenu
    /// Conversation › Tags ›, whose items W14.4 fills from the submenu's own `menuNeedsUpdate(_:)`.
    package let tagsMenu: NSMenu
    /// The menus by role.
    private var menus: [MenuRole: NSMenu] = [:]
    /// The base titles of the View, Conversation and Help menus' items, restored when a fact gives no title of its own.
    private var baseTitles: [ObjectIdentifier: String] = [:]
    /// Who decides what the gated items show: the main window's controller.
    package weak var facts: (any MenuBarFacts)?
    /// Counts for checks.
    package private(set) var updates = 0
    /// Fills Conversation › Tags › as it opens, with the shown conversation's tags; the main window sets it.
    package var fillTags: (NSMenu) -> Void = { _ in }

    /// Current local assignments, shared with the key dispatcher.
    let bindings: ShortcutBindings

    /// An empty bar whose titles come from `resolver`.
    init(resolver: L10nResolver, bindings: ShortcutBindings) {
        self.bindings = bindings
        servicesMenu = NSMenu(title: resolver.render(.menuServices, arguments: []))
        tagsMenu = NSMenu(title: resolver.render(.menuTags, arguments: []))
        super.init()
        tagsMenu.delegate = self
        NotificationCenter.default.addObserver(self, selector: #selector(shortcutBindingsChanged(_:)), name: ShortcutBindings.didChange, object: nil)
    }

    /// Refreshes the key equivalents without replacing the observed menu or its items.
    @objc private func shortcutBindingsChanged(_ notification: Notification) {
        guard notification.object as? ShortcutBindings === bindings else {
            return
        }
        updateShortcutKeys(in: menu)
    }

    /// Updates each command the current menu already displays.
    private func updateShortcutKeys(in menu: NSMenu) {
        for item in menu.items {
            if let id = item.representedObject as? String {
                let key = bindings.keys(for: id).first { !$0.modifiers.isEmpty }
                item.keyEquivalent = key?.key ?? ""
                item.keyEquivalentModifierMask = key?.modifiers.mask ?? []
                if item.action == #selector(performShortcut(_:)) {
                    item.isHidden = key == nil
                }
            }
            if let submenu = item.submenu { updateShortcutKeys(in: submenu) }
        }
    }

    /// Whether the relevant window can perform this shortcut from its menu.
    package func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let id = item.representedObject as? String, let window = NSApp.keyWindow as? ShellWindow,
              !window.isComposing, !window.isUnderSheet else { return false }
        return window.shortcuts.canPerform(id)
    }

    /// Forwards a menu press through the same availability check as its key.
    @objc func performShortcut(_ item: NSMenuItem) {
        guard validateMenuItem(item), let id = item.representedObject as? String,
              let window = NSApp.keyWindow as? ShellWindow else { return }
        window.shortcuts.perform(id)
    }

    /// The Window menu (`NSApp.windowsMenu`).
    package var windowsMenu: NSMenu? {
        menus[.window]
    }

    /// The Help menu (`NSApp.helpMenu`).
    package var helpMenu: NSMenu? {
        menus[.help]
    }

    /// The menu of `role`, if the bar has one.
    package func menu(_ role: MenuRole) -> NSMenu? {
        menus[role]
    }

    /// Records a built menu; the View, Conversation and Help menus get this bar as their delegate.
    func adopt(_ built: NSMenu, as role: MenuRole) {
        switch role {
        case .view, .conversation, .help:
            built.delegate = self
            for item in built.items {
                baseTitles[ObjectIdentifier(item)] = item.title
            }
        case .application, .file, .edit, .find, .format, .window, .other:
            break
        }
        if role != .other, menus[role] == nil {
            menus[role] = built
        }
    }

    /// Shows, hides and titles the gated items from the facts as the menu opens; with no facts every item shows with its
    /// base title (and validation disables what nobody answers).
    package func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === tagsMenu {
            fillTags(menu)
            return
        }
        updates += 1
        for item in menu.items {
            let subject: MenuBarItem
            if item.identifier == Self.tagsIdentifier {
                subject = .tags
            } else if item.action == FabricMenuAction.showSpace.selector, let slot = SpaceSlot(rawValue: item.tag) {
                subject = .space(slot)
            } else if item.action == FabricMenuAction.goToPinned.selector, let place = PinnedShortcut(rawValue: item.tag) {
                subject = .favourite(place)
            } else if let selector = item.action, let action = FabricMenuAction(selector: selector) {
                subject = .action(action)
            } else {
                continue
            }
            let appearance = facts?.appearance(of: subject) ?? .shown
            let base = baseTitles[ObjectIdentifier(item)] ?? item.title
            switch appearance {
            case .absent:
                item.isHidden = true
            case .shown:
                item.isHidden = false
                item.title = base
            case .titled(let title):
                item.isHidden = false
                item.title = title
            }
        }
        hideStrandedSeparators(in: menu)
    }

    /// Hides separators with no shown item between them and the previous shown separator, or at either end, so hiding
    /// a group of items leaves no doubled line.
    private func hideStrandedSeparators(in menu: NSMenu) {
        var previousShownIsSeparator = true
        var lastShownSeparator: NSMenuItem?
        for item in menu.items {
            if item.isSeparatorItem {
                item.isHidden = previousShownIsSeparator
                if !item.isHidden {
                    lastShownSeparator = item
                    previousShownIsSeparator = true
                }
            } else if !item.isHidden {
                previousShownIsSeparator = false
                lastShownSeparator = nil
            }
        }
        lastShownSeparator?.isHidden = true
    }
}

/// An item of the menu bar whose appearance a fact decides.
nonisolated package enum MenuBarItem: Sendable, Hashable {
    /// The item sending `action`.
    case action(FabricMenuAction)
    /// Conversation › Tags ›.
    case tags
    /// One of View's space items, shown while the rail has a space in its place.
    case space(SpaceSlot)
    /// One of the Go to Favourite items, shown and titled with the conversation while the Favourites section holds one
    /// in its place (3.29.3).
    case favourite(PinnedShortcut)
}

/// How a gated item appears when its menu opens.
nonisolated package enum MenuItemAppearance: Sendable, Equatable {
    /// Hidden: its fact says the action cannot work here (owner decision 15).
    case absent
    /// Shown with its base title.
    case shown
    /// Shown with this title (Unpin, Show Alerts, Remove from Low Priority, Hide Sidebar, Hide Details, Verify Alice…).
    case titled(String)
}

/// Who decides the gated items of the menu bar: the main window's controller, from the shown conversation's facts and
/// the registered responders' `FabricMenuVisibility`.
@MainActor package protocol MenuBarFacts: AnyObject {
    /// How `item` appears now.
    func appearance(of item: MenuBarItem) -> MenuItemAppearance
}
