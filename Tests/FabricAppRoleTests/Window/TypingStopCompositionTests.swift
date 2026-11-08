import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import FabricTestTime
import Testing

/// Typing stops when the user stops (`typing_notifications.md` 23 to 31; ES 1.8.6 rule 11; R087), through the production
/// composition: a pause of `TypingPolicy.idleLimit` with text left in the field, measured on the scene's clock, and a
/// switch to another room each record the room's typing state as stopped, which the owner sends; before, both waited for
/// the server's 10 s timeout; so do closing the window and quitting. The oracle is the room's typing state as the account
/// recorded it: the owner's import in the store (`typing_outbox`), or the command still in the inbox once the typing queue
/// handed it over (`ComposingCommands.recorded()`), which a room switch, a close and a quit are checked through.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TypingStopCompositionTests {
    /// A keystroke announces typing; once the scene's clock passes the idle limit with nothing typed, the room's typing
    /// state is stopped, and not a moment before.
    @Test func typingStopsAfterAPauseOnTheInjectedClock() async throws {
        // Arrange
        let clock = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 1, time: clock, syncJitter: .none)
        let room = open.rooms[0]
        await open.openRoom(room)
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText("h", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typing = try await open.scene.waitForTypingState(.typing, of: room, account: open.account.key, feed: open.session.surface.feed)
        await open.scene.waitForSleeper(ahead: TypingPolicy.idleLimit)

        // Act
        await clock.advance(by: TypingPolicy.idleLimit - .milliseconds(1))
        await open.scene.settle { true }
        let announcedBefore = open.session.composing.announcedRooms
        await clock.advance(by: .milliseconds(1))
        let stopped = try await open.scene.waitForTypingState(.stopped, of: room, account: open.account.key, feed: open.session.surface.feed)
        let announcedAfter = open.session.composing.announcedRooms
        await open.close()

        // Assert
        #expect(typing == .typing)
        #expect(announcedBefore == [room])
        #expect(stopped == .stopped)
        #expect(announcedAfter.isEmpty)
        #expect(composer.textView.string == "h")
    }

    /// Text typed in one room and left there: showing another room records the first room's typing as stopped at once.
    @Test func typingStopsAtOnceOnARoomSwitch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        let first = open.rooms[0]
        await open.openRoom(first)
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText("half a thought", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typing = try await open.scene.waitForTypingState(.typing, of: first, account: open.account.key, feed: open.session.surface.feed)

        // Act
        let session = open.session
        await open.scene.settled {
            session.open(open.rooms[1], origin: .keyboard)
            await session.composing.recorded()
        }
        let stopped = try await open.scene.recordedTypingState(of: first, account: open.account.key)
        await open.close()

        // Assert
        #expect(typing == .typing)
        #expect(stopped == .stopped)
        #expect(open.session.composing.announcedRooms.isEmpty)
    }

    /// Text typed and left in the field: closing the window records the room's typing as stopped.
    @Test func typingStopsWhenTheWindowCloses() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let room = open.rooms[0]
        await open.openRoom(room)
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText("on my way", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typing = try await open.scene.waitForTypingState(.typing, of: room, account: open.account.key, feed: open.session.surface.feed)
        let session = open.session

        // Act
        open.window.window?.close()
        await open.scene.settled { await session.composing.recorded() }
        let stopped = try await open.scene.recordedTypingState(of: room, account: open.account.key)
        await open.close()

        // Assert
        #expect(typing == .typing)
        #expect(stopped == .stopped)
        #expect(session.composing.announcedRooms.isEmpty)
    }

    /// Text typed in a conversation of the first account and left there: switching the window to the second account
    /// records that room's typing as stopped at once (A94), not at the ledger's idle stop.
    @Test func typingStopsAtOnceOnAnAccountSwitch() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let first = open.session
        let room = open.rooms[0]
        await open.openRoom(room)
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText("half a thought", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typing = try await open.scene.waitForTypingState(.typing, of: room, account: open.account.key, feed: first.surface.feed)

        // Act
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        await open.scene.settled { await first.composing.recorded() }
        let stopped = try await open.scene.recordedTypingState(of: room, account: open.account.key)
        let announced = first.composing.announcedRooms
        await open.close()

        // Assert
        #expect(typing == .typing)
        #expect(stopped == .stopped)
        #expect(announced.isEmpty)
    }

    /// Closing the window stops the typing of every open account, not only the shown one: a typing announced in the
    /// first account while the window shows the second is recorded as stopped when the window closes.
    @Test func typingStopsInEveryOpenAccountWhenTheWindowCloses() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        let first = open.session
        let room = open.rooms[0]
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        first.composing.deliver(.typing(.typing), in: room)
        let typing = try await open.scene.waitForTypingState(.typing, of: room, account: open.account.key, feed: first.surface.feed)

        // Act
        open.window.window?.close()
        await open.scene.settled { await first.composing.recorded() }
        let stopped = try await open.scene.recordedTypingState(of: room, account: open.account.key)
        await open.close()

        // Assert
        #expect(typing == .typing)
        #expect(stopped == .stopped)
        #expect(first.composing.announcedRooms.isEmpty)
    }

    /// Text typed and left in the field: quitting records the room's stop in the account's inbox before the run ends, so
    /// whichever process owns the account next sends it.
    @Test func typingStopIsRecordedBeforeQuitEnds() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let room = open.rooms[0]
        await open.openRoom(room)
        let composer = try #require(open.window.pane.composer)
        composer.textView.insertText("on my way", replacementRange: NSRange(location: NSNotFound, length: 0))
        let typing = try await open.scene.waitForTypingState(.typing, of: room, account: open.account.key, feed: open.session.surface.feed)

        // Act
        await open.close()
        let afterQuit = try await open.scene.recordedTypingState(of: room, account: open.account.key)

        // Assert
        #expect(typing == .typing)
        #expect(afterQuit == .stopped)
    }
}
