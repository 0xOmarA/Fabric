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
        await open.scene.settle { open.window.statistics.unresolvedLinks == 1 }
        await open.close()

        // Assert
        #expect(open.scene.prompts.informations == [AppCopy.aliasUnknown])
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
