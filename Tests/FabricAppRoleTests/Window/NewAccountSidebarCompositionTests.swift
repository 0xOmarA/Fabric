import AppKit
@testable import FabricAppRole
import FabricJSON
import FabricStrings
import FabricTestScratchTesting
import FabricTestServer
import FabricUI
import Testing

@MainActor
@Suite(.serialized, .scratchDirectory)
struct NewAccountSidebarCompositionTests {
    @Test func firstSyncOffersTheSameCommandsInTheListAndCard() async throws {
        // Arrange
        let scene = try AppScene(wire: .homeserver)
        _ = try await scene.signIn()
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        let window = try #require(composition.window)
        let list = try #require(window.session?.list)
        await scene.settle { scene.syncParked(from: nil) }
        #expect(list.emptyAccountView == nil)
        #expect(window.pane.tabContent?.view as? TextStateView == nil)

        // Act
        let response = try JSONDocument.parse(Array(#"{"next_batch":"empty-home","rooms":{"join":{},"invite":{},"leave":{}}}"#.utf8))
        #expect(scene.answerSync(from: nil, with: .ok(try response.root.decode(JSONValue.self))))
        await scene.settle { list.emptyAccountView != nil && window.pane.tabContent?.view is TextStateView }
        let home = try #require(list.emptyAccountView)
        let card = try #require(window.pane.tabContent?.view as? TextStateView)
        window.pane.view.layoutSubtreeIfNeeded()

        // Assert
        #expect(card.bodyLabel?.stringValue.replacingOccurrences(of: "\u{00A0}", with: " ") == "Start a conversation, or browse public rooms.")
        #expect(card.frame == window.pane.body.bounds && card.frame.height > 0)
        #expect(home.buttons.map(\.title) == [L10n.menuNewMessage(), L10n.menuBrowsePublicRooms()])
        #expect(card.buttons.map(\.title) == home.buttons.map(\.title))

        home.buttons.first?.performClick(nil)
        #expect(window.newMessage != nil)
        #expect(window.pane.view.isHidden && window.pane.tabContent?.view === card)
        window.closeNewMessage(restoring: true)
        await scene.settle { !window.pane.view.isHidden && window.pane.tabContent?.view is TextStateView }
        let restored = try #require(window.pane.tabContent?.view as? TextStateView)
        restored.buttons.last?.performClick(nil)
        if window.directoryPage == nil {
            Issue.record("The empty card did not open the room directory.")
        }
        _ = await scene.quit(composition, run: run)
    }
}
