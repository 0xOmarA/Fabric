import AppKit
import FabricStrings
import FabricUI
import Testing

/// The main menu (ES 1.8.8, DESKTOP-04), enumerated: shortcuts unique and never reserved, the text system's standard
/// shortcuts on their standard actions, every action reachable, every Fabric command present once.
@MainActor
@Suite(.serialized)
struct MainMenuTests {
    /// Every item of a menu, depth first.
    static func items(of menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item in [item] + (item.submenu.map(items(of:)) ?? []) }
    }

    /// Records commands; every command applies.
    @MainActor
    final class AllCommands: MenuCommandHandling {
        /// Commands performed.
        private(set) var performed: [MenuCommand] = []

        /// Every command applies.
        func canPerform(_ command: MenuCommand) -> Bool {
            true
        }

        /// Records the command.
        func perform(_ command: MenuCommand) {
            performed.append(command)
        }
    }

    /// Every Fabric command of ES 1.8.8.
    nonisolated static let commands: [MenuCommand] = [
        .settings, .newMessage, .newRoom, .joinRoom, .searchAllRooms, .toggleSidebar, .toggleInspector, .threads, .members, .bigger, .smaller,
        .actualSize, .quickSwitcher, .back, .forward, .previousRoom, .nextRoom, .previousUnread, .nextUnread, .jumpToLatest, .jumpToFirstUnread,
        .reply, .replyInThread, .react, .markAsRead, .roomInfo, .startVoiceCall, .startVideoCall, .leaveRoom, .showMainWindow, .showCallWindow,
        .help, .exportLogs, .reportProblem,
    ] + SpaceSlot.allCases.map(MenuCommand.space)

    /// No two items share a key equivalent, and no item uses a reserved shortcut except the one system action it
    /// stands for.
    @Test func keyEquivalentsAreUniqueAndNeverReserved() {
        // Arrange
        let items = Self.items(of: MainMenuBuilder.build().menu)

        // Act
        let shortcuts = items.compactMap { item in MenuKeyEquivalent(of: item).map { (shortcut: $0, action: item.action.map(NSStringFromSelector)) } }
        let grouped = Dictionary(grouping: shortcuts, by: \.shortcut)
        let duplicates = grouped.filter { $0.value.count > 1 }.keys.map(\.description).sorted()
        let misused = ReservedShortcuts.all.flatMap { entry in
            (grouped[entry.shortcut] ?? []).filter { $0.action != entry.allowedAction }.map { "\(entry.shortcut) → \($0.action ?? "none")" }
        }

        // Assert
        #expect(duplicates == [])
        #expect(misused == [])
        #expect(shortcuts.count > 40)
    }

    /// ⌘B, ⌘I, ⌘U, ⌘E, ⌘F, ⌘G and ⌘Z are bound to the text system's standard actions with the standard tags.
    @Test func textSystemShortcutsKeepTheirStandardActions() {
        // Arrange
        let items = Self.items(of: MainMenuBuilder.build().menu)

        // Act
        let wrong = ReservedShortcuts.textSystem.compactMap { binding -> String? in
            let bound = items.filter { MenuKeyEquivalent(of: $0) == binding.shortcut }
            guard bound.count == 1, let item = bound.first, item.action.map(NSStringFromSelector) == binding.action, item.tag == binding.tag else {
                return binding.shortcut.description
            }
            return nil
        }

        // Assert
        #expect(wrong == [])
    }

    /// With the composer focused in a window whose delegate is the command responder, every item's action is handled by
    /// its target, the composer, the window, the window's delegate or the application, the places AppKit searches.
    @Test func everyActionIsReachable() {
        // Arrange
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let composer = ComposerHarness()
        window.contentView = composer.view
        window.makeFirstResponder(composer.view)
        let handler = AllCommands()
        let commands = MenuCommandResponder(handler: handler)
        window.delegate = commands
        let items = Self.items(of: MainMenuBuilder.build().menu)

        // Act
        let unreachable = items.compactMap { item -> String? in
            guard let action = item.action, item.submenu == nil else {
                return nil
            }
            if let target = item.target as? NSObject {
                return target.responds(to: action) ? nil : item.title
            }
            let searched: [NSObject] = [composer.view, window, commands, NSApp]
            return searched.contains { $0.responds(to: action) } ? nil : item.title
        }

        // Assert
        #expect(unreachable == [])
    }

    /// Every Fabric command is in the menu exactly once, performs through the command responder, and every title is
    /// localised text.
    @Test func everyCommandIsPresentOnceAndPerforms() {
        // Arrange
        let items = Self.items(of: MainMenuBuilder.build().menu)
        let handler = AllCommands()
        let responder = MenuCommandResponder(handler: handler)

        // Act
        let carried = items.compactMap(MenuCommandResponder.command(of:))
        items.filter { MenuCommandResponder.command(of: $0) != nil }.forEach { responder.performFabricCommand($0) }
        let untitled = items.filter { !$0.isSeparatorItem && $0.title.isEmpty }.count

        // Assert
        #expect(carried.count == Self.commands.count)
        #expect(Set(carried) == Set(Self.commands))
        #expect(handler.performed == carried)
        #expect(untitled == 0)
    }
}
