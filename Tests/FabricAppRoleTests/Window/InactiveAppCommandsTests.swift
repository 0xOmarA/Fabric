import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricRuntime
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// Commands with no target of their own while Fabric is not the active application: macOS reports no key and no main
/// window then, so AppKit's search for a menu item's or an in-window button's target passes no window and ends at the
/// application's delegate. The delegate hands every Fabric command to the primary window's chain (`AppDelegate`), so
/// a press by Accessibility, Voice Control, Switch Control or a script does what a person's does with the app in front.
/// AppKit runs its own search, enabling and dispatch here, with the delegate as the application's for the length of
/// one press.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct InactiveAppCommandsTests {
    /// File › New Group or Room… opens its sheet.
    @Test func newGroupOrRoomOpensItsSheetWhileTheAppIsNotActive() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let app = InactiveApp(open)
        let item = try #require(app.item(.newGroupOrRoom))

        // Act
        let pressed = app.press(item)
        await open.commandsSettled()
        let form = open.window.form?.kind
        await open.close()

        // Assert
        #expect(pressed)
        guard case .createRoom = form else {
            Issue.record("the create-room sheet is not shown: \(String(describing: form))")
            return
        }
    }

    /// The list header's New Message button, which sends its command with no target, opens the New Message pane over
    /// the conversation card.
    @Test func listNewMessageButtonOpensItsPaneWhileTheAppIsNotActive() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let app = InactiveApp(open)
        let button = open.session.list.header.newMessage

        // Act
        app.withDelegate { button.performClick(nil) }
        await open.commandsSettled()
        let pane = open.window.newMessage?.pane
        let overCard = pane.map { open.window.conversationCard.slots.controller(in: .overlay) === $0 } ?? false
        await open.close()

        // Assert
        #expect(open.window.window?.contentView.map { button.isDescendant(of: $0) } == true)
        #expect(pane != nil)
        #expect(overCard)
    }

    /// View › Show Details opens the shown conversation's details.
    @Test func showDetailsOpensTheDetailsWhileTheAppIsNotActive() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        try await open.show(open.rooms[0])
        await open.scene.settle { open.window.headerFacts != nil }
        let app = InactiveApp(open)
        let item = try #require(app.item(.toggleDetails))

        // Act
        let pressed = app.press(item)
        await open.commandsSettled()
        let form = open.window.details.form
        await open.close()

        // Assert
        #expect(pressed)
        #expect(form == .sheet)
    }

    /// Conversation › Mark as Read records the mark of the shown room, which the owner publishes as the receipt.
    @Test func markAsReadRecordsTheMarkWhileTheAppIsNotActive() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, messages: 1)
        try await bench.open.show(bench.open.rooms[0])
        let app = InactiveApp(bench.open)
        let item = try #require(app.item(.toggleRead))
        let before = try await bench.commandKinds()

        // Act
        let pressed = app.press(item)
        _ = await bench.scene.rest()
        let kinds = try await bench.commandKinds()
        let marks = try await bench.commands(of: MarkRoomReadCommand.self)
        await bench.close()

        // Assert
        #expect(pressed)
        #expect(kinds == before + [MarkRoomReadCommand.kind.rawValue])
        #expect(marks.map(\.room) == [bench.open.rooms[0]])
    }

    /// The Dock menu's New Message, one of the two ways a person reaches a command of an app that is not active, runs the
    /// window's command through its item's own target, never AppKit's search, so it opens the New Message pane whatever
    /// the delegate answers. (The other way, a notification's action, never reaches AppKit's search either: its response
    /// becomes a command or an activation destination, `NotificationResponseRouter`.)
    @Test func dockMenusNewMessageOpensItsPaneWhileTheAppIsNotActive() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let app = InactiveApp(open)
        await open.scene.settle { app.delegate.applicationDockMenu(NSApplication.shared)?.items.contains { $0.title == L10n.menuNewMessage() } == true }
        let menu = try #require(app.delegate.applicationDockMenu(NSApplication.shared))
        let item = try #require(menu.items.first { $0.title == L10n.menuNewMessage() })

        // Act
        let pressed = app.press(MenuPlace(menu: menu, item: item))
        await open.commandsSettled()
        let pane = open.window.newMessage?.pane
        let overCard = pane.map { open.window.conversationCard.slots.controller(in: .overlay) === $0 } ?? false
        await open.close()

        // Assert
        #expect(item.target != nil)
        #expect(pressed)
        #expect(pane != nil)
        #expect(overCard)
    }

    /// While Fabric is active, and with no primary window (closed, or in the Dock), the delegate answers no window
    /// command, so AppKit's search finds what it found before: here, with no window key or main, nothing, and the item
    /// stays disabled.
    @Test func activeAppOrNoPrimaryWindowLeavesTheSearchAsItWas() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let active = InactiveApp(open)
        active.delegate.isActive = { true }
        let windowless = InactiveApp(open)
        windowless.delegate.primaryWindow = { nil }
        let item = try #require(active.item(.newGroupOrRoom))

        // Act
        let pressedActive = active.press(item)
        let pressedWindowless = windowless.press(item)
        await open.commandsSettled()
        let form = open.window.form
        let answered = [active, windowless].map { $0.delegate.responds(to: FabricMenuAction.newGroupOrRoom.selector) }
        await open.close()

        // Assert
        #expect(pressedActive == false)
        #expect(pressedWindowless == false)
        #expect(form == nil)
        #expect(answered == [false, false])
    }
}

/// The app delegate of an open window with Fabric not active and the window as its primary window (the scene's window
/// never reaches the screen, so the delegate is told which it is).
@MainActor
struct InactiveApp {
    /// The delegate.
    let delegate: AppDelegate
    /// The window's menu bar.
    let bar: NSMenu

    /// The delegate of `open`'s composition.
    init(_ open: OpenWindow) {
        delegate = AppDelegate(composition: open.composition, events: AppEvents())
        delegate.isActive = { false }
        let window = open.window.window
        delegate.primaryWindow = { window }
        bar = open.window.menuBar.menu
    }

    /// The bar's item of `action` and the menu it is in.
    func item(_ action: FabricMenuAction) -> MenuPlace? {
        Self.place(of: action, in: bar)
    }

    /// Where `action`'s item is in `menu` and its submenus.
    private static func place(of action: FabricMenuAction, in menu: NSMenu) -> MenuPlace? {
        for item in menu.items {
            if item.action == action.selector {
                return MenuPlace(menu: menu, item: item)
            }
            if let found = item.submenu.flatMap({ place(of: action, in: $0) }) {
                return found
            }
        }
        return nil
    }

    /// Runs `body` with the delegate as the application's, restoring the one before at once.
    func withDelegate<Result>(_ body: () -> Result) -> Result {
        let application = NSApplication.shared
        let previous = application.delegate
        application.delegate = delegate
        defer { application.delegate = previous }
        return body()
    }

    /// Presses `item` as the menu bar does: AppKit enables its menu's items, and sends the action of an enabled one;
    /// whether it was sent.
    func press(_ place: MenuPlace) -> Bool {
        withDelegate {
            place.menu.update()
            guard place.item.isEnabled, let action = place.item.action else {
                return false
            }
            return NSApplication.shared.sendAction(action, to: place.item.target, from: place.item)
        }
    }
}

/// A menu item and the menu that holds it.
@MainActor
struct MenuPlace {
    /// The menu.
    let menu: NSMenu
    /// The item.
    let item: NSMenuItem
}
