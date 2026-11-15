import AppKit
import FabricAppRole
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// "Link copied" in the production window's details (DESIGN C70, 3.13.2): Copy link pressed from the keyboard shows it,
/// and it leaves by itself once C70's time is up on the scene's clock, not before.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LinkCopiedCompositionTests {
    @Test func linkCopiedLeavesWhenItsTimeIsUpOnTheScenesClock() async throws {
        // Arrange
        let alias = SceneState(type: "m.room.canonical_alias", content: ##"{"alias":"#design:fabric.test"}"##)
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [alias]])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("details-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        try await open.show(open.rooms[0])
        open.window.openConversationDetails(tab: .about)
        await open.commandsSettled()
        let sheet = try #require(open.window.details.sheet)
        let row = try #require(sheet.aboutCards.flatMap(\.rowViews).first { $0.link?.title == "Copy link" || $0.link?.accessibilityLabel() == "Copy link" })
        let link = try #require(row.link)

        // Act
        link.performClick(nil)
        let shown = row.copiedBubble != nil
        // The details refresh as they do on any change of the conversation's facts; the copied row stays as it was.
        sheet.show(sheet.content)
        let settled = (bubble: row.copiedBubble != nil, same: sheet.aboutCards.flatMap(\.rowViews).contains { $0 === row })
        // Waits that settle the window's tasks would move the clock to the confirmation's departure, so the clock moves
        // only here: to just before C70's time, then past it.
        await open.scene.time.advance(by: ToastView.onScreen - .milliseconds(100))
        let beforeTime = row.copiedBubble != nil
        await open.scene.time.advance(by: .milliseconds(200))
        await open.scene.settle { row.copiedBubble == nil }
        let afterTime = row.copiedBubble
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        #expect(shown)
        #expect(settled.bubble && settled.same, "the refresh after the copy kept the row and its confirmation: \(settled)")
        #expect(beforeTime)
        #expect(afterTime == nil)
    }
}
