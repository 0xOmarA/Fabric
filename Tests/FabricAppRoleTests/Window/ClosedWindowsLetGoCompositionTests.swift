import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricUI
import FabricTestScratchTesting
import Testing

/// What the window shows for an account is let go when it closes, not only when the account leaves: a closed View Source
/// window and the event's text it holds.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ClosedWindowsLetGoCompositionTests {
    /// A View Source window the person closes is let go at once: the window keeps no source window and the account's
    /// scope no longer lists it, while the account stays signed in.
    @Test func aClosedViewSourceWindowIsLetGo() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let ui = open.session.ui
        try await SignedOutAccountCompositionTests.showSource(in: open.rooms[0], of: open.account.key, open: open)
        let shown = (window.sources.count, ui.presented.filter { $0 == .sourceWindow }.count)
        let source = try #require(window.sources.first?.window)

        // Act
        source.close()
        await open.scene.settle { window.sources.isEmpty }
        let after = (window.sources.count, ui.presented.filter { $0 == .sourceWindow }.count)
        await open.close()

        // Assert
        #expect(shown == (1, 1))
        #expect(after == (0, 0))
    }
}
