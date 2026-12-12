import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Foundation
import Testing

/// The account's activity line choices reaching the message list (DESIGN 3.8.8.7): the session reads them before the
/// window opens a conversation, so it opens with its hidden lines already left out, and reads them again at every change
/// of the account's data, so the open conversation follows a choice made now, in Settings, in the sheet or on another
/// Mac, without reopening and without asking the server for anything. Weaker oracle: the homeserver is the scripted
/// wire, whose account data is kept as a spec-following server keeps it (`keepAccountData`).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ActivityLinesWiringTests {
    /// Every account-data path of the account.
    nonisolated static let accountData = "/_matrix/client/v3/user/@me:fabric.test/"
    /// The global document's path.
    nonisolated static let globalPath = "/_matrix/client/v3/user/@me:fabric.test/account_data/app.fabric.activity_lines"
    /// Who joins the conversation.
    nonisolated static let carol = try! UserId("@carol:fabric.test")

    /// Carol's join into the first room, after its messages.
    nonisolated static func join() throws -> SceneMessage {
        SceneMessage(
            room: try RoomId("!room0:fabric.test"), id: "$carol-join:fabric.test", type: "m.room.member", content: #"{"membership":"join"}"#,
            timestamp: 1_700_000_200_000, sender: carol, stateKey: carol.rawValue)
    }

    /// A conversation whose Settings already hide joins opens without Carol's join, from its first rows.
    @Test func conversationOpensWithItsHiddenLinesAlreadyLeftOut() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2, extra: [try Self.join()]) { scene, account in
            try await scene.syncGlobalAccountData(type: "app.fabric.activity_lines", content: #"{"v":1,"kinds":{"joins_and_leaves":"hide"}}"#, in: account.key)
        }
        let room = open.rooms[0]

        // Act
        try await open.showRoomWithRows(room)
        let everShown = open.window.timeline.statistics.applications
        let joinShown = Self.showsJoin(open.window)
        let visibility = Self.shownModel(open)?.visibility
        await open.close()

        // Assert
        #expect(everShown > 0)
        #expect(!joinShown)
        #expect(visibility == ActivityLineVisibility(hidden: [.joinsAndLeaves, .pins, .deletedMessages]))
    }

    /// The session's choices start from the read made before the session exists: before any later read, a conversation
    /// already leaves out what Settings hide, so the first model the window builds opens without those lines.
    @Test func theFirstReadIsWhatTheFirstConversationOpensWith() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2) { scene, account in
            try await scene.syncGlobalAccountData(type: "app.fabric.activity_lines", content: #"{"v":1,"kinds":{"joins_and_leaves":"hide"}}"#, in: account.key)
        }
        let surface = open.session.surface
        let first = await SessionActivityLines.firstRead(surface.readers)

        // Act
        let lines = SessionActivityLines(readers: surface.readers, feed: surface.feed, tasks: ModelTasks(), first: first)
        let visibility = lines.visibility(of: open.rooms[0])
        await open.close()

        // Assert
        #expect(visibility == ActivityLineVisibility(hidden: [.joinsAndLeaves, .pins, .deletedMessages]))
    }

    /// The open conversation follows the account's choice: hiding joins in Settings takes Carol's join out at once, while
    /// the server has not answered the write (the choice is this Mac's pending edit), and showing them again brings it
    /// back; the window asks the server for no history to do either.
    @Test func openConversationFollowsAChoiceWithoutReopeningOrAskingTheServer() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2, extra: [try Self.join()]) { scene, _ in
            scene.transport.keepAccountData(.read, pathPrefix: Self.accountData)
            scene.transport.hold(.put, Self.globalPath)
        }
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        await open.scene.settle { Self.showsJoin(open.window) }
        let model = try #require(Self.shownModel(open))
        let backend = open.session.surface.activityLines
        let historyBefore = open.scene.transport.paths(.get, prefix: "/_matrix/client/v3/rooms/").count

        // Act
        _ = await backend.set(.joinsAndLeaves, to: .hide, capabilities: .member)
        await open.scene.settle { !Self.showsJoin(open.window) }
        let hidden = model.visibility
        let sameModel = Self.shownModel(open) === model
        _ = await backend.set(.joinsAndLeaves, to: .show, capabilities: .member)
        await open.scene.settle { Self.showsJoin(open.window) }
        let shownAgain = model.visibility
        let historyAfter = open.scene.transport.paths(.get, prefix: "/_matrix/client/v3/rooms/").count
        await open.close()

        // Assert
        #expect(hidden == ActivityLineVisibility(hidden: [.joinsAndLeaves, .pins, .deletedMessages]))
        #expect(sameModel)
        #expect(shownAgain == ActivityLineVisibility(hidden: [.pins, .deletedMessages]))
        #expect(historyAfter == historyBefore)
    }

    /// A choice made on another Mac arrives through sync and reaches the open conversation: a room document that always
    /// hides joins, stored as a sync delivers it, takes Carol's join out of the open conversation.
    @Test func anotherMacsChoiceReachesTheOpenConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 2, extra: [try Self.join()])
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        await open.scene.settle { Self.showsJoin(open.window) }

        open.scene.transport.hold(.get, Self.syncPath)

        // Act
        open.scene.transport.answerOnce(.get, Self.syncPath, status: 200, body: Self.syncWithRoomChoice(room))
        await open.scene.settle { !Self.showsJoin(open.window) }
        let visibility = Self.shownModel(open)?.visibility
        await open.close()

        // Assert
        #expect(visibility == ActivityLineVisibility(hidden: [.joinsAndLeaves, .pins, .deletedMessages]))
    }

    /// The path of every `/sync` request.
    nonisolated static let syncPath = "/_matrix/client/v3/sync"

    /// A `/sync` answer whose room account data for `room` is a document that always hides joins, as another Mac of the
    /// account wrote it.
    nonisolated static func syncWithRoomChoice(_ room: RoomId) -> String {
        let document = #"{"type":"app.fabric.activity_lines","content":{"v":1,"kinds":{"joins_and_leaves":"always_hide"}}}"#
        return #"{"next_batch":"s9","rooms":{"join":{""# + room.rawValue + #"":{"account_data":{"events":["# + document + "]}}}}}"
    }

    /// Whether the window's message list draws a membership line or a folded run.
    static func showsJoin(_ window: MainWindowController) -> Bool {
        window.timeline.displayed.contains { item in
            switch item.content {
            case .stateChange, .collapsedRun: true
            default: false
            }
        }
    }

    /// The model of the conversation the session shows.
    static func shownModel(_ open: OpenWindow) -> TimelineModel? {
        if case .room(_, let model, _) = open.session.shown { model } else { nil }
    }
}
