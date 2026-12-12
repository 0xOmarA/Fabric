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
/// Mentions and two spaces are chosen in every order of two, by a click on the tile and by the View menu's item, and a
/// chosen space is clicked again to go back to Home; and the owner's order, a space, then
/// DMs or Mentions, then Home. After each step the tiles that draw the chosen look (read from what their layers paint)
/// are those of what the window shows: the list's view, and in the Home view the chosen space with Home, as Slack keeps
/// Home lit in every workspace; and what shows is what was chosen (Home, from any view, shows the whole account).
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
        case click, menu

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
            if drawn != Self.lit(shown) || shown != choice {
                wrong.append("\(previous) > \(choice) by \(route): shows \(shown), draws \(drawn)")
            }
        }
        for space in [Choice.work, .play] {
            try await Self.choose(space, by: route, in: open)
            try await Self.choose(space, by: .click, in: open)
            let drawn = Self.drawnActive(in: open)
            let shown = Self.shown(in: open)
            if drawn != Self.lit(shown) || shown != .home {
                wrong.append("\(space) clicked again: shows \(shown), draws \(drawn)")
            }
        }
        for space in [Choice.work, .play] {
            for view in [Choice.dms, .mentions] {
                for choice in [space, view, .home] {
                    try await Self.choose(choice, by: route, in: open)
                    let drawn = Self.drawnActive(in: open)
                    let shown = Self.shown(in: open)
                    if drawn != Self.lit(shown) || shown != choice {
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

    @Test func thePreparedRailListsDrawInTheClickTurn() async throws {
        let open = try await Self.launch()
        await open.scene.settle { !open.session.list.displayed.isEmpty }
        _ = await open.scene.rest()
        await open.session.listModel.prepareFilter(.people)
        _ = await open.scene.rest()

        open.window.perform(.directMessages)
        let directScope = open.session.list.scope
        open.window.perform(.home)
        let homeScope = open.session.list.scope
        await open.close()

        #expect(directScope == .directMessages)
        #expect(homeScope == .account)
    }

    /// The old DM must never take Home's width while we wait for a local read of the previous channel.
    @Test(arguments: [Route.click, .menu])
    func homeRestoresItsConversationAlongWithItsSidebar(route: Route) async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 10) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"@alice:fabric.test":["!room1:fabric.test"]}"#, in: account.key)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.directMessages)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] && open.window.timeline.model?.room == open.rooms[1] }
        _ = await open.scene.rest()
        open.session.prepareNearbyConversations()
        _ = await open.scene.rest()

        switch route {
        case .click: open.session.chooseView(.home)
        case .menu: open.window.perform(.home)
        }
        let scope = open.session.list.scope
        let conversation = open.window.timeline.model?.room
        let editor = open.window.pane.composer?.model.room
        let hasRows = !open.window.timeline.displayed.isEmpty
        await open.close()

        #expect(scope == .account)
        #expect(conversation == open.rooms[0])
        #expect(editor == open.rooms[0])
        #expect(hasRows)
    }

    @Test func footerFollowsTheActualSidebarSurfaceWhenSwitchingTabsAndAppearance() async throws {
        let open = try await Self.launch()
        let window = try #require(open.window.window)
        let footer = open.window.windowHealth.footer
        window.appearance = NSAppearance(named: .darkAqua)
        #expect(footer.palette == .listPane)
        try await Self.choose(.dms, by: .menu, in: open)
        #expect(footer.palette == .listPane)
        window.appearance = NSAppearance(named: .aqua)
        #expect(footer.palette == .mentions)
        window.appearance = NSAppearance(named: .darkAqua)
        #expect(footer.palette == .listPane)
        window.appearance = NSAppearance(named: .aqua)
        #expect(footer.palette == .mentions)
        try await Self.choose(.home, by: .menu, in: open)
        #expect(footer.palette == .listPane)
        await open.close()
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

    /// Chooses `choice` by `route` and waits until the window shows its rows (the rail follows them in the same turn).
    static func choose(_ choice: Choice, by route: Route, in open: OpenWindow) async throws {
        let tile = try Self.tile(choice, in: open)
        switch route {
        case .click:
            _ = try await RailClickCompositionTests.click(tile, in: try #require(open.window.window), scene: open.scene)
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
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) }
    }

    /// The tiles that draw the chosen look now.
    static func drawnActive(in open: OpenWindow) -> [Choice] {
        Choice.allCases.filter { (try? Self.tile($0, in: open))?.drawsChosen == true }
    }

    /// The tiles lit while the window shows `shown`: its own, and Home with a space.
    static func lit(_ shown: Choice) -> [Choice] {
        shown == .work || shown == .play ? [.home, shown] : [shown]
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
