import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Dock through the production composition (DESIGN.md 3.28, PN 1.11.2): the badge and the menu read the signed-in
/// account's store, and the menu's items act on the main window.
///
/// Weaker oracle than the row's tuwunel checks: the store is seeded through DC's writers, and the Mentions view's own
/// list is W14.4's, so the check stops at the rail's Mentions tab being chosen.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct DockCompositionTests {
    /// Two of three conversations hold a message that notifies, so the badge reads 2 and is set on the tile; the menu
    /// lists the Mentions section with Show All Mentions enabled and New Message enabled as File › New Message is.
    /// Choosing Show All Mentions activates Fabric and chooses the rail's Mentions tab, and the list's Home filter is
    /// kept for the user's return to Home.
    @Test func dockShowAllMentionsOpensTheMentionsList() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 3, messages: 0, unreadIn: [0, 1])
        let dock = try #require(open.composition.dock)
        await open.scene.settle { dock.badge == .count(2) }
        let filter = open.session.listModel.filter
        let activations = open.scene.activations.count
        let newMessage = open.window.canPerform(.newMessage)
        let menu = dock.menu()
        let showAll = try #require(menu.items.first { $0.title == "Show All Mentions" })

        // Act
        let sent = NSApplication.shared.sendAction(try #require(showAll.action), to: showAll.target, from: showAll)
        let chosen = open.window.shell.rail.chosenTab
        let kept = open.session.listModel.filter
        await open.close()

        // Assert
        #expect(menu.items.map(\.title) == ["Mentions", "Show All Mentions", "", "New Message"])
        #expect(showAll.isEnabled && menu.items[3].isEnabled == newMessage && newMessage)
        #expect(dock.accounts.map(\.standing) == [.readable])
        #expect(sent && chosen == .mentions)
        #expect(open.scene.activations.count == activations + 1)
        #expect(kept == filter)
    }
}
