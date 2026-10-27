import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRichText
import FabricStore
import FabricSync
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
    /// Edit on an own message loads its text into the composer as an edit of it carrying the mentions it already
    /// makes (so the edit pings only users it adds), and sending it queues the replacement.
    @Test func editLoadsTheOwnMessageIntoTheComposerAndSendsTheReplacement() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.ownMentioningAlice("$own:fabric.test", body: "see you at nine")])
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { Self.isOwnMessage($0) })

        // Act
        open.window.pane.perform(.edit, on: row, in: open.timelineKey)
        let loaded = open.window.pane.composer?.textView.string
        let mode = open.window.pane.composer?.replyState
        let editMode = open.window.pane.composer?.model.mode
        open.window.pane.composer?.send()
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        await open.close()

        // Assert
        #expect(loaded == "see you at nine")
        #expect(mode == .replyingOrEditing)
        #expect(editMode == .edit(try EventId("$own:fabric.test"), mentions: DocumentMentions(users: [AppScene.alice], room: .absent)))
    }

    /// An own message mentions Alice; the user edits it to mention Alice and Bob and sends: the edit the store queues
    /// carries an outer `m.mentions` of Bob alone and both users in `m.new_content`, so only the added user is pinged
    /// (spec "Edits of events with mentions").
    @Test func editAddingAMentionQueuesAnEditThatPingsOnlyTheAddedUser() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.ownMentioningAlice("$own:fabric.test", body: "see you at nine")])
        try await open.showRoomWithRows(open.rooms[0])
        let row = try #require(open.window.timeline.displayed.first { Self.isOwnMessage($0) })
        let composer = try #require(open.window.pane.composer)
        let edited = RichDocument(blocks: [
            .paragraph([
                .mention(.user(AppScene.alice), [.text("Alice")]), .text(" and "), .mention(.user(Self.bob), [.text("Bob")]), .text(" see you at nine"),
            ])
        ])

        // Act
        open.window.pane.perform(.edit, on: row, in: open.timelineKey)
        composer.textView.setDocument(edited)
        composer.send()
        try await open.scene.waitForIntent("sync.sendRoomEvent", of: open.account.key, feed: open.session.surface.feed)
        let queued = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try QueuedContents.read(in: snapshot)
        }
        await open.close()

        // Assert
        let edit = try #require(queued.first { $0["m.new_content"] != nil })
        #expect(edit["m.mentions"] == ["user_ids": ["@bob:fabric.test"]])
        #expect(QueuedContents.member("m.mentions", of: edit["m.new_content"]) == ["user_ids": ["@alice:fabric.test", "@bob:fabric.test"]])
    }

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
    /// `PUT /rooms/{roomId}/redact/{eventId}/{txnId}` with that `reason` in its body (`redaction.yaml`).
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
        let queued = try await open.payloads(of: RedactKind.self, count: 1)
        await open.scene.settle { !transport.requests(.put, under: prefix).isEmpty }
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

    /// A member an edit adds to a message's mentions.
    static let bob = try! UserId("@bob:fabric.test")

    /// An own text message whose `m.mentions` names Alice.
    static func ownMentioningAlice(_ id: String, body: String, at timestamp: Int64 = 1_700_000_100_000) -> SceneMessage {
        SceneMessage(
            room: try! RoomId("!room0:fabric.test"), id: id, type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"\#(body)","m.mentions":{"user_ids":["\#(AppScene.alice.rawValue)"]}}"#,
            timestamp: timestamp, sender: AppScene.me)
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
