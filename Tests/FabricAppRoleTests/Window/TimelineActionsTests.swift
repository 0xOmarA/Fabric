import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRichText
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Testing

@testable import FabricPresentation

/// The timeline's row actions and the links a message carries, composed over the production window (ES 1.8.2, 1.8.5):
/// each action does what its name says through the shown account (its commands read back from the store as the intents
/// the owner imported), and each link opens what it names.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineActionsTests {
    /// Up in an empty composer offers the newest own message for editing, not another member's later one, with the
    /// mentions it already makes (so an edit from Up pings only the users it adds).
    @Test func upInAnEmptyComposerOffersTheNewestOwnMessage() async throws {
        // Arrange
        let messages = [
            Self.own("$own1:fabric.test", body: "first", at: 1_700_000_100_000),
            Self.ownMentioningAlice("$own2:fabric.test", body: "second", at: 1_700_000_101_000),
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
        #expect(message.mentions == DocumentMentions(users: [AppScene.alice], room: .absent))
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

    /// Delete on an own message follows the room's power rules (DC 9.7, `redaction.yaml`): offered where the account's
    /// level reaches the `m.room.redaction` event level, absent in a room whose `events` raises that level above it,
    /// while Reply stays.
    @Test(arguments: [(#"{"events":{"m.room.redaction":50}}"#, false), (#"{"events":{"m.room.redaction":0}}"#, true)])
    func deleteOnAnOwnMessageFollowsTheRedactionEventLevel(_ levels: String, offered: Bool) async throws {
        // Arrange
        let power = SceneState(type: "m.room.power_levels", content: levels)
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.own("$own:fabric.test", body: "mine")], state: [0: [power]])
        try await open.showRoomWithRows(open.rooms[0])

        // Act
        let actions = open.rowActions { Self.isOwnMessage($0) }
        await open.close()

        // Assert
        #expect(actions.contains(TimelineRowAction.delete.title) == offered)
        #expect(actions.contains(TimelineRowAction.reply.title))
    }

    /// Delete follows a power-levels change while the room stays shown: once the account's sync runs incrementally,
    /// sync delivers an `m.room.power_levels` that raises the `m.room.redaction` level above the account (Delete leaves
    /// the shown row) or lowers it to the account's level (Delete joins it), with no timeline event, so the rows stay as
    /// they are and only the reconfiguration of every row on a changed room capability (ES 1.8.5) brings the own row's
    /// actions up to date.
    @Test(arguments: [
        PowerChange(stored: #"{"events":{"m.room.redaction":0}}"#, synced: #"{"events":{"m.room.redaction":50}}"#, offeredBefore: true),
        PowerChange(stored: #"{"events":{"m.room.redaction":50}}"#, synced: #"{"events":{"m.room.redaction":0}}"#, offeredBefore: false),
    ])
    func deleteOnAShownOwnMessageFollowsAPowerLevelsChange(_ change: PowerChange) async throws {
        // Arrange
        let power = SceneState(type: "m.room.power_levels", content: change.stored)
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.own("$own:fabric.test", body: "mine")], state: [0: [power]]) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: #"{"next_batch":"s1"}"#)
        }
        try await open.showRoomWithRows(open.rooms[0])
        let before = open.rowActions { Self.isOwnMessage($0) }
        await open.scene.settle { open.scene.transport.requests(.get, Self.syncPath).contains { $0.query("since") == "s1" } }

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.powerLevelsResponse(change.synced, in: open.rooms[0]))
        await open.scene.settle { Self.ownRedactionAllowed(open.window.timeline.shownRoomCapabilities) == !change.offeredBefore }
        let after = open.rowActions { Self.isOwnMessage($0) }
        await open.close()

        // Assert
        #expect(before.contains(TimelineRowAction.delete.title) == change.offeredBefore)
        #expect(after.contains(TimelineRowAction.delete.title) == !change.offeredBefore)
        #expect(after.contains(TimelineRowAction.reply.title))
    }

    /// A moderator (power 50, the default `redact` level) may remove another member's message: the room's capabilities
    /// say so, `RoomActions.redact` with a reason queues `sync.redact` carrying it, and the request the owner sends is
    /// `PUT /rooms/{roomId}/redact/{eventId}/{txnId}` with that `reason` in its body (`redaction.yaml`). The wait for the
    /// request also ends once the redaction left pending without it (a failed one's row is removed), so a redaction that
    /// fails before its request fails the test at once.
    @Test func aModeratorsRemovalOfAnotherMembersMessageSendsItsReason() async throws {
        // Arrange
        let moderator = SceneState(type: "m.room.power_levels", content: #"{"users":{"@me:fabric.test":50,"@alice:fabric.test":100}}"#)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, state: [0: [moderator]])
        try await open.showRoomWithRows(open.rooms[0])
        let rights = open.window.timeline.model?.roomCapabilities.current.redact(.others)
        let target = try EventId("$m0-0:fabric.test")
        let prefix = "/_matrix/client/v3/rooms/!room0:fabric.test/redact/$m0-0:fabric.test/"
        let transport = open.scene.transport

        // Act
        try await open.session.actions.redact(target, in: open.rooms[0], reason: .stated("Spam"))
        let queued = try await open.payloads(of: RedactKind.self, count: 1, orOnceEnded: {})
        guard !queued.isEmpty else {
            Issue.record("the removal queued no sync.redact")
            await open.close()
            return
        }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await open.scene.settle { !transport.requests(.put, under: prefix).isEmpty } }
            group.addTask {
                _ = try? await open.scene.waitForIntentStates(RedactKind.id.rawValue, of: open.account.key, feed: open.session.surface.feed) { states in
                    !states.contains(IntentState.pending.rawValue)
                }
            }
            await group.next()
            group.cancelAll()
        }
        let sent = transport.requests(.put, under: prefix).first.flatMap { try? JSONDocument.parse($0.body).root.decode(String.self, at: "reason") }
        await open.close()

        // Assert
        #expect(rights == .allowed)
        #expect(queued.map(\.reason) == [.stated("Spam")])
        #expect(queued.map(\.target) == [.event(target)])
        #expect(sent == "Spam")
    }

    /// View Source opens a window with the event's JSON exactly as the store holds it.
    @Test func viewSourceShowsTheStoredJSONOfTheEvent() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { if case .message = $0.content { true } else { false } })

        // Act
        open.window.pane.perform(.viewSource, on: row, in: open.timelineKey)
        await open.commandsSettled()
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
        await open.commandsSettled()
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
        let link = LinkResolution.destination(.link(open.account.key, RoomLink(room: .alias(try RoomAlias("#team:fabric.test")), event: event, via: [], intent: .open)))

        let mark = LinkMark(open)

        // Act
        open.window.pane.navigate(link)
        await RoomLinksCompositionTests.settle(open, since: mark, expecting: .event(open.account.key, open.rooms[0], event)) {
            open.scene.milestones.milestones.contains(.eventShown(room: open.rooms[0], event: event))
        }
        await open.close()

        // Assert
        #expect(open.scene.milestones.milestones.contains(.navigated(.event(open.account.key, open.rooms[0], event))))
    }

    /// An alias the server cannot resolve tells the user so instead of doing nothing.
    @Test func unresolvedAliasTellsTheUser() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.get, "/_matrix/client/v3/directory/room/#gone:fabric.test", status: 404, body: #"{"errcode":"M_NOT_FOUND","error":"no"}"#)

        // Act
        open.window.navigate(to: .room(open.account.key, .alias(try RoomAlias("#gone:fabric.test")), via: []))
        await open.commandsSettled()
        await open.close()

        // Assert
        #expect(open.window.statistics.unresolvedLinks == 1)
        #expect(open.scene.prompts.informations == [AppCopy.aliasUnknown])
    }

    /// Edit on an own message opens its edit in place, loaded with its text as an edit of it carrying the mentions it
    /// already makes (so the edit pings only users it adds), and sending a changed text records exactly one room event
    /// that replaces the message.
    @Test func editLoadsTheOwnMessageAndItsSendRecordsOneReplacementOfIt() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, extra: [Self.ownMentioningAlice("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let row = try #require(bench.window.timeline.displayed.first { Self.isOwnMessage($0) })
        let before = try await bench.commandKinds()

        // Act
        bench.window.pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let composer = try #require(bench.window.pane.inlineEditor?.composer)
        let loaded = composer.textView.string
        let mode = composer.replyState
        let editMode = composer.model.mode
        composer.textView.insertText(" sharp", replacementRange: NSRange(location: loaded.utf16.count, length: 0))
        composer.send()
        await bench.scene.settled { await composer.sendsSettled() }
        let rest = await bench.scene.rest()
        let kinds = try await bench.commandKinds()
        let sends = try await bench.commands(of: SendRoomEventCommand.self)
        await bench.close()

        // Assert
        #expect(loaded == "see you at nine")
        #expect(mode == .replyingOrEditing)
        #expect(editMode == .edit(try EventId("$own:fabric.test"), mentions: DocumentMentions(users: [AppScene.alice], room: .absent)))
        #expect(rest == .resting)
        #expect(kinds == before + [SendRoomEventCommand.kind.rawValue])
        let edit = try #require(sends.first)
        #expect(sends.count == 1)
        #expect(edit.room == bench.open.rooms[0])
        #expect(edit.content["m.relates_to"] == ["rel_type": "m.replace", "event_id": "$own:fabric.test"])
        #expect(QueuedContents.member("body", of: edit.content["m.new_content"]) == "see you at nine sharp")
    }

    /// An edit in place opened from the test's own task, as a menu, a click or a key opens one outside any task of the
    /// window, sends as work of the window's clock: with the scene at rest, Send makes the scene's activity busy at once,
    /// so a rest waits for the send. Counted in the activity of whichever task built the editor, the send ran outside
    /// it, and the scene could declare rest while the send was still on its way (the edit tests' rest before the sent
    /// edit's outcome).
    @Test func anEditInPlacesSendIsWorkOfTheWindowsClockWhoeverOpenedTheEdit() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, extra: [Self.ownMentioningAlice("$own:fabric.test", body: "see you at nine")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let row = try #require(bench.window.timeline.displayed.first { Self.isOwnMessage($0) })
        bench.window.pane.perform(.edit, on: row, in: bench.open.timelineKey)
        let composer = try #require(bench.window.pane.inlineEditor?.composer)
        composer.textView.insertText(" sharp", replacementRange: NSRange(location: composer.textView.string.utf16.count, length: 0))
        let rest = await bench.scene.rest()
        let busyAtRest = bench.scene.time.activity.snapshot?.busy

        // Act
        composer.send()
        let busyAtSend = bench.scene.time.activity.snapshot?.busy
        await bench.scene.settled { await composer.sendsSettled() }
        await bench.close()

        // Assert
        #expect(rest == .resting)
        #expect(busyAtRest == 0)
        #expect((busyAtSend ?? 0) > 0)
    }

    /// The edit chain through the production composition, owner included: an own message mentions Alice, the user edits
    /// it from the row's Edit to mention Alice and Bob and sends, and the one outgoing item the owner imports carries an
    /// outer `m.mentions` of Bob alone and both users in `m.new_content`, so only the added user is pinged (spec "Edits
    /// of events with mentions").
    @Test func editChainThroughTheCompositionPingsOnlyTheAddedUser() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.ownMentioningAlice("$own:fabric.test", body: "see you at nine")])
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { Self.isOwnMessage($0) })
        let edited = RichDocument(blocks: [
            .paragraph([
                .mention(.user(AppScene.alice), [.text("Alice")]), .text(" and "), .mention(.user(Self.bob), [.text("Bob")]), .text(" see you at nine"),
            ])
        ])
        let readers = try open.scene.readers(of: open.account.key)
        let queued: @Sendable () async -> [JSONObject]? = {
            try? await readers.read { snapshot throws(StoreFailure) in try QueuedContents.read(in: snapshot) }.value
        }

        // Act
        open.window.pane.perform(.edit, on: row, in: open.timelineKey)
        let composer = try #require(open.window.pane.inlineEditor?.composer)
        composer.textView.setDocument(edited)
        composer.send()
        await open.scene.settled { await composer.sendsSettled() }
        _ = await open.scene.committed(feed: open.session.surface.feed) { () async -> [JSONObject]? in
            guard let contents = await queued(), contents.contains(where: { $0["m.new_content"] != nil }) else {
                return nil
            }
            return contents
        }
        let rest = await open.scene.rest()
        let contents = await queued() ?? []
        await open.close()

        // Assert
        #expect(rest == .resting)
        #expect(contents.count == 1)
        let edit = try #require(contents.first)
        #expect(edit["m.relates_to"] == ["rel_type": "m.replace", "event_id": "$own:fabric.test"])
        #expect(edit["m.mentions"] == ["user_ids": ["@bob:fabric.test"]])
        #expect(QueuedContents.member("m.mentions", of: edit["m.new_content"]) == ["user_ids": ["@alice:fabric.test", "@bob:fabric.test"]])
    }

    /// Delete asks first: a cancelled question records nothing, with the composition at rest afterwards so nothing was
    /// still on its way, and a confirmed one records exactly one redaction, of the message, with no reason.
    @Test func deleteQueuesNoRedactionOnCancelAndExactlyOneOnConfirm() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, extra: [Self.own("$own:fabric.test", body: "oops")])
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let row = try #require(bench.window.timeline.displayed.first { Self.isOwnMessage($0) })
        let before = try await bench.commandKinds()
        bench.scene.prompts.confirmation = .cancelled
        bench.window.pane.perform(.delete, on: row, in: bench.open.timelineKey)
        let restAfterCancel = await bench.scene.rest()
        let afterCancel = try await bench.commandKinds()

        // Act
        bench.scene.prompts.confirmation = .confirmed
        bench.window.pane.perform(.delete, on: row, in: bench.open.timelineKey)
        let restAfterConfirm = await bench.scene.rest()
        let afterConfirm = try await bench.commandKinds()
        let redactions = try await bench.commands(of: RedactCommand.self)
        await bench.close()

        // Assert
        #expect(bench.scene.prompts.confirmations.map(\.confirmTitle) == [AppCopy.deleteConfirm, AppCopy.deleteConfirm])
        #expect(restAfterCancel == .resting)
        #expect(afterCancel == before)
        #expect(restAfterConfirm == .resting)
        #expect(afterConfirm == before + [RedactCommand.kind.rawValue])
        #expect(redactions.map(\.room) == [bench.open.rooms[0]])
        #expect(redactions.map(\.target) == [.event(try EventId("$own:fabric.test"))])
        #expect(redactions.map(\.reason) == [StatedReason.none])
    }

    /// A link to a room the account has not joined is resolved by the server and opens the room's preview with no
    /// question (DESIGN.md 3.15.4); nothing is joined until the preview's Join, which queues exactly one join of the room
    /// the alias names, through the server the answer lists.
    @Test func linkToARoomNotJoinedOpensItsPreviewAndJoinsTheResolvedRoomOnlyFromIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        await open.waitUntilOwned()
        open.scene.transport.answer(
            .get, "/_matrix/client/v3/directory/room/#elsewhere:fabric.test", status: 200, body: #"{"room_id":"!elsewhere:fabric.test","servers":["fabric.test"]}"#)
        open.scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.15"]}"#)
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/room_summary/!elsewhere:fabric.test", status: 200,
            body: #"{"room_id":"!elsewhere:fabric.test","name":"Elsewhere","num_joined_members":3,"world_readable":false,"guest_can_join":false,"join_rule":"public"}"#)
        let link = Destination.room(open.account.key, .alias(try RoomAlias("#elsewhere:fabric.test")), via: [])
        open.window.navigate(to: link)
        let restAfterOpening = await open.scene.rest()
        let joinsBeforeJoin = try await open.payloads(of: MembershipKind.self, count: Int.max, orOnceEnded: {})
        let preview = open.window.form?.window.contentViewController as? RoomPreviewPageController

        // Act
        preview?.actionButton.performClick(nil)
        let restAfterJoin = await open.scene.rest()
        let joins = try await open.payloads(of: MembershipKind.self, count: Int.max, orOnceEnded: {})
        await open.close()

        // Assert
        #expect(open.scene.prompts.confirmations.isEmpty)
        #expect(restAfterOpening == .resting)
        #expect(preview?.shownLines.first == "Elsewhere")
        #expect(preview?.actionButton.isHidden == false)
        #expect(joinsBeforeJoin.isEmpty)
        #expect(restAfterJoin == .resting)
        #expect(joins.map(\.room) == [try RoomId("!elsewhere:fabric.test")])
        #expect(joins.map(\.action) == [.join(via: [try ServerName("fabric.test")])])
    }

    /// A user link shows the user's person page in the profile panel, and its Message closes the panel and opens the
    /// New Message draft with that user, recording nothing: the chat is created only by the first message.
    @Test func userLinkShowsTheProfileWhoseMessageButtonOpensTheDraftAndRecordsNothing() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1)
        let before = try await bench.commandKinds()

        // Act
        bench.window.navigate(to: .user(bench.open.account.key, AppScene.alice))
        await bench.scene.settle { bench.window.inspector.content == .profile(AppScene.alice) }
        #expect(PersonPanelProbe.content(in: bench.window)?.userID == AppScene.alice.rawValue)
        let collapsed = bench.window.inspectorItem.isCollapsed
        PersonPanelProbe.pressMessage(in: bench.window)
        await bench.scene.settle { bench.window.newMessage?.pane.people == [AppScene.alice] && bench.window.pane.newConversationComposer != nil }
        let rest = await bench.scene.rest()
        let closed = bench.window.details.form
        let kinds = try await bench.commandKinds()
        let chats = try await bench.commands(of: OpenDMCommand.self)
        await bench.close()

        // Assert
        #expect(collapsed == false)
        #expect(closed == DetailsForm.none)
        #expect(bench.scene.milestones.milestones.contains(.navigated(.profile(bench.open.account.key, AppScene.alice))))
        #expect(rest == .resting)
        #expect(kinds == before)
        #expect(chats.isEmpty)
    }

    /// An own text message of the shown room.
    static func own(_ id: String, body: String, at timestamp: Int64 = 1_700_000_100_000) -> SceneMessage {
        SceneMessage.ownText(id, in: try! RoomId("!room0:fabric.test"), body: body, at: timestamp)
    }

    /// A member an edit adds to a message's mentions.
    static let bob = try! UserId("@bob:fabric.test")

    /// An own text message whose `m.mentions` names Alice.
    static func ownMentioningAlice(_ id: String, body: String, at timestamp: Int64 = 1_700_000_100_000) -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: id, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"\#(body)","m.mentions":{"user_ids":["\#(AppScene.alice.rawValue)"]}}"#,
            timestamp: timestamp, sender: AppScene.me)
    }

    /// Try Again and Delete Message on a message the server never answered reach the account's queue through the window
    /// (DESIGN 3.12.3): one retry, then one cancel, each of the row's transaction in the shown room, with the
    /// composition at rest after each.
    @Test func unsentMessageFixesQueueARetryAndACancelOfItsTransaction() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, messages: 1)
        try await bench.open.showRoomWithRows(bench.open.rooms[0])
        let transaction = try TransactionId("unsent-1")
        let echo = OutgoingEchoItem(transaction: transaction, kind: .message, body: UserText("hi"), phase: .failed(.noAnswer), queue: .failed(.gaveUp))
        let row = TimelineItem(id: .item(.outgoing(transaction)), content: .outgoing(echo))
        let before = try await bench.commandKinds()

        // Act
        bench.window.pane.perform(.tryAgain, on: row, in: bench.open.timelineKey)
        let restAfterRetry = await bench.scene.rest()
        bench.window.pane.perform(.deleteUnsent, on: row, in: bench.open.timelineKey)
        let restAfterDelete = await bench.scene.rest()
        let after = try await bench.commandKinds()
        let retries = try await bench.commands(of: RetryOutgoingCommand.self)
        let cancels = try await bench.commands(of: CancelOutgoingCommand.self)
        await bench.close()

        // Assert
        #expect(restAfterRetry == .resting && restAfterDelete == .resting)
        #expect(after == before + [RetryOutgoingCommand.kind.rawValue, CancelOutgoingCommand.kind.rawValue])
        #expect(retries.map(\.item) == [transaction] && retries.map(\.room) == [bench.open.rooms[0]])
        #expect(cancels.map(\.item) == [transaction] && cancels.map(\.room) == [bench.open.rooms[0]])
    }

    /// Whether `item` is an own message.
    static func isOwnMessage(_ item: TimelineItem) -> Bool {
        guard case .message(let message) = item.content else {
            return false
        }
        return message.header.authorship == .own
    }

    /// The path of every `/sync` request, as the wire sees it.
    static let syncPath = "/_matrix/client/v3/sync"

    /// A `/sync` answer whose `room` state gains an `m.room.power_levels` from Alice with `content` (JSON text), and
    /// whose timeline is empty, so no row of the shown timeline changes.
    static func powerLevelsResponse(_ content: String, in room: RoomId) -> String {
        let power =
            #"{"event_id":"$power-change:fabric.test","type":"m.room.power_levels","state_key":"","sender":"\#(AppScene.alice.rawValue)","origin_server_ts":1700000500000,"content":\#(content)}"#
        return #"{"next_batch":"s2","rooms":{"join":{"\#(room.rawValue)":{"state":{"events":[\#(power)]},"timeline":{"events":[],"limited":false}}}}}"#
    }

    /// Whether the shown rows' room capabilities let the account redact its own events: `nil` until the room's rules
    /// are read or while the answer is not known.
    static func ownRedactionAllowed(_ room: RowRoomCapabilities) -> Bool? {
        guard case .read(let capabilities) = room else {
            return nil
        }
        switch capabilities.redact(.own) {
        case .allowed: return true
        case .denied: return false
        case .unknown: return nil
        }
    }
}

/// A power-levels change a shown room receives: the `m.room.power_levels` content stored at launch, the one sync
/// delivers while the room is shown, and whether Delete is offered on an own message before the change (it is offered
/// the other way after it).
struct PowerChange: Sendable, CustomTestStringConvertible {
    /// The stored content, as JSON text.
    let stored: String
    /// The synced content, as JSON text.
    let synced: String
    /// Whether the stored content lets the account delete its own messages.
    let offeredBefore: Bool

    /// The direction of the change, for the test's name.
    var testDescription: String {
        offeredBefore ? "redaction level raised above the account" : "redaction level lowered to the account"
    }
}

extension OpenWindow {
    /// The main timeline of the shown room.
    var timelineKey: TimelineKey {
        window.timeline.model!.key
    }
}

/// The plaintext contents of the store's outgoing items, oldest first, unsealed as DC reads them.
enum QueuedContents: StoreQuery {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One item's transaction and sealed content.
    typealias Row = QueuedContentRow

    /// The SQL.
    var sql: StaticString { "SELECT txn_id, content FROM outgoing ORDER BY lane_seq" }
    /// `sync`.
    var module: SchemaModuleID { .sync }

    /// The content objects of every outgoing item in `snapshot`.
    static func read(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [JSONObject] {
        var contents: [JSONObject] = []
        for row in try snapshot.query(QueuedContents.all, NoBindings()) {
            let bytes = try snapshot.unseal(row.content, column: OutgoingContentSealing.column, rowKey: Array(row.transaction.utf8))
            guard let document = try? JSONDocument.parse(bytes), case .object(let object) = try? document.root.value() else {
                throw .corruptRow(RowLocation(module: .sync, column: "outgoing.content", defect: .undecodableJSON))
            }
            contents.append(object)
        }
        return contents
    }

    /// The member `key` of `value` when it is an object.
    static func member(_ key: JSONKey, of value: JSONValue?) -> JSONValue? {
        if case .object(let object)? = value { object[key] } else { nil }
    }
}

/// One outgoing item's transaction ID and sealed content.
struct QueuedContentRow: Sendable, SQLRowDecodable {
    /// The transaction ID, the sealing row key.
    let transaction: String
    /// The sealed plaintext content.
    let content: SealedBlob

    /// Decodes `txn_id, content`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        transaction = try row.text(0)
        content = SealedBlob(bytes: try row.blob(1))
    }
}
