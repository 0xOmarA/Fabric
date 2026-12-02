import AppKit
import FabricStrings
import FabricUI
import Testing

/// The menu bar (DESIGN.md 3.29, ES 1.8.8 as CR-W14-6 changes it, DESKTOP-04), enumerated: the menus, titles, keys and
/// order of 3.29's table, every Fabric item on a `FabricMenuActions` selector and a row of 1.5's feature trace,
/// shortcuts unique and never reserved, the text system's standard shortcuts on their standard actions except ⌘F and ⌘E,
/// and every item without a registered responder disabled rather than missing.
@MainActor
@Suite(.serialized)
struct MainMenuTests {
    /// Every item of a menu, depth first.
    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(items(of:)) ?? []) }
    }

    /// Stable menu order and names for the standard menu entries.
    static let table: [(menu: String, items: [String])] = [
        (
            "Fabric",
            [
                "About Fabric", "Check for Updates…", "Settings…", "Services",
                "Hide Fabric", "Hide Others",
                "Show All", "Quit Fabric",
            ]
        ),
        (
            "File",
            [
                "New Message", "New Group or Room…",
                "Create Space…", "Browse Public Rooms…",
                "Open Link…", "Close Window",
            ]
        ),
        (
            "Edit",
            [
                "Undo", "Redo",
                "Cut", "Copy",
                "Paste",
                "Paste and Match Style", "Paste as Formatted Markdown",
                "Delete", "Select All", "Find",
                "Search", "Find in Conversation",
                "Find Next", "Find Previous",
                "Use Selection for Find", "Spelling and Grammar", "Substitutions", "Speech",
                "Emoji & Symbols",
            ]
        ),
        (
            "View",
            [
                "Show Sidebar", "Show Details",
                "Messages",
            ] + (1...9).map { "Space \($0)" } + [
                "Unread", "People",
                "Activity", "All Unreads", "Threads",
                "Show Joins and Leaves", "Bigger", "Smaller",
                "Actual Size", "Enter Full Screen",
            ]
        ),
        (
            "Conversation",
            [
                "Reply…", "Reply in Thread…",
                "Tapback…", "Edit Last Message",
                "Mark as Read", "Hide Alerts",
                "Pin", "Move to Low Priority", "Tags", "Copy Link to Conversation", "Start Video Call",
                "Start Voice Call", "Share My Screen…", "Next Conversation",
                "Previous Conversation",
                "Next Unread",
                "Previous Unread",
                "Go to Favourite",
                "Jump to Latest",
                "Jump to First Unread",
                "Jump to Date…", "Back",
                "Forward", "Verify…", "Leave Conversation…", "Forget Conversation…",
                "Remove from List…",
            ]
        ),
        (
            "Format",
            [
                "Bold", "Italic",
                "Underline", "Strikethrough",
                "Add Link…", "Inline Code",
                "Quote", "Bulleted List",
                "Numbered List", "Code Block",
            ]
        ),
        (
            "Window",
            [
                "Minimize", "Zoom", "Fabric",
                "Call Window", "Answer Call",
                "Decline Call", "Bring All to Front",
            ]
        ),
        ("Help", ["Fabric Help", "Keyboard Shortcuts", "Export Logs…", "Report a Problem…", "Contact Server Support…"]),
    ]

    /// Standard menu titles, including the opened Find submenu.
    static func compared(_ menu: NSMenu) -> [String] {
        let scoped = Set(ShortcutRegistry.registered.map(\.id))
        var seen: Set<String> = []
        return menu.items.flatMap { item -> [String] in
            guard !item.isSeparatorItem, item.identifier != FabricMenuBar.accountsIdentifier else { return [] }
            if let id = item.representedObject as? String, scoped.contains(id) || !seen.insert(id).inserted {
                return []
            }
            guard let submenu = item.submenu, item.title == "Find" else { return [item.title] }
            return [item.title] + compared(submenu)
        }
    }

    /// The grouped favourite commands retain their key equivalents and occupy one parent item.
    @Test func favouriteShortcutsAreGrouped() throws {
        // Arrange
        let bindings = ShortcutBindings()
        let firstPinned = WindowShortcuts.pinned(try #require(PinnedShortcut(rawValue: 1)))
        let custom = MenuKeyEquivalent("j", [.command, .option, .control])
        let bar = MainMenuBuilder.build(bindings: bindings)
        let conversation = try #require(bar.menu(.conversation))

        // Act
        let holder = try #require(conversation.items.first { $0.title == "Go to Favourite" })
        let submenu = try #require(holder.submenu)
        let favourites = submenu.items.filter { $0.action == FabricMenuAction.goToPinned.selector }
        let after = submenu.items.first { $0.action == FabricMenuAction.goToFirstUnpinned.selector }
        let assigned = bindings.set([custom], for: firstPinned)

        // Assert
        #expect(favourites.count == PinnedShortcut.allCases.count)
        #expect(assigned == .available && favourites.first.flatMap { MenuKeyEquivalent(of: $0) } == custom)
        #expect(favourites.dropFirst().allSatisfy { MenuKeyEquivalent(of: $0) == nil })
        #expect(after.flatMap { MenuKeyEquivalent(of: $0) } == nil)
        #expect(!conversation.items.contains { $0.action == FabricMenuAction.goToPinned.selector })
    }

    /// The menus, their titles, keys and order are 3.29's table; every Fabric item sends a `FabricMenuActions` selector,
    /// each selector and tag belongs to one command, including its aliases, and each item names a feature trace row,
    /// and with no responder registered every Fabric item is disabled, not missing (CR-W14-6).
    @Test func mainMenuFollowsTheSpecTable() throws {
        // Arrange
        let bar = MainMenuBuilder.build(bindings: ShortcutBindings())
        let router = FabricMenuRouter()
        let traceRows = try SpecTables.table(under: "### 1.5").map { $0.first ?? "" }

        // Act
        let built = bar.menu.items.compactMap { item in item.submenu.map { (menu: $0.title, items: Self.compared($0)) } }
        let fabricItems = Self.items(of: bar.menu).filter { $0.action.flatMap(FabricMenuAction.init(selector:)) != nil }
        let actions = fabricItems.compactMap { $0.action.flatMap(FabricMenuAction.init(selector:)) }
        let helpCommand = WindowShortcuts.fabricHelp
        let helpKeys = Self.items(of: bar.menu).filter { $0.representedObject as? String == helpCommand.id }
            .compactMap { MenuKeyEquivalent(of: $0) }
        let slots = Dictionary(grouping: fabricItems) { item in
            "\(item.action.map(NSStringFromSelector) ?? "")#\(item.tag)"
        }
        let competingCommands = slots.filter { _, items in
            let ids = items.map { $0.representedObject as? String }
            return items.count > 1 && (ids.contains(nil) || Set(ids).count > 1)
        }.keys.sorted()
        let untraced = Self.traces(of: MenuLayout.menus).filter { trace in
            guard case .feature(let prefix) = trace else {
                return false
            }
            return !traceRows.contains { $0.hasPrefix(prefix) }
        }
        let projected = Self.items(of: bar.menu).compactMap { item in
            (item.representedObject as? String).map { (id: $0, key: MenuKeyEquivalent(of: item)) }
        }
        let byID = Dictionary(grouping: projected, by: \.id)
        let keyMismatches = ShortcutRegistry.commands.filter { command in
            byID[command.id, default: []].compactMap(\.key) != command.defaultKeys.filter { !$0.modifiers.isEmpty }
        }.map(\.id)
        let missingScopedItems = ShortcutRegistry.registered.filter { byID[$0.id] == nil }.map(\.id)
        let enabledStubs = fabricItems.filter { item in
            guard let action = item.action.flatMap(FabricMenuAction.init(selector:)), action.routing == .registered else {
                return false
            }
            return router.validateMenuItem(item) || router.responds(to: item.action)
        }

        // Assert
        #expect(built.map(\.menu) == Self.table.map(\.menu))
        #expect(helpKeys == helpCommand.defaultKeys)
        for (builtMenu, expected) in zip(built, Self.table) {
            #expect(builtMenu.items == expected.items, "the \(expected.menu) menu")
        }
        #expect(Set(actions) == Set(FabricMenuAction.allCases).subtracting([.toggleUserTag, .newTag, .toggleShowTimes, .showMentions]))
        #expect(competingCommands.isEmpty, "\(competingCommands)")
        #expect(untraced == [])
        #expect(keyMismatches.isEmpty)
        #expect(missingScopedItems.isEmpty)
        #expect(enabledStubs.map(\.title) == [])
        #expect(bar.menu(.conversation)?.delegate === bar)
        #expect(bar.helpMenu?.delegate === bar)
    }

    /// A147: a menu lists each command once, however many keys it has (React was listed six times and Fabric Help five);
    /// each further key stays answered by a hidden item that keeps its key equivalent, also after the menus open and
    /// show their items from the window's facts. Fails if a command shows twice in its menu, or a further key is lost.
    @Test func eachCommandIsListedOnceAndItsOtherKeysStillAnswer() {
        // Arrange
        let bar = MainMenuBuilder.build(bindings: ShortcutBindings())
        let further = ShortcutRegistry.commands.flatMap { command in
            command.defaultKeys.filter { !$0.modifiers.isEmpty }.dropFirst().map { (id: command.id, key: $0) }
        }

        // Act
        for menu in bar.menu.items.compactMap(\.submenu) {
            bar.menuNeedsUpdate(menu)
        }
        let items = Self.items(of: bar.menu)
        let shownIDs = items.filter { !$0.isHidden }.compactMap { $0.representedObject as? String }
        let repeated = Dictionary(grouping: shownIDs) { $0 }.filter { $0.value.count > 1 }.keys.sorted()
        let unanswered = further.filter { wanted in
            !items.contains { item in
                item.representedObject as? String == wanted.id && MenuKeyEquivalent(of: item) == wanted.key
                    && (!item.isHidden || item.allowsKeyEquivalentWhenHidden)
            }
        }.map { "\($0.id) \($0.key)" }

        // Assert
        #expect(repeated == [], "\(repeated)")
        #expect(!further.isEmpty)
        #expect(unanswered == [], "\(unanswered)")
    }

    /// No menu shows two items of one title: two commands named alike read as one listed twice, and only the key tells
    /// them apart (N28M-22: View showed "Threads" for the Threads view, ⇧⌘T, and again for the conversation's Threads tab,
    /// ⌃2, beside Messages Tab, Pins Tab and Files Tab). Fails if a menu's shown items repeat a title.
    @Test func noMenuShowsTwoItemsOfOneTitle() {
        // Arrange
        let bar = MainMenuBuilder.build(bindings: ShortcutBindings())

        // Act
        for menu in bar.menu.items.compactMap(\.submenu) {
            bar.menuNeedsUpdate(menu)
        }
        let menus = [bar.menu] + Self.items(of: bar.menu).compactMap(\.submenu)
        let repeated = menus.flatMap { menu -> [String] in
            let titles = menu.items.filter { !$0.isHidden && !$0.isSeparatorItem && !$0.title.isEmpty }.map(\.title)
            return Dictionary(grouping: titles) { $0 }.filter { $0.value.count > 1 }.keys.map { "\(menu.title) › \($0)" }
        }.sorted()

        // Assert
        #expect(repeated == [], "\(repeated)")
    }

    /// Every trace of `menus`, depth first.
    static func traces(of menus: [MenuSpec]) -> [MenuTrace] {
        menus.flatMap { menu in
            menu.entries.flatMap { entry -> [MenuTrace] in
                switch entry {
                case .item(let item): [item.trace]
                case .submenu(let inner): traces(of: [inner])
                case .services, .tags, .accounts, .separator: []
                }
            }
        }
    }

    /// Menu shortcuts are unique in overlapping scopes and macOS keeps its reserved actions.
    @Test func keyEquivalentsAreUniqueAndNeverReserved() {
        // Arrange
        let items = Self.items(of: MainMenuBuilder.build(bindings: ShortcutBindings()).menu)
        let registry = Dictionary(uniqueKeysWithValues: ShortcutRegistry.commands.map { ($0.id, $0) })

        // Act
        let shortcuts = items.compactMap { item in
            MenuKeyEquivalent(of: item).map {
                let scope = (item.representedObject as? String).flatMap { registry[$0]?.scope } ?? .window
                return (shortcut: $0, scope: scope, action: item.action.map(NSStringFromSelector))
            }
        }
        let grouped = Dictionary(grouping: shortcuts, by: \.shortcut)
        let duplicates = grouped.filter { _, matches in
            matches.enumerated().contains { index, match in
                matches.dropFirst(index + 1).contains { $0.scope.overlaps(match.scope) }
            }
        }.keys.map(\.description).sorted()
        let misused = ReservedShortcuts.all.flatMap { entry in
            (grouped[entry.shortcut] ?? []).filter { $0.action != entry.allowedAction }.map { "\(entry.shortcut) → \($0.action ?? "none")" }
        }

        // Assert
        #expect(duplicates.isEmpty)
        #expect(misused.isEmpty)
        #expect(!shortcuts.isEmpty)
    }

    /// ⌘G and ⌘Z are bound to the text system's standard actions with the standard tags, and ⌘B, ⌘I and ⌘U to the message
    /// box's own toggles of the same styles (the owner's report of 2026-11-18); ⌘F is Search and ⌘E Edit Last Message, the
    /// two exceptions of CR-W14-6.
    @Test func textSystemShortcutsKeepTheirStandardActionsExceptSearchAndEdit() {
        // Arrange
        let items = Self.items(of: MainMenuBuilder.build(bindings: ShortcutBindings()).menu)

        // Act
        let wrong = ReservedShortcuts.textSystem.compactMap { binding -> String? in
            let bound = items.filter {
                MenuKeyEquivalent(of: $0) == binding.shortcut && $0.representedObject as? String != SearchCallFileShortcuts.search.id
            }
            guard bound.count == 1, let item = bound.first, item.action.map(NSStringFromSelector) == binding.action, item.tag == binding.tag else {
                return binding.shortcut.description
            }
            return nil
        }
        let commandF = items.first { MenuKeyEquivalent(of: $0) == MenuKeyEquivalent("f", [.command]) }?.action
        let commandE = items.first { MenuKeyEquivalent(of: $0) == MenuKeyEquivalent("e", [.command]) }?.action

        // Assert
        #expect(wrong == [])
        #expect(commandF == FabricMenuAction.findInConversation.selector)
        #expect(commandE == FabricMenuAction.editLastMessage.selector)
    }

    /// A registered responder takes its actions whatever the window's focus, through the router, which validates by the
    /// responder's own answer; withdrawing it disables the items again, and a later registration takes over an action.
    @Test func registeredRespondersCarryTheirActionsAndOthersStayDisabled() throws {
        // Arrange
        let bar = MainMenuBuilder.build(bindings: ShortcutBindings())
        let router = FabricMenuRouter()
        let first = RecordingResponder(enabled: true)
        let second = RecordingResponder(enabled: false)
        let reply = try #require(Self.items(of: bar.menu).first { $0.action == FabricMenuAction.reply.selector })

        // Act
        let token = router.register(first, for: [.reply, .tapback])
        let enabledWithFirst = router.validateMenuItem(reply)
        router.perform(.reply, sender: reply)
        let secondToken = router.register(second, for: [.reply])
        let enabledWithSecond = router.validateMenuItem(reply)
        router.withdraw(secondToken)
        router.withdraw(token)
        let enabledAfterWithdrawal = router.validateMenuItem(reply)

        // Assert
        #expect(enabledWithFirst)
        #expect(first.performed == [.reply])
        #expect(enabledWithSecond == false)
        #expect(enabledAfterWithdrawal == false)
        #expect(router.responds(to: FabricMenuAction.reply.selector) == false)
    }

    /// With no window facts every gated item shows with its base title (only keyless shortcut items and the hidden items
    /// that carry a command's further keys stay hidden, A147); a fact that hides an item hides it and the separators it
    /// would leave doubled, and a fact's title replaces the base title until the fact goes.
    @Test func menuNeedsUpdateShowsHidesAndRetitlesFromTheFacts() throws {
        // Arrange
        let bindings = ShortcutBindings()
        let bar = MainMenuBuilder.build(bindings: bindings)
        let conversation = try #require(bar.menu(.conversation))
        let facts = FixedFacts()
        let pin = try #require(conversation.items.first { $0.action == FabricMenuAction.togglePin.selector })
        let tags = try #require(conversation.items.first { $0.identifier == FabricMenuBar.tagsIdentifier })

        // Act
        bar.menuNeedsUpdate(conversation)
        let withoutFacts = conversation.items.filter(\.isHidden)
        bar.facts = facts
        facts.answers = [.action(.togglePin): .titled("Unpin"), .tags: .absent]
        bar.menuNeedsUpdate(conversation)
        let pinTitle = pin.title
        let tagsHidden = tags.isHidden
        facts.answers = [:]
        bar.menuNeedsUpdate(conversation)

        // Assert
        #expect(withoutFacts.allSatisfy { item in
            guard let id = item.representedObject as? String else { return false }
            let keyless = ShortcutRegistry.registered.contains { $0.id == id } && bindings.keys(for: id).allSatisfy { $0.modifiers.isEmpty }
            let furtherKey = item.allowsKeyEquivalentWhenHidden && !item.keyEquivalent.isEmpty
            return keyless || furtherKey
        })
        #expect(pinTitle == "Unpin")
        #expect(tagsHidden)
        #expect(pin.title == "Pin")
        #expect(tags.isHidden == false)
    }

    /// Hiding every item between two separators hides one of the separators, so no doubled line shows.
    @Test func hidingAGroupLeavesNoDoubledSeparator() throws {
        // Arrange
        let bar = MainMenuBuilder.build(bindings: ShortcutBindings())
        let conversation = try #require(bar.menu(.conversation))
        let facts = FixedFacts()
        facts.answers = [.action(.startVideoCall): .absent, .action(.startVoiceCall): .absent, .action(.shareMyScreen): .absent]
        bar.facts = facts

        // Act
        bar.menuNeedsUpdate(conversation)
        let shown = conversation.items.filter { !$0.isHidden }
        let doubled = zip(shown, shown.dropFirst()).filter { $0.isSeparatorItem && $1.isSeparatorItem }.count

        // Assert
        #expect(doubled == 0)
        #expect(shown.first?.isSeparatorItem == false)
        #expect(shown.last?.isSeparatorItem == false)
        #expect(shown.contains { $0.action == FabricMenuAction.startVideoCall.selector } == false)
    }
}

/// A responder that records the actions it carries out and enables its items as told.
@MainActor
final class RecordingResponder: NSObject, FabricMenuActions, NSMenuItemValidation {
    /// What it was asked to do.
    private(set) var performed: [FabricMenuAction] = []
    /// Whether its items are enabled.
    let enabled: Bool

    /// A responder whose items are `enabled`.
    init(enabled: Bool) {
        self.enabled = enabled
    }

    /// Conversation › Reply….
    func reply(_ sender: Any?) {
        performed.append(.reply)
    }

    /// Conversation › Tapback….
    func tapback(_ sender: Any?) {
        performed.append(.tapback)
    }

    /// As told.
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        enabled
    }
}

/// Window facts that answer from a table; items it does not name show.
@MainActor
final class FixedFacts: MenuBarFacts {
    /// The answers.
    var answers: [MenuBarItem: MenuItemAppearance] = [:]

    /// The table's answer.
    func appearance(of item: MenuBarItem) -> MenuItemAppearance {
        answers[item] ?? .shown
    }
}
