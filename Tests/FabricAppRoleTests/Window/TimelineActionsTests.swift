import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The timeline's row actions and the links a message carries, composed over the production window (ES 1.8.2, 1.8.5):
/// each action does what its name says through the shown account (its commands read back from the store as the intents
/// the owner imported), and each link opens what it names.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct TimelineActionsTests {
    /// Edit on an own message loads its text into the composer as an edit, and sending it queues the replacement.
    @Test func editLoadsTheOwnMessageIntoTheComposerAndSendsTheReplacement() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.own("$own:fabric.test", body: "see you at nine")])
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { Self.isOwnMessage($0) })

        // Act
        open.window.pane.perform(.edit, on: row, in: open.timelineKey)
        let loaded = open.window.pane.composer?.textView.string
        let mode = open.window.pane.composer?.replyState
        open.window.pane.composer?.send()
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(loaded == "see you at nine")
        #expect(mode == .replyingOrEditing)
    }

    /// Up in an empty composer offers the newest own message for editing, not another member's later one.
    @Test func upInAnEmptyComposerOffersTheNewestOwnMessage() async throws {
        // Arrange
        let messages = [
            Self.own("$own1:fabric.test", body: "first", at: 1_700_000_100_000), Self.own("$own2:fabric.test", body: "second", at: 1_700_000_101_000),
            SceneMessage.text("$alice:fabric.test", in: try RoomId("!room0:fabric.test"), body: "later", at: 1_700_000_102_000),
        ]
        let open = try await OpenWindow.launch(rooms: 1, extra: messages)
        try await open.showRoomWithRows(open.rooms[0])
        let composer = try #require(open.window.pane.composer)

        // Act
        let lookup = open.window.pane.composerLastOwnMessage(composer)
        await open.close()

        // Assert
        guard case .message(let message) = lookup else {
            Issue.record("no own message was offered")
            return
        }
        #expect(message.event == (try EventId("$own2:fabric.test")))
    }

    /// Copy puts the message's text on the pasteboard.
    @Test func copyPutsTheMessageTextOnThePasteboard() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("fabric-test-\(UUID().uuidString)"))
        open.window.pane.pasteboard = pasteboard
        let row = try #require(open.window.timeline.displayed.first { if case .message = $0.content { true } else { false } })

        // Act
        open.window.pane.perform(.copy, on: row, in: open.timelineKey)
        let copied = pasteboard.string(forType: .string)
        pasteboard.releaseGlobally()
        await open.close()

        // Assert
        #expect(copied == "message 0")
    }

    /// Delete asks first: a cancelled question records nothing, a confirmed one queues the redaction of the event.
    @Test func deleteAsksFirstAndQueuesTheRedactionOnlyWhenConfirmed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.own("$own:fabric.test", body: "oops")])
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { Self.isOwnMessage($0) })
        open.scene.prompts.confirmation = .cancelled
        open.window.pane.perform(.delete, on: row, in: open.timelineKey)
        let afterCancel = try await open.scene.intentKinds(of: open.account.key)

        // Act
        open.scene.prompts.confirmation = .confirmed
        open.window.pane.perform(.delete, on: row, in: open.timelineKey)
        try await open.scene.waitForIntent("sync.redact", of: open.account.key, feed: open.session.surface.feed)
        let redactions = try await open.scene.intentKinds(of: open.account.key).filter { $0 == "sync.redact" }
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.map(\.confirmTitle) == [AppCopy.deleteConfirm, AppCopy.deleteConfirm])
        #expect(afterCancel.contains("sync.redact") == false)
        #expect(redactions.count == 1)
    }

    /// View Source opens a window with the event's JSON exactly as the store holds it.
    @Test func viewSourceShowsTheStoredJSONOfTheEvent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { if case .message = $0.content { true } else { false } })

        // Act
        open.window.pane.perform(.viewSource, on: row, in: open.timelineKey)
        await open.scene.settle { !open.window.sources.isEmpty }
        let text = open.window.sources.first?.text ?? ""
        await open.close()

        // Assert
        #expect(text.contains(#""event_id":"$m0-0:fabric.test""#))
        #expect(text.contains(#""body":"message 0""#))
        #expect(open.window.statistics.sourcesShown == 1)
    }

    /// A link to a room by alias is resolved by the server, and the joined room it names opens.
    @Test func aliasLinkIsResolvedByTheServerAndOpensTheJoinedRoom() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/directory/room/#plans:fabric.test", status: 200, body: #"{"room_id":"!room1:fabric.test","servers":["fabric.test"]}"#)
        let alias = try RoomAlias("#plans:fabric.test")

        // Act
        open.window.navigate(to: .room(open.account.key, .alias(alias), via: []))
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let shown = open.session.shownRoom
        await open.close()

        // Assert
        #expect(shown == open.rooms[1])
        #expect(open.scene.prompts.confirmations.isEmpty)
    }

    /// A link to an event in a room named by alias opens that event once the alias is resolved.
    @Test func aliasedEventLinkOpensTheEventAfterResolvingTheAlias() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/directory/room/#team:fabric.test", status: 200, body: #"{"room_id":"!room0:fabric.test","servers":["fabric.test"]}"#)
        let event = try EventId("$m0-1:fabric.test")
        let link = LinkResolution.aliasedEvent(open.account.key, try RoomAlias("#team:fabric.test"), event, via: [])

        // Act
        open.window.pane.navigate(link)
        await open.scene.settle { open.scene.milestones.milestones.contains(.eventShown(room: open.rooms[0], event: event)) }
        await open.close()

        // Assert
        #expect(open.scene.milestones.milestones.contains(.navigated(.event(open.account.key, open.rooms[0], event))))
    }

    /// A link to a room the account has not joined asks before joining; once agreed, the join is queued on the room's lane.
    @Test func linkToARoomNotJoinedAsksBeforeJoining() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/directory/room/#elsewhere:fabric.test", status: 200, body: #"{"room_id":"!elsewhere:fabric.test","servers":["fabric.test"]}"#)
        open.scene.prompts.confirmation = .confirmed

        // Act
        open.window.navigate(to: .room(open.account.key, .alias(try RoomAlias("#elsewhere:fabric.test")), via: []))
        try await open.scene.waitForIntent("sync.membership", of: open.account.key, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.map(\.confirmTitle) == [AppCopy.joinConfirm])
    }

    /// An alias the server cannot resolve tells the user so instead of doing nothing.
    @Test func unresolvedAliasTellsTheUser() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/directory/room/#gone:fabric.test", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)

        // Act
        open.window.navigate(to: .room(open.account.key, .alias(try RoomAlias("#gone:fabric.test")), via: []))
        await open.scene.settle { open.window.statistics.unresolvedLinks == 1 }
        await open.close()

        // Assert
        #expect(open.scene.prompts.informations == [AppCopy.aliasUnknown])
    }

    /// A user link shows the user's profile in the inspector; its Send Message queues a direct chat with them.
    @Test func userLinkShowsTheProfileWhoseMessageButtonOpensADirectChat() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)

        // Act
        open.window.navigate(to: .user(open.account.key, AppScene.alice))
        await open.scene.settle { open.window.inspector.content == .profile(AppScene.alice) }
        (open.window.inspector.shown as? UserProfileController)?.message(nil)
        try await open.scene.waitForIntent("sync.openDM", of: open.account.key, feed: open.session.surface.feed)
        let collapsed = open.window.inspectorItem.isCollapsed
        await open.close()

        // Assert
        #expect(collapsed == false)
        #expect(open.scene.milestones.milestones.contains(.navigated(.profile(open.account.key, AppScene.alice))))
    }

    /// An own text message of the shown room.
    static func own(_ id: String, body: String, at timestamp: Int64 = 1_700_000_100_000) -> SceneMessage {
        SceneMessage.ownText(id, in: try! RoomId("!room0:fabric.test"), body: body, at: timestamp)
    }

    /// Whether `item` is an own message.
    static func isOwnMessage(_ item: TimelineItem) -> Bool {
        guard case .message(let message) = item.content else {
            return false
        }
        return message.header.authorship == .own
    }
}

extension OpenWindow {
    /// The main timeline of the shown room.
    var timelineKey: TimelineKey {
        window.timeline.model!.key
    }
}
