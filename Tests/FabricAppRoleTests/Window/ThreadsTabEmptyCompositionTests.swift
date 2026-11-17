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
/// empty words; once the store and the server's thread list hold no thread, [C38]'s text-only state reads "No Threads"
/// over "Replies in threads appear here.".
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
        let state = open.window.threadsTab?.emptyState
        let title = state?.titleLabel?.stringValue
        let body = state?.bodyLabel?.stringValue
        await open.close()

        // Assert
        #expect(beforeRead == nil)
        #expect(title == L10n.threadsTabEmpty())
        #expect(body == L10n.threadsTabEmptyBody())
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
