import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The ways into a thread from outside the conversation, through the production composition (DESIGN.md 3.8.6, 3.9): a
/// thread notification, a search result in a thread and a permalink to a thread reply each open the thread card at the
/// reply beside the conversation, which keeps its main timeline; a Threads list left open after choosing another
/// conversation opens its thread beside its own room; Show Original that cannot reach its event in the card says so.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadCardNavigationCompositionTests {
    /// The thread's root.
    nonisolated static let root = ThreadCardCompositionTests.root
    /// The thread's reply.
    nonisolated static let reply = ThreadCardCompositionTests.reply

    /// Launches over the thread's room and another, and shows the other one.
    static func launchShowingTheOtherRoom() async throws -> OpenWindow {
        let open = try await ThreadCardCompositionTests.launch()
        await open.openRoom(open.rooms[1])
        return open
    }

    /// Opens `target` in `open`'s window, then returns once the card shows the reply selected, or the scene settled
    /// without it, and closes the window: whether the card is open, the reply selected in it, and the conversation's room
    /// and timeline.
    static func navigate(_ open: OpenWindow, to target: Destination) async -> (opened: Bool, selected: TimelineRowID?, room: RoomId?, thread: ThreadSelection?) {
        let window = open.window
        let card = window.threadCard.timeline
        await open.scene.settled { window.navigate(to: target) }
        await open.scene.settle {
            ThreadCardCompositionTests.cardIsOpen(open) && card.displayed.indices.contains(card.table.selectedRow)
        }
        let selected = card.displayed.indices.contains(card.table.selectedRow) ? card.displayed[card.table.selectedRow].id : nil
        let result = (ThreadCardCompositionTests.cardIsOpen(open), selected, window.timeline.model?.room, window.timeline.model?.thread)
        await open.close()
        return result
    }

    /// A notification of a thread reply opens the thread card at the reply; the conversation shows the room's main
    /// timeline, never the thread.
    @Test func threadNotificationOpensTheThreadCard() async throws {
        // Arrange
        let open = try await Self.launchShowingTheOtherRoom()

        // Act
        let shown = await Self.navigate(open, to: .event(open.account.key, open.rooms[0], Self.reply, .thread(root: Self.root)))

        // Assert
        #expect(shown.opened)
        #expect(shown.selected == .item(.event(Self.reply)))
        #expect(shown.thread == .main)
    }

    /// A search result names its event without its thread: the store places it in the thread, so the card opens at it.
    @Test func searchResultInAThreadOpensTheThreadCard() async throws {
        // Arrange
        let open = try await Self.launchShowingTheOtherRoom()

        // Act
        let shown = await Self.navigate(open, to: .event(open.account.key, open.rooms[0], Self.reply, .main))

        // Assert
        #expect(shown.opened)
        #expect(shown.selected == .item(.event(Self.reply)))
        #expect(shown.thread == .main)
    }

    /// A permalink to a thread reply opens the thread card at the reply, not the main timeline where it is hidden.
    @Test func permalinkToThreadReplyOpensTheThreadCard() async throws {
        // Arrange
        let open = try await Self.launchShowingTheOtherRoom()
        let link = RoomLink(room: .room(open.rooms[0]), event: Self.reply, via: [], intent: .open)

        // Act
        let shown = await Self.navigate(open, to: .link(open.account.key, link))

        // Assert
        #expect(shown.opened)
        #expect(shown.selected == .item(.event(Self.reply)))
        #expect(shown.room == ThreadCardEntryCompositionTests.room)
        #expect(shown.thread == .main)
    }

    /// A permalink to a thread reply the store does not hold: once `/context` placed it, the store knows it is in the
    /// thread, and the card opens on the thread while the conversation keeps the main timeline.
    @Test func permalinkToAnUnstoredThreadReplyOpensTheThreadCard() async throws {
        // Arrange
        let late = try EventId("$late:fabric.test")
        let open = try await ThreadCardCompositionTests.launch()
        let room = open.rooms[0]
        open.scene.transport.answer(.get, "/_matrix/client/v3/rooms/\(room.rawValue)/context/\(late.rawValue)", status: 200, body: Self.lateContext)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[1])
        let window = open.window

        // Act
        await open.scene.settled { window.navigate(to: .link(open.account.key, RoomLink(room: .room(room), event: late, via: [], intent: .open))) }
        await open.scene.settle { ThreadCardCompositionTests.cardIsOpen(open) }
        let opened = ThreadCardCompositionTests.cardIsOpen(open)
        let thread = window.timeline.model?.thread
        let shownRoom = window.timeline.model?.room
        await open.close()

        // Assert
        #expect(opened)
        #expect(thread == .main)
        #expect(shownRoom == room)
    }

    /// The Threads list of the first room stays in the right card after the second room is chosen; choosing its thread
    /// shows the first room again with the card beside it, named for the first room, never under the second's name.
    @Test func threadsListOfAnotherRoomOpensItsThreadBesideItsOwnRoom() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.header.content != nil }
        let firstName = try #require(window.header.content?.name)
        window.perform(.threads)
        let list = try #require(window.inspector.shown as? ThreadListViewController)
        await open.scene.settle { list.displayed.contains { $0.id == Self.root } }
        let index = try #require(list.displayed.firstIndex { $0.id == Self.root })
        await open.openRoom(open.rooms[1])
        await open.scene.settle { window.header.content?.name != firstName }
        let secondName = window.header.content?.name

        // Act
        await open.scene.settled { list.table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false) }
        await open.scene.settle { ThreadCardCompositionTests.cardIsOpen(open) && window.threadCard.content?.roomName == firstName }
        let opened = ThreadCardCompositionTests.cardIsOpen(open)
        let shownRoom = window.session?.shownRoom
        let cardName = window.threadCard.content?.roomName
        await open.close()

        // Assert
        #expect(secondName != firstName)
        #expect(opened)
        #expect(shownRoom == open.rooms[0])
        #expect(cardName == firstName)
    }

    /// Show Original in the card for an event its thread does not hold: the card reads back to the thread's start (the
    /// server has no older replies), then stops looking and the window says the message could not be found, once.
    @Test func originalTheCardCannotReachIsReported() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        let room = open.rooms[0]
        open.scene.transport.answer(.get, "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(Self.root.rawValue)", status: 200, body: #"{"chunk":[]}"#)
        await open.waitUntilOwned()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let card = open.window.threadCard.timeline

        // Act
        await open.scene.settled { card.showOriginal(try! EventId("$elsewhere:fabric.test")) }
        await open.scene.settle { card.pendingOriginal == nil }
        let pending = card.pendingOriginal
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(pending == nil)
        #expect(told == [AppCopy.originalUnreachable])
    }

    /// A notification of a reply in a thread the store holds no order for (DC 8.5 "First open": the reply came only
    /// through `/relations`): the card's first read shows nothing stored while the thread's first open fetches the reply,
    /// so the card waits for it and selects it, and the window never says the message could not be found. The stream
    /// stands at an earlier owner's sync position, where a first open seeds the thread's order.
    @Test func notificationOfAnUnorderedThreadSelectsTheReply() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let root = SceneMessage.text(Self.root.rawValue, in: room, body: "where should we meet?", at: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 2, extra: [root]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.ignored_user_list", content: #"{"ignored_users":{}}"#, in: account.key)
        }
        open.scene.transport.answer(.get, "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(Self.root.rawValue)", status: 200, body: Self.unorderedReplies)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[1])
        let window = open.window
        let card = window.threadCard.timeline

        // Act
        await open.scene.settled { window.navigate(to: .event(open.account.key, room, Self.reply, .thread(root: Self.root))) }
        await open.scene.settle { card.displayed.indices.contains(card.table.selectedRow) || !open.scene.prompts.informations.isEmpty }
        let selected = card.displayed.indices.contains(card.table.selectedRow) ? card.displayed[card.table.selectedRow].id : nil
        let pending = card.pendingOriginal
        let told = open.scene.prompts.informations
        let fetched = open.scene.transport.requests(.get, "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(Self.root.rawValue)").count
        await open.close()

        // Assert
        #expect(fetched > 0)
        #expect(selected == .item(.event(Self.reply)))
        #expect(pending == nil)
        #expect(told.isEmpty)
    }

    /// Show Original in a card whose thread holds more replies than a window holds, for the oldest reply: the card reads
    /// the thread's newest rows first, then moves its window back through the thread's stored order until it holds the
    /// reply, and selects it; the window never says it could not be found.
    @Test func originalAboveTheCardsNewestRowsIsSelected() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: TimelineRows.maximum.value + 20)
        let window = open.window
        let card = window.threadCard.timeline
        await open.scene.settled { window.openThread(Self.root, in: TimelineKey(account: open.account.key, room: open.rooms[0], thread: .main)) }
        await open.scene.settle { card.displayed.count > 1 }

        // Act
        await open.scene.settled { card.showOriginal(Self.reply) }
        await open.scene.settle { card.pendingOriginal == nil }
        let selected = card.displayed.indices.contains(card.table.selectedRow) ? card.displayed[card.table.selectedRow].id : nil
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(selected == .item(.event(Self.reply)))
        #expect(told.isEmpty)
    }

    /// Show Original in a card whose history fill above its rows fails (the server refuses `/relations`): the card asks
    /// once more for the user's Show Original, and when that fails too the window says the thread could not be loaded,
    /// not that the message could not be found, and stops looking.
    @Test func originalAboveAFailingHistoryFillIsReportedAsNotLoaded() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        let room = open.rooms[0]
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(Self.root.rawValue)", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        await open.waitUntilOwned()
        try await ThreadCardCompositionTests.openFromRepliesBar(open)
        let card = open.window.threadCard.timeline

        // Act
        await open.scene.settled { card.showOriginal(try! EventId("$elsewhere:fabric.test")) }
        await open.scene.settle { card.pendingOriginal == nil }
        let pending = card.pendingOriginal
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(pending == nil)
        #expect(told == [AppCopy.originalNotLoaded])
    }

    /// A notification of a reply in a thread the store holds no order for, whose first open the server refuses: the card
    /// shows nothing stored, and the window says the thread could not be loaded, never that the message is not in it.
    @Test func notificationOfAThreadThatFailsToOpenSaysItCouldNotLoad() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let root = SceneMessage.text(Self.root.rawValue, in: room, body: "where should we meet?", at: 1_700_000_100_000)
        let open = try await OpenWindow.launch(rooms: 2, extra: [root]) { scene, account in
            try await scene.syncGlobalAccountData(type: "m.ignored_user_list", content: #"{"ignored_users":{}}"#, in: account.key)
        }
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(Self.root.rawValue)", status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"No"}"#)
        await open.waitUntilOwned()
        await open.openRoom(open.rooms[1])
        let window = open.window
        let card = window.threadCard.timeline

        // Act
        await open.scene.settled { window.navigate(to: .event(open.account.key, room, Self.reply, .thread(root: Self.root))) }
        await open.scene.settle { !open.scene.prompts.informations.isEmpty }
        let pending = card.pendingOriginal
        let told = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(pending == nil)
        #expect(told == [AppCopy.originalNotLoaded])
    }

    /// The server's `/relations` answer for a thread the store holds no order for: its one reply, and nothing older.
    static let unorderedReplies = #"""
        {"chunk":[{"event_id":"$reply:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1700000200000,"content":{"msgtype":"m.text","body":"reply 0","m.relates_to":{"rel_type":"m.thread",\#
        "event_id":"$root:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$root:fabric.test"}}}}]}
        """#

    /// The server's `/context` answer for a thread reply the store does not hold.
    static let lateContext = #"""
        {"event":{"event_id":"$late:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test",\#
        "origin_server_ts":1700000250000,"content":{"msgtype":"m.text","body":"see you there","m.relates_to":{"rel_type":"m.thread",\#
        "event_id":"$root:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$root:fabric.test"}}}},"events_before":[],\#
        "events_after":[],"start":"late-start","end":"late-end","state":[]}
        """#
}
