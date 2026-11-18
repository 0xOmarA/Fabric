import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Threads tab of a conversation without threads (R8, DESIGN.md C54 and C38): until its first read ends it shows no
/// empty words; once the store and the server's thread list hold no thread, it shows Slack's empty state
/// (`threads/040`, C38's emoji state): 🧵 over "Replies in threads you follow appear here.", VoiceOver reading the line
/// alone, the emoji above the line, both centred in the tab.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabEmptyCompositionTests {
    /// The room's thread list, as the wire sees it.
    static let threadsPath = "/_matrix/client/v1/rooms/!room0:fabric.test/threads"

    @Test func aConversationWithoutThreadsSaysSoOnlyOnceItKnows() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, Self.threadsPath, status: 200, body: #"{"chunk":[]}"#)
        }
        await open.waitUntilOwned()
        open.session.open(open.rooms[0], origin: .keyboard)
        await open.scene.settle { open.window.header.content?.conversation == open.rooms[0].rawValue }

        // Act
        open.window.perform(.threads)
        let beforeRead = open.window.threadsTab?.emptyState
        await open.scene.settle { open.window.threadsTab?.emptyState != nil }
        let state = try #require(open.window.threadsTab?.emptyState)
        state.layoutSubtreeIfNeeded()
        let emoji = state.emojiLabel.stringValue
        let line = state.lineLabel.stringValue
        let said = state.accessibilityLabel()
        let emojiIsRead = state.emojiLabel.isAccessibilityElement()
        let emojiFrame = state.emojiLabel.frame
        let lineFrame = state.lineLabel.frame
        let bounds = state.bounds
        await open.close()

        // Assert
        #expect(beforeRead == nil)
        #expect(emoji == L10n.threadsTabEmptyEmoji())
        #expect(line == L10n.threadsTabEmptyLine())
        #expect(said == L10n.threadsTabEmptyLine())
        #expect(!emojiIsRead)
        #expect(emojiFrame.maxY + EmojiStateView.gap == lineFrame.minY, "\(emojiFrame) \(lineFrame)")
        #expect(abs(emojiFrame.midX - bounds.midX) < 1 && abs(lineFrame.midX - bounds.midX) < 1, "\(emojiFrame) \(lineFrame) in \(bounds)")
        let middle = (emojiFrame.minY + lineFrame.maxY) / 2
        #expect(abs(middle - bounds.midY) < 1, "\(emojiFrame) \(lineFrame) in \(bounds)")
    }

    /// A conversation with a thread never shows the empty words on its way to its card: at every frame from opening the
    /// tab until the card's rows show, there is no empty state.
    @Test func aConversationWithAThreadNeverSaysItHasNone() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 1)
        try await open.showRoomWithRows(open.rooms[0])
        var saidNone = 0

        // Act
        open.window.perform(.threads)
        await open.scene.settle {
            if open.window.threadsTab?.emptyState != nil {
                saidNone += 1
            }
            return open.window.threadsTab?.rows.isEmpty == false
        }
        let shown = open.window.threadsTab?.rows.isEmpty == false
        await open.close()

        // Assert
        #expect(shown)
        #expect(saidNone == 0)
    }
}
