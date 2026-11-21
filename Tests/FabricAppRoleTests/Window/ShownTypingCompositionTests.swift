import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The shown conversation's typing line through the production composition (DESIGN C59; `ShownTyping`): who else types
/// in the shown room, from the account's `m.typing` list as sync delivers it, drawn under the conversation's composer and
/// nowhere else. A switch to another room clears it; the user's own typing never shows; a session the window no longer
/// shows, or whose account left, never writes into the strip, and ending its line leaves another session's line alone;
/// once the account's followers stopped, the line and its typing model are gone.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ShownTypingCompositionTests {
    /// The `/sync` path.
    static let syncPath = "/_matrix/client/v3/sync"
    /// Carol, who types in a few tests.
    static let carol = try! UserId("@carol:fabric.test")

    /// A `/sync` answer leading to `next` whose rooms' typing lists are `typing` (room, users).
    static func typing(_ next: String, _ typing: [(RoomId, [UserId])]) -> String {
        let rooms = typing.map { room, users in
            let ids = users.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
            return #""\#(room.rawValue)":{"ephemeral":{"events":[{"type":"m.typing","content":{"user_ids":[\#(ids)]}}]}}"#
        }
        return #"{"next_batch":"\#(next)","rooms":{"join":{\#(rooms.joined(separator: ","))}}}"#
    }

    /// The users the shown session's typing line names now.
    static func shown(in open: OpenWindow) -> [UserId]? {
        open.window.session?.shownTyping?.typing.map(\.user)
    }

    /// Alice types in the shown Room 0: the session's line follows her and the strip under the composer names her, and
    /// with focus in the composer the window's typing announcer says the line once, as VoiceOver reads it (no ellipsis).
    /// Room 1, where nobody types, is shown next: the line is the new room's, and the strip is empty again.
    @Test func typingLineFollowsTheShownRoomAndClearsOnASwitch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[0])
        let line = open.window.pane.composerSurface.typingLine
        open.window.window?.makeFirstResponder(open.window.pane.composer?.textView)
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t1", [(open.rooms[0], [AppScene.alice])]))
        await open.scene.settle { Self.shown(in: open) == [AppScene.alice] && !line.isHidden }
        let typing = (line.text, Self.shown(in: open))
        let spoken = (line.accessibilityValue() as? String, open.window.typingAnnouncer.announced)

        // Act
        await open.openRoom(open.rooms[1])
        await open.scene.settle { open.session.shownTyping?.room == open.rooms[1] }
        let after = (line.isHidden, line.text, open.session.shownTyping?.room, Self.shown(in: open))
        await open.close()

        // Assert
        #expect(typing.0?.contains(AppScene.alice.rawValue) == true || typing.0?.contains("Alice") == true)
        #expect(typing.1 == [AppScene.alice])
        #expect(spoken.0 != nil && spoken.1 == [spoken.0].compactMap(\.self), "\(spoken)")
        #expect(spoken.0?.hasSuffix("…") == false)
        #expect(after.0)
        #expect(after.1 == nil)
        #expect(after.2 == open.rooms[1])
        #expect(after.3 == [])
    }

    /// The account's own user in the room's typing list never shows (`ownTypingNeverShows`): alone, the line stays empty;
    /// beside Alice, only Alice is named.
    @Test func ownTypingNeverShows() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[0])
        let line = open.window.pane.composerSurface.typingLine
        let relay = open.session.surface.ephemeral
        let room = open.rooms[0]

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t1", [(room, [AppScene.me])]))
        await open.scene.settle { relay.snapshot().typing[room] == [AppScene.me] }
        let restedAlone = await open.scene.rest()
        let alone = (line.isHidden, Self.shown(in: open))
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t2", [(room, [AppScene.me, AppScene.alice])]))
        await open.scene.settle { Self.shown(in: open) == [AppScene.alice] && !line.isHidden }
        let beside = (line.isHidden, line.text)
        await open.close()

        // Assert
        #expect(restedAlone == .resting)
        #expect(alone.0)
        #expect(alone.1 == [])
        #expect(!beside.0)
        #expect(beside.1?.contains(AppScene.me.rawValue) == false)
    }

    /// The window shows the first account's Room 0, then switches to the second account's Other 0, where Alice types.
    /// Carol starts typing beside Alice in the first account's Room 0: that session's line follows her, but the window no
    /// longer shows it, so the strip keeps the second account's one name. Leaving the first session's room ends its line
    /// while the strip is the second's: the strip keeps Alice.
    @Test func aSessionTheWindowNoLongerShowsNeverWritesTheStrip() async throws {
        // Arrange
        let open = try await WindowAccountSwitchTests.launch()
        await open.waitUntilOwned()
        let first = open.session
        let room = open.rooms[0]
        let other = WindowAccountSwitchTests.others[0]
        await open.openRoom(room)
        let line = open.window.pane.composerSurface.typingLine
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t1", [(room, [AppScene.alice]), (other, [AppScene.alice])]))
        await open.scene.settle { first.shownTyping?.typing.map(\.user) == [AppScene.alice] && !line.isHidden }
        try await WindowAccountSwitchTests.choose(AppScene.secondAccount, in: open)
        let second = open.session
        await open.scene.settled { second.open(other, origin: .keyboard) }
        await open.scene.settle { second.shownTyping?.typing.map(\.user) == [AppScene.alice] && !line.isHidden }
        let secondsLine = line.text

        // Act
        open.scene.transport.answer(
            .get, Self.syncPath, status: 200, body: Self.typing("t2", [(room, [AppScene.alice, Self.carol]), (other, [AppScene.alice])]))
        await open.scene.settle { first.shownTyping?.typing.count == 2 }
        let restedAfterCarol = await open.scene.rest()
        let afterFirstChanged = line.text
        first.showNoRoom()
        await open.scene.settle { first.shownTyping == nil }
        let afterFirstEnded = (line.isHidden, line.text)
        await open.close()

        // Assert
        #expect(restedAfterCarol == .resting)
        #expect(first !== second)
        #expect(afterFirstChanged == secondsLine)
        #expect(!afterFirstEnded.0)
        #expect(afterFirstEnded.1 == secondsLine)
    }

    /// The window still shows the account's Room 0, with Alice typing, when the account's UI scope ends (it left: the
    /// scope tears down, `AccountUIScope.tearDown()`), before its followers stop. Carol starts typing beside Alice: the
    /// session's line follows her, but a session whose account left no longer draws in the window, so the strip keeps
    /// Alice alone, although the pane still holds the room's composer.
    @Test func aSessionWhoseAccountLeftNeverWritesTheStrip() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[0])
        let session = open.session
        let room = open.rooms[0]
        let line = open.window.pane.composerSurface.typingLine
        let composer = open.window.pane.composer
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t1", [(room, [AppScene.alice])]))
        await open.scene.settle { Self.shown(in: open) == [AppScene.alice] && !line.isHidden }
        let before = line.text

        // Act
        session.ui.tearDown()
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t2", [(room, [AppScene.alice, Self.carol])]))
        await open.scene.settle { session.shownTyping?.typing.count == 2 }
        let rested = await open.scene.rest()
        let after = (line.isHidden, line.text, open.window.pane.composer === composer, session.drawsInWindow)
        session.stopFollowing()
        await open.close()

        // Assert
        #expect(rested == .resting)
        #expect(!after.0)
        #expect(after.1 == before)
        #expect(after.2)
        #expect(!after.3)
    }

    /// The account leaves while its conversation shows Alice typing (`stopFollowing`): the line is cleared and the
    /// session lets go of it, so its typing model's listeners stop and the relay counts fewer observers; Carol typing
    /// afterwards draws nothing.
    @Test func stopFollowingDropsTheTypingLine() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[0])
        let session = open.session
        let relay = session.surface.ephemeral
        let room = open.rooms[0]
        let line = open.window.pane.composerSurface.typingLine
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t1", [(room, [AppScene.alice])]))
        await open.scene.settle { Self.shown(in: open) == [AppScene.alice] && !line.isHidden }
        weak let follower = session.shownTyping
        let observersBefore = relay.observerCount

        // Act
        session.stopFollowing()
        await open.scene.settle { relay.observerCount < observersBefore }
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.typing("t2", [(room, [AppScene.alice, Self.carol])]))
        await open.scene.settle { relay.snapshot().typing[room]?.count == 2 }
        let rested = await open.scene.rest()
        let after = (session.shownTyping == nil, follower == nil, relay.observerCount, line.isHidden)
        await open.close()

        // Assert
        #expect(rested == .resting)
        #expect(after.0)
        #expect(after.1)
        #expect(after.2 < observersBefore)
        #expect(after.3)
    }
}
