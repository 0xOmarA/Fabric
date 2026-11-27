import AppKit
import FabricAccount
import FabricAppRole
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Testing

/// The mounted health footer follows the actual list surface as the account moves through the rail.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HealthSidebarPaletteTests {
    /// Switching the rail repaints the same recovery fact: the window's ink on the neutral Mentions card and Direct
    /// Messages pane (the purple list's light ink was unreadable on the light DMs pane), the list ink back on Home. The
    /// pane changes with the chosen view's rows (DECISIONS.md, Motion), so each step waits for them and for the footer's
    /// repaint, which follows the rows a step later (read at once, the palette was sometimes the previous one).
    @Test func recoveryChangesInkOnMentionsAndDirectMessagesAndRestoresItOnHome() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let native = try #require(window.window)
        let footer = window.windowHealth.footer
        let line = HealthLine.of(.recoveryNotSetUp, wording: HealthWording(server: "example.org", user: "@me:example.org"))
        footer.show([line])
        let first = footer.palette

        // Act
        window.showMentions(of: open.account.key)
        await open.scene.settle { window.mentionsList != nil }
        let mentions = footer.palette
        let rail = window.shell.rail
        let dm = try await RailClickCompositionTests.click(rail.tabTiles[1], in: native, scene: open.scene)
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) && footer.palette == .mentions }
        let directMessages = footer.palette
        let selectedDMs = open.session.listView.tab
        let home = try await RailClickCompositionTests.click(rail.tabTiles[0], in: native, scene: open.scene)
        await open.scene.settle { !MainWindowController.awaitsRows(of: open.session) && footer.palette == first }
        let restored = footer.palette
        let selectedHome = open.session.listView.tab
        await open.close()

        // Assert
        #expect(dm && home && selectedDMs == .directMessages && selectedHome == .home)
        #expect(first == .listPane)
        #expect(mentions == .mentions)
        #expect(directMessages == .mentions && restored == first)
    }
}
