import AppKit
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricUI
import FabricTestScratchTesting
import Testing

/// What the window shows for an account is let go when it closes, not only when the account leaves: a closed View Source
/// window and the event's text it holds, and first run with its pages once it ended.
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

    /// A source window opens beside its conversation, and the next one reuses the clamped position.
    @Test func sourcePlacementUsesTheInvokingDisplayAndRestoresItsPosition() {
        // Arrange
        let display = CGRect(x: 1_440, y: 28, width: 1_440, height: 872)
        let conversation = CGRect(x: 1_490, y: 130, width: 1_164, height: 708)
        let size = CGSize(width: 560, height: 480)

        // Act
        let opened = SourceWindowPlacement.frame(size: size, near: conversation, display: display, previous: nil)
        let retained = SourceWindowPlacement.frame(size: size, near: .zero, display: display, previous: opened.origin)
        let clamped = SourceWindowPlacement.frame(
            size: size, near: conversation, display: display, previous: CGPoint(x: display.maxX + 12, y: 0))

        // Assert
        #expect(display.contains(opened) && opened.maxX == conversation.maxX - 24)
        #expect(retained == opened)
        #expect(clamped.maxX == display.maxX && clamped.minY == display.minY)
    }

    /// First run that ended (Done) is let go with its pages: the window no longer keeps it and it keeps no pages, so the
    /// recovery key they showed is not kept for the rest of the session (the pages' own dropping of the key is
    /// `FirstRunRecoveryKeyLifetimeTests`).
    @Test func firstRunThatEndedIsLetGoWithItsPages() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let firstRun = FirstRunCoordinator(window: window, session: open.session)
        window.firstRun = firstRun
        firstRun.start()
        _ = await open.scene.rest()

        // Act
        firstRun.finished()
        let kept = (window.firstRun == nil, firstRun.controller == nil, firstRun.ended)
        await open.close()

        // Assert
        #expect(kept == (true, true, true))
    }
}
