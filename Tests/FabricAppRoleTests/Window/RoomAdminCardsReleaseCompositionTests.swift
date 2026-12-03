import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricTestTime
@testable import FabricUI
import Testing

/// Room Settings' admin cards (Permissions, Roles, Addresses and Upgrade) do not keep the account's session alive: the
/// Settings tab keeps the cards' handlers with their sections, so a handler that held the tab strongly made the tab keep
/// itself, and with it the session and its model tasks, after the window was gone (fixed in
/// `MainWindowController+RoomAdmin.swift`; this test fails with that fix taken out: the session is not freed and tasks
/// stay alive). The Upgrade card's handler holds the session weakly too; it never held the tab, and this test passes with
/// it holding the session strongly, so that change is one of consistency, not a leak this test can show. The scene answers
/// the room's directory listing, which the Room Directory card reads from the server, as a server does.
@MainActor
@Suite(.scratchDirectory)
struct RoomAdminCardsReleaseCompositionTests {
    /// The account at Admin in the first room, so it may send the tombstone an upgrade needs.
    static let admin = SceneState(type: "m.room.power_levels", content: #"{"users":{"\#(AppScene.me.rawValue)":100,"\#(AppScene.alice.rawValue)":100}}"#)

    /// A `/capabilities` answer whose default room version (12) is newer than the scene's rooms' (11), so the card offers
    /// Upgrade Conversation….
    static let capabilities = #"{"capabilities":{"m.room_versions":{"default":"12","available":{"11":"stable","12":"stable"}}}}"#

    /// A window whose details sheet showed a room's Settings tab with its admin cards, Upgrade Conversation… on the
    /// Upgrade card among them, frees the account's session once the app quit and the composition is gone, and no
    /// tracked task of the app is alive at the end.
    @Test func quittingAWindowThatShowedTheAdminCardsFreesTheSessionAndLeavesNoTaskAlive() async throws {
        // Arrange
        var open: OpenWindow? = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [Self.admin]]) { scene, account in
            try await scene.recordFacts(versions: ["v1.15"], capabilities: Self.capabilities, of: account.key)
            scene.transport.answer(.get, "/_matrix/client/v3/directory/list/room/!room0:fabric.test", status: 200, body: #"{"visibility":"private"}"#)
        }
        let scene = try #require(open).scene

        // Act
        let shown = try await Self.showUpgradeCardAndQuit(try #require(open))
        open = nil
        let rested = await scene.rest()
        let live = scene.time.activity.snapshot?.live

        // Assert
        #expect(shown.offered, "the Settings tab showed no Upgrade Conversation…")
        #expect(shown.end == .quit)
        #expect(rested == .resting)
        #expect(shown.session.isFreed, "the account's session outlived the window")
        #expect(live == 0, "\(scene.restReport)")
    }

    /// Shows the first room of `open` and its details sheet's Settings tab until the Upgrade card offers Upgrade
    /// Conversation…, then quits the app. The session is referenced only weakly past the return.
    private static func showUpgradeCardAndQuit(_ open: OpenWindow) async throws -> ShownCard {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        window.openConversationDetails(tab: .settings)
        let upgrade = L10n.roomUpgradeAction()
        await open.scene.settle {
            guard let tab = window.details.sheet?.settings as? RoomSettingsTabController else {
                return false
            }
            return tab.appendix.contains { Self.buttons(in: $0).contains { $0.title == upgrade || $0.accessibilityLabel() == upgrade } }
        }
        let tab = window.details.sheet?.settings as? RoomSettingsTabController
        let offered = tab?.appendix.contains { Self.buttons(in: $0).contains { $0.title == upgrade || $0.accessibilityLabel() == upgrade } } ?? false
        let session = WeakSession(object: open.session)
        let end = await open.scene.quit(open.composition, run: open.run)
        return ShownCard(offered: offered, end: end, session: session)
    }

    /// Every button under `view`, itself included.
    private static func buttons(in view: NSView) -> [NSButton] {
        ((view as? NSButton).map { [$0] } ?? []) + view.subviews.flatMap { buttons(in: $0) }
    }
}

/// A weak reference to the window's session.
@MainActor
private struct WeakSession {
    /// The session while something else holds it.
    weak var object: AccountSession?

    /// Whether the session is gone.
    var isFreed: Bool {
        object == nil
    }
}

/// What the window showed before the quit, and how the run ended.
@MainActor
private struct ShownCard {
    /// Whether the Upgrade card offered Upgrade Conversation….
    let offered: Bool
    /// How the app's run ended.
    let end: AppRunEnd
    /// The session.
    let session: WeakSession
}
