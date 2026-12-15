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
                add(item, to: menu, resolver: resolver, bar: bar)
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
            case .accounts:
                let holder = NSMenuItem(title: resolver.render(.menuAccount, arguments: []), action: nil, keyEquivalent: "")
                holder.identifier = FabricMenuBar.accountsIdentifier
                holder.isHidden = true
                menu.addItem(holder)
            case .separator:
                menu.addItem(.separator())
            }
        }
        for command in ShortcutRegistry.registered where command.resolvedMenu == spec.role {
            add(command.menuItem, to: menu, resolver: resolver, bar: bar)
        }
        bar.adopt(menu, as: spec.role)
        return menu
    }

    /// Adds the command's one visible item and, for each further key, a hidden item that only carries that key (A147:
    /// a menu lists each command once, however many keys it has).
    private static func add(_ spec: MenuItemSpec, to menu: NSMenu, resolver: L10nResolver, bar: FabricMenuBar) {
        let command = ShortcutRegistry.commands.first { $0.id == spec.shortcutID }
        let keys = command?.defaultKeys.filter { !$0.modifiers.isEmpty } ?? []
        for index in 0..<max(1, keys.count) {
            let item = item(spec, resolver: resolver, bar: bar)
            menu.addItem(item)
            if let command {
                let hidesWithoutKey: Bool
                if case .shortcut = spec.action {
                    hidesWithoutKey = true
                } else {
                    hidesWithoutKey = index > 0
                }
                bar.project(item, command: command, keyIndex: index, hidesWithoutKey: hidesWithoutKey)
            }
        }
    }

    /// One item.
    private static func item(_ spec: MenuItemSpec, resolver: L10nResolver, bar: FabricMenuBar) -> NSMenuItem {
        let title: String =
            switch spec.title {
            case .key(let key): resolver.render(key, arguments: [])
            case .space(let space): L10n.menuSpace(number: space.rawValue, resolver: resolver)
            case .pinned(let pin): L10n.menuGoToPinned(number: pin.rawValue, resolver: resolver)
            }
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: spec.key?.key ?? "")
        item.keyEquivalentModifierMask = spec.key?.modifiers.mask ?? []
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

    /// The identifier of View › Account ›.
    nonisolated package static let accountsIdentifier = NSUserInterfaceItemIdentifier("fabric.menu.accounts")

    /// The menu bar.
    package let menu = NSMenu(title: "")
    /// The Services submenu (`NSApp.servicesMenu`).
    package let servicesMenu: NSMenu
    /// Conversation › Tags ›, whose items W14.4 fills from the submenu's own `menuNeedsUpdate(_:)`.
    package let tagsMenu: NSMenu
    /// The menus by role.
    private var menus: [MenuRole: NSMenu] = [:]
    /// The subject and base title are fixed when the item is built. AppKit also validates menus on key events.
    private var gatedItems: [ObjectIdentifier: (subject: MenuBarItem, title: String)] = [:]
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
        bindings.observe(self) { [weak self] in self?.shortcutBindingsChanged() }
    }

    /// A menu item's projection of a command's primary key or an alias.
    private struct Assignment {
        /// The item kept alive by the menu.
        let item: NSMenuItem
        /// The declared command that supplies the current keys.
        let command: ShortcutCommand
        /// The position among the modifier bindings.
        let keyIndex: Int
        /// Whether the row exists only to carry its shortcut.
        let hidesWithoutKey: Bool
    }

    /// The menu items that follow the current assignments.
    private var assignments: [Assignment] = []
    /// Shortcut-only items and aliases are shown or hidden by binding changes, never by menu validation (A147).
    private var bindingItems: Set<ObjectIdentifier> = []

    /// Projects a command into an existing menu item and follows future changes.
    func project(_ item: NSMenuItem, command: ShortcutCommand, keyIndex: Int, hidesWithoutKey: Bool) {
        let assignment = Assignment(item: item, command: command, keyIndex: keyIndex, hidesWithoutKey: hidesWithoutKey)
        assignments.append(assignment)
        if hidesWithoutKey {
            bindingItems.insert(ObjectIdentifier(item))
        }
        update(assignment)
    }

    /// Refreshes keys without replacing the already installed menu.
    private func shortcutBindingsChanged() {
        for assignment in assignments {
            update(assignment)
        }
    }

    /// Updates one menu item to match its position among the current modifier bindings. The first key is the command's
    /// visible item; each further key is a hidden item that still answers its key, so the menu lists the command once
    /// (A147: React was listed six times and Fabric Help five).
    private func update(_ assignment: Assignment) {
        let keys = bindings.keys(for: assignment.command).filter { !$0.modifiers.isEmpty }
        let key = keys.dropFirst(assignment.keyIndex).first
        let item = assignment.item
        let characters = key?.key ?? ""
        let modifiers = key?.modifiers.mask ?? []
        if item.keyEquivalent != characters { item.keyEquivalent = characters }
        if item.keyEquivalentModifierMask != modifiers { item.keyEquivalentModifierMask = modifiers }
        if assignment.keyIndex > 0 {
            if !item.isHidden { item.isHidden = true }
            if item.allowsKeyEquivalentWhenHidden != (key != nil) { item.allowsKeyEquivalentWhenHidden = key != nil }
        } else if assignment.hidesWithoutKey, item.isHidden != (key == nil) {
            item.isHidden = key == nil
        }
    }

    /// Whether the relevant window can perform this shortcut from its menu.
    package func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let id = item.representedObject as? String, let window = NSApp.keyWindow?.shortcutTarget(for: id),
              !window.isComposing, !window.isUnderSheet else { return false }
        return window.shortcuts.canPerform(id)
    }

    /// Forwards a menu press through the same availability check as its key.
    @objc func performShortcut(_ item: NSMenuItem) {
        guard validateMenuItem(item), let id = item.representedObject as? String,
              let window = NSApp.keyWindow?.shortcutTarget(for: id) else { return }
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
        case .view, .conversation, .favourites, .help:
            built.delegate = self
            for item in built.items {
                let id = ObjectIdentifier(item)
                if !bindingItems.contains(id), let subject = subject(of: item) {
                    gatedItems[id] = (subject, item.title)
                }
            }
        case .application, .file, .edit, .find, .format, .window, .other:
            break
        }
        if role != .other, menus[role] == nil {
            menus[role] = built
        }
    }

    /// Identifies the window fact that controls this item, if any.
    private func subject(of item: NSMenuItem) -> MenuBarItem? {
        if item.identifier == Self.tagsIdentifier { return .tags }
        guard let selector = item.action, let action = FabricMenuAction(selector: selector) else { return nil }
        if action == .showSpace, let slot = SpaceSlot(rawValue: item.tag) { return .space(slot) }
        if action == .goToPinned, let place = PinnedShortcut(rawValue: item.tag) { return .favourite(place) }
        return .action(action)
    }

    /// Shows, hides and titles the gated items from the facts as the menu opens; with no facts every item shows with its
    /// base title (and validation disables what nobody answers).
    package func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === tagsMenu {
            fillTags(menu)
            return
        }
        update(menu, appearance: facts?.menuAppearance())
    }

    /// Share the window's snapshot across the entire pass, including the Favourites submenu.
    private func update(_ menu: NSMenu, appearance: (@MainActor (MenuBarItem) -> MenuItemAppearance)?) {
        updates += 1
        let favourites = menus[.favourites]
        let items = menu.items
        for item in items {
            if item.identifier == Self.accountsIdentifier {
                item.submenu = facts?.menuBarAccounts()
                item.isHidden = item.submenu == nil
                continue
            }
            if let favourites, item.submenu === favourites {
                update(favourites, appearance: appearance)
                let hidden = favourites.items.allSatisfy { $0.isHidden || $0.isSeparatorItem }
                if item.isHidden != hidden { item.isHidden = hidden }
                continue
            }
            guard let gate = gatedItems[ObjectIdentifier(item)] else { continue }
            let title: String
            switch appearance?(gate.subject) ?? .shown {
            case .absent:
                if !item.isHidden { item.isHidden = true }
                continue
            case .shown:
                title = gate.title
            case .titled(let custom):
                title = custom
            }
            if item.isHidden { item.isHidden = false }
            if item.title != title { item.title = title }
        }
        hideStrandedSeparators(in: items)
    }

    /// Hides separators with no shown item between them and the previous shown separator, or at either end, so hiding
    /// a group of items leaves no doubled line.
    private func hideStrandedSeparators(in items: [NSMenuItem]) {
        var hasContent = false
        var pending: NSMenuItem?
        for item in items {
            if item.isSeparatorItem {
                if hasContent && pending == nil {
                    pending = item
                } else if !item.isHidden {
                    item.isHidden = true
                }
            } else if !item.isHidden {
                if let pending, pending.isHidden { pending.isHidden = false }
                pending = nil
                hasContent = true
            }
        }
        if let pending, !pending.isHidden { pending.isHidden = true }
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
    /// The rules for one menu validation. No snapshot lives past that pass.
    func menuAppearance() -> @MainActor (MenuBarItem) -> MenuItemAppearance
    /// The switchable accounts, where the tile would offer an account switch.
    func menuBarAccounts() -> NSMenu?
}

extension MenuBarFacts {
    /// How one item appears now.
    package func appearance(of item: MenuBarItem) -> MenuItemAppearance {
        menuAppearance()(item)
    }

    /// A menu host without account state has no account switch.
    package func menuBarAccounts() -> NSMenu? { nil }
}
