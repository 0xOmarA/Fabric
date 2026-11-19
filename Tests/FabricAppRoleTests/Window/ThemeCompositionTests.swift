import AppKit
import FabricAppRole
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Appearance › Theme in the composed app (DESIGN.md 2.7.6): a theme the person brings in is kept in this Mac's
/// `ui.sqlite`, chosen, drawn by the window's running theme, and drawn again by the next launch before the person does
/// anything; choosing Aubergine again is kept the same way. Each test composition draws with a running theme of its own
/// (`InterfaceParts.runningTheme`), so the theme it chooses reaches no other test's window.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThemeCompositionTests {
    /// A made-up theme with a light and a dark selection.
    static let tidewater = Array(
        ##"{"$schema": "fabric-theme-1", "version": 1, "name": "Tidewater", "light": {"listSelected": "#E5F3FF"}, "dark": {"listSelected": "#005790"}}"##.utf8)

    /// The theme brought in through Appearance is listed, chosen and drawn at once; after a relaunch the window draws it
    /// again and Appearance shows it chosen; choosing Aubergine draws Aubergine, and the next relaunch keeps Aubergine.
    @Test func aChosenThemeIsKeptOnThisMacAndDrawnAgainAfterARelaunch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.appearance)
        let expected = try #require(ThemeFile.read(Self.tidewater).theme).applied.theme
        let startedWith = open.window.parts.runningTheme.theme

        // Act
        open.window.themes.model.review(Self.tidewater, file: "tidewater.json")
        await open.commandsSettled()
        let drawn = open.window.parts.runningTheme.theme
        let listed = open.window.themes.model.listings.map(\.theme.name)
        let chosen = open.window.themes.model.chosen
        await open.close()
        let again = await ServerTimeSendCompositionTests.relaunch(open)
        let relaunched = again.window.parts.runningTheme.theme
        let relaunchedChoice = again.window.themes.model.chosenListing?.theme.name
        again.window.themes.model.choose(index: 0)
        await again.commandsSettled()
        let backToAubergine = again.window.parts.runningTheme.theme
        await again.close()
        let third = await ServerTimeSendCompositionTests.relaunch(again)
        let thirdDrawn = third.window.parts.runningTheme.theme
        let thirdChoice = third.window.themes.model.chosen
        let thirdListed = third.window.themes.model.listings.count
        await third.close()

        // Assert
        #expect(startedWith == .aubergine)
        #expect(drawn == expected)
        #expect(listed == ["Tidewater"] && chosen != nil)
        #expect(relaunched == expected)
        #expect(relaunchedChoice == "Tidewater")
        #expect(backToAubergine == .aubergine)
        #expect(thirdDrawn == .aubergine && thirdChoice == nil && thirdListed == 1)
    }

    /// Copy Schema puts the theme file's schema on the window's own pasteboard, the seam Copy Setup uses, never the
    /// general one, and Save Schema… writes the same text through the window's save panel.
    @Test func copySchemaUsesTheWindowsPasteboard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric.theme-schema.\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        open.window.openSettings(.appearance)

        // Act
        open.window.themes.model.copySchema()
        open.window.themes.model.saveSchema()
        let copied = pasteboard.string(forType: .string)
        let saved = try? String(contentsOf: open.scene.exportFile, encoding: .utf8)
        await open.close()
        pasteboard.releaseGlobally()

        // Assert
        #expect(copied == ThemeSchema.document())
        #expect(saved == ThemeSchema.document())
    }

    /// A file that fails the check changes nothing: nothing is listed, chosen or drawn, and the sheet names the problem by
    /// its line.
    @Test func aRefusedFileChangesNothing() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.window.openSettings(.appearance)
        let refused = Array(##"{"$schema": "fabric-theme-1", "version": 1, "name": "Red", "dark": {"listFailure": "#FF0000"}}"##.utf8)

        // Act
        open.window.themes.model.review(refused, file: "red.json")
        await open.commandsSettled()
        let review = open.window.themes.model.review
        let drawn = open.window.parts.runningTheme.theme
        let listed = open.window.themes.model.listings.count
        await open.close()

        // Assert
        guard case .refused(let file, let problems) = review else {
            Issue.record("the sheet does not refuse the file: \(String(describing: review))")
            return
        }
        #expect(file == "red.json")
        #expect(problems.map(\.description) == ["line 1: “listFailure” is Fabric's own colour: it is the red that marks what was not delivered and what cannot be undone"])
        #expect(drawn == .aubergine && listed == 0)
    }
}
