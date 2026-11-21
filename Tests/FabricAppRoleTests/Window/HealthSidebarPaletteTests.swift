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
    /// Switching the rail repaints the same recovery fact and restores the list ink on DMs and Home.
    @Test func recoveryChangesInkOnMentionsAndRestoresItOnTheRoomList() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let window = open.window
        let native = try #require(window.window)
        let footer = window.windowHealth.footer
        let line = HealthLine.of(.recoveryNotSetUp, wording: HealthWording(server: "example.org", user: "@me:example.org"))
        footer.show([line])
        let first = (footer.rows.first?.button as? HealthLineLink)?.ink

        // Act
        window.showMentions(of: open.account.key)
        await open.scene.settle { window.mentionsList != nil }
        let mentions = (footer.rows.first?.button as? HealthLineLink)?.ink
        let rail = window.shell.rail
        let dm = try await RailClickCompositionTests.click(rail.tabTiles[1], in: native, scene: open.scene)
        let directMessages = (footer.rows.first?.button as? HealthLineLink)?.ink
        let selectedDMs = open.session.listView.tab
        let home = try await RailClickCompositionTests.click(rail.tabTiles[0], in: native, scene: open.scene)
        let restored = (footer.rows.first?.button as? HealthLineLink)?.ink
        let selectedHome = open.session.listView.tab
        await open.close()

        // Assert
        #expect(dm && home && selectedDMs == .directMessages && selectedHome == .home)
        #expect(first == .theme(.listText))
        #expect(mentions == .fixed(.link))
        #expect(directMessages == first && restored == first)
    }
}
