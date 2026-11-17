import AppKit
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Forward… when no conversation can take the message, through the production composition: the conversation's
/// composer says so in its notice row and no chooser opens, instead of nothing happening.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ForwardSaysNoneCompositionTests {
    /// Alice's message in Room 0.
    nonisolated static let message = try! EventId("$m0-0:fabric.test")

    /// Room 0, the account's only conversation, lets only Alice send messages: Forward… on her message says no
    /// conversation can take it, and offers no chooser.
    @Test func forwardWithNoConversationToSendToSaysSo() async throws {
        // Arrange
        let refusing = SceneState(type: "m.room.power_levels", content: #"{"users":{"@alice:fabric.test":100},"events":{"m.room.message":50,"m.room.encrypted":50}}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [refusing]])
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let composer = try #require(window.pane.composer)
        let key = TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)

        // Act
        await open.scene.settled { window.forwardEvent(Self.message, in: key) }
        await open.scene.settle { composer.notice != nil }
        let notice = composer.notice
        let chooser = open.scene.prompts.conversationChoices
        await open.close()

        // Assert
        #expect(notice == .forwardNoDestination)
        #expect(notice?.text == "The message wasn't forwarded because none of your conversations can take it right now.")
        #expect(chooser.isEmpty)
    }
}
