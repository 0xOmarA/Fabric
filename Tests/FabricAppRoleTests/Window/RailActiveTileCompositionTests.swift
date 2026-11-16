import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The rail's active tile in the production window (DESIGN.md 3.5.1, C31; the owner's report of 2026-11-16 19:10: Home
/// clicked from DMs or Mentions kept its inactive look, and Mentions chosen only turned its glyph bolder). Home, DMs,
/// Mentions and two spaces are chosen in every order of two, by a click on the tile, by the tile's keyboard press and by
/// the View menu's item, and a chosen space is clicked again to go back to Home; and the owner's order, a space, then
/// DMs or Mentions, then Home. After each step exactly one tile draws
/// the chosen look (read from what its layers paint), and it is the tile of what the window shows: the list's view, or
/// in the Home view the chosen space; and what shows is what was chosen (Home, from any view, shows the whole account).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RailActiveTileCompositionTests {
    /// What a step chooses.
    enum Choice: String, CaseIterable, CustomStringConvertible {
        case home, dms, mentions, work, play

        var description: String { rawValue }
    }

    /// How a step chooses it.
    enum Route: String, CaseIterable, CustomStringConvertible {
        case click, keyboard, menu

        var description: String { rawValue }
    }

    /// Every ordered pair of different choices, as one walk: each choice follows each other one once.
    static let walk: [Choice] = {
        var order: [Choice] = [.home]
        var used: Set<String> = []
        func visit(_ from: Choice) {
            for next in Choice.allCases where next != from && !used.contains("\(from)>\(next)") {
                used.insert("\(from)>\(next)")
                visit(next)
                order.insert(next, at: 1)
            }
        }
        visit(.home)
        return order
    }()

    @Test(arguments: Route.allCases)
    func exactlyTheShownTileIsActiveAfterEveryChoice(_ route: Route) async throws {
        // Arrange
        let open = try await Self.launch()
        let window = open.window
        var wrong: [String] = []
        var steps = 0

        // Act
        for (previous, choice) in zip([Choice.home] + Self.walk, Self.walk) where previous != choice || steps == 0 {
            try await Self.choose(choice, by: route, in: open)
            steps += 1
            let drawn = Self.drawnActive(in: open)
            let shown = Self.shown(in: open)
            if drawn != [shown] || shown != choice {
                wrong.append("\(previous) > \(choice) by \(route): shows \(shown), draws \(drawn)")
            }
        }
        for space in [Choice.work, .play] {
            try await Self.choose(space, by: route, in: open)
            try await Self.choose(space, by: .click, in: open)
            let drawn = Self.drawnActive(in: open)
            let shown = Self.shown(in: open)
            if drawn != [shown] || shown != .home {
                wrong.append("\(space) clicked again: shows \(shown), draws \(drawn)")
            }
        }
        for space in [Choice.work, .play] {
            for view in [Choice.dms, .mentions] {
                for choice in [space, view, .home] {
                    try await Self.choose(choice, by: route, in: open)
                    let drawn = Self.drawnActive(in: open)
                    let shown = Self.shown(in: open)
                    if drawn != [shown] || shown != choice {
                        wrong.append("\(space) > \(view) > \(choice) by \(route): shows \(shown), draws \(drawn)")
                    }
                }
            }
        }
        let homeTile = window.shell.rail.tabTiles[0]
        try await Self.choose(.dms, by: route, in: open)
        try await Self.choose(.home, by: route, in: open)
        let selectedValue = homeTile.accessibilityValue() as? Bool ?? (homeTile.accessibilityValue() as? NSNumber)?.boolValue
        await open.close()

        // Assert
        #expect(steps >= 20)
        #expect(wrong.isEmpty, "\(wrong)")
        #expect(selectedValue == true, "Home's VoiceOver value after DMs then Home: \(String(describing: homeTile.accessibilityValue()))")
    }

    // MARK: Support

    /// Two rooms, a space Work holding the first and a space Play holding the second.
    static func launch() async throws -> OpenWindow {
        let open = try await OpenWindow.launch(rooms: 2, messages: 1, space: "Work", spaceChildren: [0]) { scene, account in
            try await scene.join(
                [SceneRoom(room: try RoomId("!play:fabric.test"), name: "Play", children: [try RoomId("!room1:fabric.test")])], in: account.key)
        }
        await open.scene.settle { open.session.rail.displayed.count == 2 }
        return open
    }

    /// The tile of `choice`.
    static func tile(_ choice: Choice, in open: OpenWindow) throws -> RailTileButton {
        let rail = open.window.shell.rail
        switch choice {
        case .home: return rail.tabTiles[0]
        case .dms: return rail.tabTiles[1]
        case .mentions: return rail.tabTiles[2]
        case .work, .play:
            let space = try RoomId(choice == .work ? "!space:fabric.test" : "!play:fabric.test")
            return try #require(open.session.rail.tiles.first { $0.kind == .space(space) })
        }
    }

    /// Chooses `choice` by `route` and waits for the window to come to rest.
    static func choose(_ choice: Choice, by route: Route, in open: OpenWindow) async throws {
        let tile = try Self.tile(choice, in: open)
        switch route {
        case .click:
            _ = try await RailClickCompositionTests.click(tile, in: try #require(open.window.window), scene: open.scene)
        case .keyboard:
            let key =
                switch choice {
                case .home: "1"
                case .work: "2"
                case .play: "3"
                case .dms: "8"
                case .mentions: "9"
                }
            let window = try #require(open.window.window)
            let event = try #require(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [.command, .control], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: 0))
            // AppKit hands a key equivalent to the menu item that holds it, which sends its action up the key window's chain
            // to the window's router; a test window is never key, so the item is found by its key and its action handed to
            // the router as the chain hands it.
            let item = try #require(Self.item(holding: event, in: open.window.menuBar.menu), "⌃⌘\(key) is no menu item's key")
            let action = try #require(item.action.flatMap { FabricMenuAction(selector: $0) }, "⌃⌘\(key)'s item has no Fabric action")
            var delivery: FabricMenuDelivery?
            await open.scene.settled { delivery = open.window.router.perform(action, sender: item) }
            #expect(delivery == .delivered, "⌃⌘\(key): \(String(describing: delivery))")
        case .menu:
            let command: MenuCommand =
                switch choice {
                case .home: .home
                case .dms: .directMessages
                case .mentions: .mentions
                case .work: .space(.one)
                case .play: .space(.two)
                }
            await open.scene.settled { open.window.perform(command) }
        }
        await open.scene.settle { true }
    }

    /// The shown menu item whose key equivalent `event` is, anywhere in `menu` (whether it is enabled is the router's
    /// answer below: a test window is never key, so AppKit's validation finds no target).
    static func item(holding event: NSEvent, in menu: NSMenu) -> NSMenuItem? {
        menu.update()
        for entry in menu.items {
            if let submenu = entry.submenu, let found = Self.item(holding: event, in: submenu) {
                return found
            }
            if !entry.isHidden, entry.keyEquivalent == event.charactersIgnoringModifiers,
                entry.keyEquivalentModifierMask == event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            {
                return entry
            }
        }
        return nil
    }

    /// The tiles that draw the chosen look now.
    static func drawnActive(in open: OpenWindow) -> [Choice] {
        Choice.allCases.filter { (try? Self.tile($0, in: open))?.drawsChosen == true }
    }

    /// What the window shows: the list's view, or in the Home view a chosen space.
    static func shown(in open: OpenWindow) -> Choice {
        switch open.session.listView.tab {
        case .directMessages: return .dms
        case .mentions: return .mentions
        case .home:
            if case .space(let space) = open.session.listModel.filter {
                return space.rawValue == "!space:fabric.test" ? .work : .play
            }
            return .home
        }
    }
}
