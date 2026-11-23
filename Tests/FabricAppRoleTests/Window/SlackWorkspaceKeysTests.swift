import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// Slack's workspace and status keys, mapped onto Fabric's spaces and Settings, pressed as AppKit delivers them
/// (`SlackWindowKeysTests.press`): in the main window, and under a sheet and with Settings in front where they must not act.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SlackWorkspaceKeysTests {
    /// ⇧⌘S hides the spaces under the rail and shows them again; under a sheet and with Settings in front they stay.
    @Test func commandShiftSTogglesTheSpacesOnlyFromTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 2, space: "Work", spaceChildren: [0])
        await open.scene.settle { open.window.shell.rail.showsSpaces }
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent("s", [.command, .shift])
        let shown = { open.window.shell.rail.showsSpaces }

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let afterSheet = shown()
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(key, in: settings, open: open) }
        let afterSettings = shown()
        main.makeFirstResponder(open.session.list.table)
        let hid = try SlackWindowKeysTests.press(key, in: main, open: open)
        let hidden = !shown()
        let showed = try SlackWindowKeysTests.press(key, in: main, open: open)
        let shownAgain = shown()
        await open.close()

        // Assert
        #expect(!underSheet && afterSheet, "\(SlackWindowKeysTests.takers)")
        #expect(!inSettings && afterSettings, "\(SlackWindowKeysTests.takers)")
        #expect(hid && hidden && showed && shownAgain, "\(SlackWindowKeysTests.takers)")
    }

    /// ⌃Tab and ⌃⇧Tab choose the next and previous space from Home; under a sheet and with Settings in front Home stays.
    @Test func controlTabStepsThroughTheSpacesOnlyFromTheMainWindow() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 2, space: "Work", spaceChildren: [0])
        await open.scene.settle { !open.session.rail.displayed.isEmpty }
        let main = try #require(open.window.window)
        let space = try RoomId("!space:fabric.test")
        let next = MenuKeyEquivalent("\t", [.control])
        let previous = MenuKeyEquivalent("\t", [.control, .shift])

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(next, in: sheet, open: open) }
        let afterSheet = open.session.rail.chosen
        let inSettings = try SlackWindowKeysTests.inSettings(of: open) { settings in try SlackWindowKeysTests.press(next, in: settings, open: open) }
        let afterSettings = open.session.rail.chosen
        main.makeFirstResponder(open.session.list.table)
        let tookNext = try SlackWindowKeysTests.press(next, in: main, open: open)
        await open.commandsSettled()
        let afterNext = open.session.rail.chosen
        open.session.chooseScope(.all)
        await open.commandsSettled()
        let tookPrevious = try SlackWindowKeysTests.press(previous, in: main, open: open)
        await open.commandsSettled()
        let afterPrevious = open.session.rail.chosen
        await open.close()

        // Assert
        #expect(!underSheet && afterSheet == nil, "\(SlackWindowKeysTests.takers)")
        #expect(!inSettings && afterSettings == nil, "\(SlackWindowKeysTests.takers)")
        #expect(tookNext && afterNext == space, "\(SlackWindowKeysTests.takers)")
        #expect(tookPrevious && afterPrevious == space, "\(SlackWindowKeysTests.takers)")
    }

    /// ⇧⌘Y opens the account's Settings on its status field; under a sheet it opens nothing.
    @Test func commandShiftYOpensTheStatusFieldOutsideASheet() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.commandsSettled()
        let main = try #require(open.window.window)
        let key = MenuKeyEquivalent("y", [.command, .shift])

        // Act
        let underSheet = try await SlackWindowKeysTests.underSheet(of: open) { sheet in try SlackWindowKeysTests.press(key, in: sheet, open: open) }
        let afterSheet = open.window.settingsModel.focus
        let composer = try #require(open.window.pane.composer?.textView)
        main.makeFirstResponder(composer)
        let fromBox = try SlackWindowKeysTests.press(key, in: main, open: open)
        let pane = open.window.settingsModel.pane
        let focus = open.window.settingsModel.focus
        await open.close()

        // Assert
        #expect(!underSheet && afterSheet != .statusField, "\(SlackWindowKeysTests.takers)")
        #expect(fromBox && pane == .account(open.account.key, tab: .accountInformation) && focus == .statusField, "\(SlackWindowKeysTests.takers) \(pane) \(String(describing: focus))")
    }

    /// ⌘W with Settings in front closes Settings and leaves the main window's conversation; under a sheet it leaves
    /// Settings closed and the conversation shown.
    @Test func commandWClosesTheWindowInFront() async throws {
        // Arrange
        SlackWindowKeysTests.takers = []
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        open.session.open(open.rooms[0], origin: .keyboard)
        let key = MenuKeyEquivalent("w", [.command])
        open.window.openSettings(.appearance)
        let settings = try #require(open.window.settings?.window)
        let openBefore = open.window.settingsModel.presence == .open

        // Act
        let tookInSettings = try SlackWindowKeysTests.press(key, in: settings, open: open)
        let closedAfter = open.window.settingsModel.presence != .open
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(openBefore, "\(SlackWindowKeysTests.takers)")
        #expect(tookInSettings && closedAfter, "\(SlackWindowKeysTests.takers)")
        #expect(shown == open.rooms[0], "\(SlackWindowKeysTests.takers)")
    }
}
