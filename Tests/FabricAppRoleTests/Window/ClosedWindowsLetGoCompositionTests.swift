import AppKit
import FabricAPI
import FabricAccount
@testable import FabricAppRole
import FabricCore
import FabricPresentation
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

    /// A local read failure offers one Retry, a missing event offers none, and success keeps the exact document.
    @Test func sourceReadKeepsOneWindowThroughFailureAndRetry() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let window = open.window
        let room = try #require(open.rooms.first)
        try await open.showRoomWithRows(room)
        let message = try #require(window.timeline.displayed.first { if case .message = $0.content { true } else { false } })
        let timeline = TimelineKey(account: open.account.key, room: room, thread: .main)
        let gate = HeldGate()
        var reads = 0
        open.scene.waitEndedOnlyByTheTest(HeldGate.wait)
        window.sourceRead = { _, _ in
            reads += 1
            if reads == 1 {
                await gate.pass()
                return .unreadable
            }
            if reads == 2 {
                return .source(#"{"content":{"body":"fixture"}}"#)
            }
            return .notStored
        }

        // Act
        window.pane.perform(.viewSource, on: message, in: timeline)
        await open.scene.settle { gate.waiting == 1 }
        let opened = window.sources.last
        let pending = opened.map { $0.result == nil && $0.text == AppCopy.sourceReading } == true
        gate.release()
        let source = try #require(opened)
        await open.scene.settle { source.result == .unreadable }
        let failed = source.text
        let content = try #require(source.window?.contentView)
        let button = try #require(content.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }.first)
        button.performClick(nil)
        await open.scene.settle { source.result == .source(#"{"content":{"body":"fixture"}}"#) }
        let sourceText = source.text
        let sameWindow = window.sources.count == 1 && window.sources.first === source
        window.pane.perform(.viewSource, on: message, in: timeline)
        await open.scene.settle { window.sources.last?.result == .notStored }
        let absent = window.sources.last
        let absentControls = absent?.window?.contentView?.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
        await open.close()

        // Assert
        #expect(pending && failed == AppCopy.sourceReadFailed)
        #expect(sourceText == #"{"content":{"body":"fixture"}}"# && sameWindow && reads == 3)
        #expect(absent?.text == AppCopy.sourceUnavailable && absentControls?.isEmpty == true)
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

    /// First sign-in uses the existing controller and window for first run and the account that follows it. A guest's first
    /// run shows its pages without reading the account's security, which this fixture does not answer.
    @Test func inlineFirstRunReusesTheWindowAndReleasesItsCoverOnDone() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, access: .guest)
        let window = open.window
        let original = try #require(window.window)
        let session = open.session
        let signIn = SignInContainer()
        window.showForm(signIn)
        try #require(window.show(session: session, keepingSignIn: signIn))
        let firstRun = FirstRunCoordinator(window: window, session: session, inline: signIn)
        window.firstRun = firstRun

        // Act
        firstRun.start()
        await open.scene.settle { firstRun.controller != nil }
        let page = try #require(firstRun.controller)
        let inOriginalWindow = original.contentView.map { page.view.isDescendant(of: $0) } == true
        let mounted = signIn.form === page && inOriginalWindow && firstRun.shownSheet == nil
        firstRun.finished()
        let revealed = window.signInPage == nil && signIn.form == nil && window.session === session && window.window === original
        await open.close()

        // Assert
        #expect(mounted)
        #expect(revealed)
    }
}
