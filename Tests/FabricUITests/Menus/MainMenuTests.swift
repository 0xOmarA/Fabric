import AppKit
import FabricStrings
import FabricUI
import Testing

/// The menu bar (DESIGN.md 3.29, ES 1.8.8 as CR-W14-6 changes it, DESKTOP-04), enumerated: the menus, titles, keys and
/// order of 3.29's table, every Fabric item on a `FabricMenuActions` selector and a row of 1.5's feature trace,
/// shortcuts unique in overlapping scopes and never reserved, and the text system's actions where the app uses them,
/// and every item without a registered responder disabled rather than missing.
@MainActor
@Suite(.serialized)
struct MainMenuTests {
    /// Every item of a menu, depth first.
    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(items(of:)) ?? []) }
    }

    /// One expected item: its title and its key as 3.29 writes it (none when it has no key).
    struct Expected: Equatable, CustomStringConvertible {
        /// The title.
        let title: String
        /// The key, as `MenuKeyEquivalent.description` writes it.
        let key: String?

        /// The item as a line.
        var description: String {
            key.map { "\(title) \($0)" } ?? title
        }
    }

    /// An item `title` with `key` (modifiers then the character).
    static func item(_ title: String, _ key: MenuKeyEquivalent? = nil) -> Expected {
        Expected(title: title, key: key?.description)
    }

    /// 3.29's table, transcribed with keys as values: the menus in Messages' order, each with its items in order (separators
    /// and the Services, Spelling, Substitutions and Speech submenus' insides left out).
    static let table: [(menu: String, items: [Expected])] = [
        (
            "Fabric",
            [
                item("About Fabric"), item("Settings…", MenuKeyEquivalent(",", [.command])), item("Services"),
                item("Hide Fabric", MenuKeyEquivalent("h", [.command])), item("Hide Others", MenuKeyEquivalent("h", [.command, .option])),
                item("Show All"), item("Quit Fabric", MenuKeyEquivalent("q", [.command])),
            ]
        ),
        (
            "File",
            [
                item("New Message", MenuKeyEquivalent("n", [.command])), item("New Group or Room…"),
                item("Create Space…"), item("Browse Public Rooms…", MenuKeyEquivalent("j", [.command])),
                item("Open Link…", MenuKeyEquivalent("o", [.command])), item("Close Window", MenuKeyEquivalent("w", [.command])),
            ]
        ),
        (
            "Edit",
            [
                item("Undo", MenuKeyEquivalent("z", [.command])), item("Redo", MenuKeyEquivalent("z", [.command, .shift])),
                item("Cut", MenuKeyEquivalent("x", [.command])), item("Copy", MenuKeyEquivalent("c", [.command])),
                item("Paste", MenuKeyEquivalent("v", [.command])),
                item("Paste and Match Style", MenuKeyEquivalent("v", [.command, .option, .shift])), item("Paste as Formatted Markdown"),
                item("Delete"), item("Select All", MenuKeyEquivalent("a", [.command])), item("Find"),
                item("Search", MenuKeyEquivalent("g", [.command])), item("Find in Conversation", MenuKeyEquivalent("f", [.command])),
                item("Find Next", MenuKeyEquivalent("g", [.command])), item("Find Previous", MenuKeyEquivalent("g", [.command, .shift])),
                item("Use Selection for Find"), item("Spelling and Grammar"), item("Substitutions"), item("Speech"),
                item("Emoji & Symbols", MenuKeyEquivalent(" ", [.command, .control])),
            ]
        ),
        (
            "View",
            [
                item("Show Sidebar", MenuKeyEquivalent("s", [.command, .control])), item("Show Details", MenuKeyEquivalent("i", [.command, .option])),
                item("Messages", MenuKeyEquivalent("1", [.command, .control])),
            ] + (1...5).map { item("Space \($0)", MenuKeyEquivalent(String($0 + 1), [.command, .control])) } + [
                item("Unread", MenuKeyEquivalent("7", [.command, .control])), item("People", MenuKeyEquivalent("8", [.command, .control])),
                item("Mentions", MenuKeyEquivalent("9", [.command, .control])), item("Threads"),
                item("Show Joins and Leaves"), item("Bigger", MenuKeyEquivalent("+", [.command])), item("Smaller", MenuKeyEquivalent("-", [.command])),
                item("Actual Size", MenuKeyEquivalent("0", [.command])), item("Enter Full Screen", MenuKeyEquivalent("f", [.command, .control])),
            ]
        ),
        (
            "Conversation",
            [
                item("Reply…", MenuKeyEquivalent("r", [.command])), item("Reply in Thread…", MenuKeyEquivalent("r", [.command, .shift])),
                item("Tapback…", MenuKeyEquivalent("t", [.command])), item("Edit Last Message", MenuKeyEquivalent("e", [.command])),
                item("Mark as Read", MenuKeyEquivalent("u", [.command, .shift])), item("Hide Alerts", MenuKeyEquivalent("m", [.command, .option])),
                item("Pin"), item("Move to Low Priority"), item("Tags"), item("Copy Link to Conversation"), item("Start Video Call"),
                item("Start Voice Call"), item("Share My Screen…"), item("Next Conversation", MenuKeyEquivalent("\t", [.control])),
                item("Previous Conversation", MenuKeyEquivalent("\t", [.control, .shift])),
                item("Next Unread", MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.option, .shift])),
                item("Previous Unread", MenuKeyEquivalent(MenuKeyEquivalent.upArrow, [.option, .shift])),
            ] + (1...9).map { item("Go to Pinned \($0)", MenuKeyEquivalent(String($0), [.command])) } + [
                item("First Unpinned"),
                item("Jump to Latest", MenuKeyEquivalent(MenuKeyEquivalent.downArrow, [.command])),
                item("Jump to First Unread", MenuKeyEquivalent(MenuKeyEquivalent.pageUp, [.shift])),
                item("Jump to Date…", MenuKeyEquivalent("t", [.command, .shift])), item("Back", MenuKeyEquivalent("[", [.command])),
                item("Forward", MenuKeyEquivalent("]", [.command])), item("Verify…"), item("Leave Conversation…"), item("Forget Conversation…"),
                item("Remove from List…"),
            ]
        ),
        (
            "Format",
            [
                item("Bold", MenuKeyEquivalent("b", [.command])), item("Italic", MenuKeyEquivalent("i", [.command])),
                item("Underline", MenuKeyEquivalent("u", [.command])), item("Strikethrough", MenuKeyEquivalent("x", [.command, .shift])),
                item("Add Link…", MenuKeyEquivalent("u", [.command, .shift])), item("Inline Code", MenuKeyEquivalent("c", [.command, .shift])),
                item("Quote", MenuKeyEquivalent("9", [.command, .shift])), item("Bulleted List", MenuKeyEquivalent("8", [.command, .shift])),
                item("Numbered List", MenuKeyEquivalent("7", [.command, .shift])), item("Code Block", MenuKeyEquivalent("c", [.command, .option, .shift])),
            ]
        ),
        (
            "Window",
            [
                item("Minimize", MenuKeyEquivalent("m", [.command])), item("Zoom"), item("Fabric"),
                item("Call Window"), item("Answer Call"),
                item("Decline Call"), item("Bring All to Front"),
            ]
        ),
        (
            "Help",
            [item("Fabric Help", MenuKeyEquivalent("/", [.command])), item("Export Logs…"),
             item("Report a Problem…"), item("Contact Server Support…")]
        ),
    ]

    /// The items of one menu as the test compares them: no separators, and only Find's submenu opened.
    static func compared(_ menu: NSMenu) -> [Expected] {
        let registered = Set(ShortcutRegistry.registered.map(\.id))
        var seenCommands = Set<String>()
        return menu.items.filter { item in
            guard !item.isSeparatorItem else { return false }
            guard let id = item.representedObject as? String else { return true }
            return !registered.contains(id) && seenCommands.insert(id).inserted
        }.flatMap { item -> [Expected] in
            let own = Expected(title: item.title, key: MenuKeyEquivalent(of: item)?.description)
            guard let submenu = item.submenu, item.title == "Find" else {
                return [own]
            }
            return [own] + compared(submenu)
        }
    }

    /// The menus, their titles, keys and order are 3.29's table; every Fabric item sends a `FabricMenuActions` selector,
    /// each selector and tag belongs to one command, including its aliases, and each item names a feature trace row,
    /// and with no responder registered every Fabric item is disabled, not missing (CR-W14-6).
    @Test func mainMenuFollowsTheSpecTable() throws {
        // Arrange
        let bar = MainMenuBuilder.build()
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
        #expect(Set(actions) == Set(FabricMenuAction.allCases).subtracting([.toggleUserTag, .newTag, .toggleShowTimes]))
        #expect(competingCommands.isEmpty, "\(competingCommands)")
        #expect(untraced == [])
        #expect(enabledStubs.map(\.title) == [])
        #expect(bar.menu(.conversation)?.delegate === bar)
        #expect(bar.helpMenu?.delegate === bar)
    }

    /// Every trace of `menus`, depth first.
    static func traces(of menus: [MenuSpec]) -> [MenuTrace] {
        menus.flatMap { menu in
            menu.entries.flatMap { entry -> [MenuTrace] in
                switch entry {
                case .item(let item): [item.trace]
                case .submenu(let inner): traces(of: [inner])
                case .services, .tags, .separator: []
                }
            }
        }
    }

    /// Only disjoint contexts share a key: Add Link and Mark Read, and account search and stepping search results.
    /// The system's own shortcuts keep their usual selectors.
    @Test func keyEquivalentsAreUniqueAndNeverReserved() {
        // Arrange
        let items = Self.items(of: MainMenuBuilder.build().menu)

        // Act
        let shortcuts = items.compactMap { item in MenuKeyEquivalent(of: item).map { (shortcut: $0, action: item.action.map(NSStringFromSelector)) } }
        let grouped = Dictionary(grouping: shortcuts, by: \.shortcut)
        let agreedSearchActions = [NSStringFromSelector(FabricMenuAction.searchConversations.selector), "performTextFinderAction:"].sorted()
        let duplicates = grouped.filter { key, bindings in
            if key == MenuKeyEquivalent("g", [.command]), bindings.compactMap(\.action).sorted() == agreedSearchActions {
                return SearchCallFileShortcuts.search.scope.overlaps(SearchCallFileShortcuts.findNext.scope)
            }
            return bindings.count > 1 && key != ReservedShortcuts.sharedWithTheMessageBox
        }.keys.map(\.description).sorted()
        let shared = (grouped[ReservedShortcuts.sharedWithTheMessageBox] ?? []).compactMap(\.action).sorted()
        let misused = ReservedShortcuts.all.flatMap { entry in
            (grouped[entry.shortcut] ?? []).filter { $0.action != entry.allowedAction }.map { "\(entry.shortcut) → \($0.action ?? "none")" }
        }

        // Assert
        #expect(duplicates == [])
        #expect(shared == [NSStringFromSelector(FabricMenuAction.insertComposerLink.selector), NSStringFromSelector(FabricMenuAction.toggleRead.selector)].sorted())
        #expect(misused == [])
        #expect(shortcuts.count > 60)
    }

    /// Find result stepping and undo keep their text-system selectors and tags. The composer owns its format toggles.
    /// Conversation search and Edit Last Message use their Fabric actions.
    @Test func textSystemShortcutsKeepTheirStandardActionsExceptSearchAndEdit() {
        // Arrange
        let items = Self.items(of: MainMenuBuilder.build().menu)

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
        let bar = MainMenuBuilder.build()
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

    /// With no window facts every gated item shows with its base title; a fact that hides an item hides it and the
    /// separators it would leave doubled, and a fact's title replaces the base title until the fact goes.
    @Test func menuNeedsUpdateShowsHidesAndRetitlesFromTheFacts() throws {
        // Arrange
        let bar = MainMenuBuilder.build()
        let conversation = try #require(bar.menu(.conversation))
        let facts = FixedFacts()
        let pin = try #require(conversation.items.first { $0.action == FabricMenuAction.togglePin.selector })
        let tags = try #require(conversation.items.first { $0.identifier == FabricMenuBar.tagsIdentifier })
        let unbound = Set(ShortcutRegistry.registered.filter {
            $0.resolvedMenu == .conversation && !$0.defaultKeys.contains { !$0.modifiers.isEmpty }
        }.map(\.id))

        // Act
        bar.menuNeedsUpdate(conversation)
        let withoutFacts = conversation.items.filter(\.isHidden).compactMap { $0.representedObject as? String }
        bar.facts = facts
        facts.answers = [.action(.togglePin): .titled("Unpin"), .tags: .absent]
        bar.menuNeedsUpdate(conversation)
        let pinTitle = pin.title
        let tagsHidden = tags.isHidden
        facts.answers = [:]
        bar.menuNeedsUpdate(conversation)

        // Assert
        #expect(Set(withoutFacts) == unbound)
        #expect(pinTitle == "Unpin")
        #expect(tagsHidden)
        #expect(pin.title == "Pin")
        #expect(tags.isHidden == false)
    }

    /// Hiding every item between two separators hides one of the separators, so no doubled line shows.
    @Test func hidingAGroupLeavesNoDoubledSeparator() throws {
        // Arrange
        let bar = MainMenuBuilder.build()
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
