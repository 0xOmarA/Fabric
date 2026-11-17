import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import FabricWork
import Foundation
import Synchronization
import Testing

/// Sends held for want of a connection, and a Delete that came too late, in the production app (DESIGN 3.12.2, 3.12.3,
/// 3.28.2): the window's `RoomActions` act as the window does, the composed owner's engine runs on the scene's clock,
/// and the store's reads the sidebar and the Dock make show the outcome.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HeldSendCompositionTests {
    /// A message made offline that waited an hour: the room's send queue reads `failed` (the sidebar's red mark and its
    /// "not delivered"), and the Dock's Not Delivered item opens the message's own row. Before the hold, it read `pending`.
    @Test func aHeldMessageIsNotDeliveredInTheSidebarAndTheDock() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await SendQueueCompositionTests.launch(systemEvents: events)
        let send = SendQueueCompositionTests.message("written offline")
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        let start = open.scene.time.mac.now()
        await open.scene.settle(untilAsync: { (try? await SendQueueCompositionTests.sendQueue(open)) == .pending })
        let waiting = try await SendQueueCompositionTests.sendQueue(open)

        // Act
        await open.scene.time.advance(by: .seconds(3_599))
        await open.scene.settle(untilAsync: { (try? await SendQueueCompositionTests.sendQueue(open)) == .pending })
        let shortOfTheHour = try await SendQueueCompositionTests.sendQueue(open)
        await open.scene.time.advance(by: .seconds(1))
        await open.scene.settle(untilAsync: { (try? await SendQueueCompositionTests.sendQueue(open)) == .failed })
        let elapsed = start.duration(to: open.scene.time.mac.now())
        let queue = try await SendQueueCompositionTests.sendQueue(open)
        let dock = try await DockReads.oldestUndelivered(in: SendQueueCompositionTests.room, readers: open.session.surface.readers)
        await open.close()

        // Assert
        #expect(waiting == .pending)
        #expect(shortOfTheHour == .pending)
        #expect(elapsed >= .seconds(3_600))
        #expect(queue == .failed)
        #expect(dock == DockUndeliveredMessage(target: .item(send.transaction), thread: .main))
    }

    /// A reaction made offline that waited an hour: the room's send queue reads `failed`, and the Dock's Not Delivered item
    /// opens the message the reaction belongs to, whose row carries it.
    @Test func aHeldReactionIsNotDeliveredInTheSidebarAndTheDockOpensItsMessage() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await SendQueueCompositionTests.launch(systemEvents: events)

        // Act
        try await open.session.actions.react(to: SendQueueCompositionTests.received, in: SendQueueCompositionTests.room, with: "👍")
        await open.scene.settle(untilAsync: { (try? await SendQueueCompositionTests.sendQueue(open)) == .pending })
        await open.scene.time.advance(by: .seconds(3_600))
        await open.scene.settle(untilAsync: { (try? await SendQueueCompositionTests.sendQueue(open)) == .failed })
        let queue = try await SendQueueCompositionTests.sendQueue(open)
        let dock = try await DockReads.oldestUndelivered(in: SendQueueCompositionTests.room, readers: open.session.surface.readers)
        await open.close()

        // Assert
        #expect(queue == .failed)
        #expect(dock == DockUndeliveredMessage(target: .event(SendQueueCompositionTests.received), thread: .main))
    }

    /// A first message to someone new, written offline, that waited an hour: the conversation list's top shows "Not sent:
    /// a message to …"; pressing it opens New Message to that person with the text back in the composer and removes the
    /// held creation, and nothing was created on the server.
    @Test func aHeldNewChatShowsAtTheListsTopAndOpensNewMessageWithItsText() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await SendQueueCompositionTests.launch(systemEvents: events)
        let window = open.window
        let list = open.session.list
        let bob = try UserId("@bob:fabric.test")
        let readers = open.session.surface.readers
        let held = { () async -> [HeldConversation] in
            (try? await readers.read { snapshot throws(StoreFailure) in try HeldConversations.all(in: snapshot) }.value) ?? []
        }
        _ = try await open.session.actions.openDirectMessage(
            with: bob, firstMessage: FirstMessage(content: SendQueueCompositionTests.message("hello Bob").content))
        await open.commandsSettled()
        let before = list.heldStrip.rows.count

        // Act
        await open.scene.time.advance(by: .seconds(3_600))
        await open.scene.settle(until: { list.heldStrip.rows.count == 1 })
        let row = list.heldStrip.rows.first?.content.title
        list.heldStrip.rows.first?.open?.performClick(nil)
        await open.scene.settle(until: {
            window.newMessage?.pane.people == [bob] && window.pane.newConversationComposer?.textView.string == "hello Bob"
                && list.heldStrip.rows.isEmpty
        })
        let people = window.newMessage?.pane.people
        let text = window.pane.newConversationComposer?.textView.string
        let remaining = await held()
        let created = open.scene.transport.count(.post, "/_matrix/client/v3/createRoom")
        await open.close()

        // Assert
        #expect(before == 0)
        #expect(row == "Not sent: a message to \u{2068}@bob:fabric.test\u{2069}")
        #expect(people == [bob])
        #expect(text == "hello Bob")
        #expect(remaining.isEmpty)
        #expect(created == 0)
    }

    /// A room the Create Room form made offline, held after an hour: the list's top shows "Not created: the room
    /// “Design”". Delete drops it (the row goes and the server never creates it, even back online); a second held room's
    /// Create Now, once back online, has the server create it, once.
    @Test func aHeldRoomShowsAtTheListsTopAndGoesByDeleteOrCreateNow() async throws {
        // Arrange
        let events = ScriptedSystemEvents()
        events.goOffline()
        let open = try await SendQueueCompositionTests.launch(systemEvents: events)
        let list = open.session.list
        let commands = open.session.surface.commands
        for name in ["Design", "Plans"] {
            _ = try await commands.submit(try Command(CreateRoomCommand(request: CreateRoomRequest(name: name)), lane: .independent, origin: .ui))
        }
        await open.commandsSettled()
        await open.scene.time.advance(by: .seconds(3_600))
        await open.scene.settle(until: { list.heldStrip.rows.count == 2 })
        let rows = list.heldStrip.rows.map(\.content)
        open.scene.transport.answer(.post, "/_matrix/client/v3/createRoom", status: 200, body: #"{"room_id":"!plans:fabric.test"}"#)
        open.scene.transport.answer(.get, "/_matrix/client/v3/joined_rooms", status: 200, body: #"{"joined_rooms":[]}"#)

        // Act
        try #require(list.heldStrip.rows.first).delete.performClick(nil)
        await open.scene.settle(until: { list.heldStrip.rows.map(\.content) == [.room(name: "Plans")] })
        events.goOnline()
        try #require(list.heldStrip.rows.first?.createNow).performClick(nil)
        await open.scene.settle(until: {
            list.heldStrip.rows.isEmpty && open.scene.transport.count(.post, "/_matrix/client/v3/createRoom") == 1
        })
        await open.scene.time.advance(by: .seconds(61))
        await open.commandsSettled()
        let creations = open.scene.transport.requests(.post, "/_matrix/client/v3/createRoom")
        await open.close()

        // Assert
        #expect(rows == [.room(name: "Design"), .room(name: "Plans")])
        #expect(list.heldStrip.rows.isEmpty)
        #expect(creations.count == 1)
        #expect(creations.first.flatMap { try? JSONDocument.parse($0.body).root.decode(String.self, at: "name") } == "Plans")
    }

    /// The lead's order (2026-11-16) in the app: a message the server refuses, then a rename from Room Settings. The rename
    /// waits behind the message, which the room's queue keeps first: the Settings tab's watch reads it as stuck (the tab
    /// then shows the server's name) and the server has no rename. Deleting the failed message lets the rename go: the
    /// server gets it once and nothing is stuck.
    @Test func aRenameBehindAFailedMessageWaitsAndGoesOnceTheMessageIsDeleted() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch()
        let room = SendQueueCompositionTests.room
        let transport = open.scene.transport
        let readers = open.session.surface.readers
        let namePath = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.name/"
        transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        transport.answer(.put, pathPrefix: namePath, status: 200, body: #"{"event_id":"$renamed"}"#)
        let send = SendQueueCompositionTests.message("refused")
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        await open.scene.settle(untilAsync: { (try? await SendQueueCompositionTests.sendQueue(open)) == .failed })
        _ = try await open.session.surface.commands.submit(
            try Command(
                SetStateCommand(room: room, eventType: try EventType("m.room.name"), stateKey: StateKey(""), content: ["name": "Renamed"]),
                lane: .serial(.room(room)), origin: .ui))
        await open.scene.settle(untilAsync: { await RoomSettingsWatch.settingsStuck(in: room, readers: readers) })

        // Act
        let stuck = await RoomSettingsWatch.settingsStuck(in: room, readers: readers)
        let renamesWhileStuck = transport.requests(.put, under: namePath).count
        _ = try await open.session.actions.discardOutgoing(send.transaction, in: room)
        await open.scene.settle(until: { transport.requests(.put, under: namePath).count == 1 })
        await open.commandsSettled()
        let stuckAfter = await RoomSettingsWatch.settingsStuck(in: room, readers: readers)
        let renames = transport.requests(.put, under: namePath).count
        await open.close()

        // Assert
        #expect(stuck)
        #expect(renamesWhileStuck == 0)
        #expect(renames == 1)
        #expect(!stuckAfter)
    }

    /// Delete on a rename waiting behind a message the server refused (its row's Delete, as the window answers it): the
    /// rename is taken back while it waits, nothing stays stuck, and once the failed message is deleted too the server
    /// never gets the rename.
    @Test func deleteOfARenameWaitingBehindAFailedMessageTakesItBack() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch()
        let room = SendQueueCompositionTests.room
        let transport = open.scene.transport
        let readers = open.session.surface.readers
        let namePath = "/_matrix/client/v3/rooms/\(room.rawValue)/state/m.room.name/"
        transport.answer(.put, pathPrefix: SendQueueCompositionTests.sendPrefix, status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        transport.answer(.put, pathPrefix: namePath, status: 200, body: #"{"event_id":"$renamed"}"#)
        let send = SendQueueCompositionTests.message("refused")
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        await open.scene.settle(untilAsync: { (try? await SendQueueCompositionTests.sendQueue(open)) == .failed })
        let receipt = try await open.session.surface.commands.submit(
            try Command(
                SetStateCommand(room: room, eventType: try EventType("m.room.name"), stateKey: StateKey(""), content: ["name": "Renamed"]),
                lane: .serial(.room(room)), origin: .ui))
        await open.scene.settle(untilAsync: { await RoomSettingsWatch.settingsStuck(in: room, readers: readers) })

        // Act
        await open.session.actions.answerHeldAct(IntentID(receipt.id), .drop)
        await open.scene.settle(untilAsync: { await !RoomSettingsWatch.settingsStuck(in: room, readers: readers) })
        let stuckAfterDelete = await RoomSettingsWatch.settingsStuck(in: room, readers: readers)
        _ = try await open.session.actions.discardOutgoing(send.transaction, in: room)
        await open.commandsSettled()
        await open.scene.time.advance(by: .seconds(61))
        await open.commandsSettled()
        let renames = transport.requests(.put, under: namePath).count
        await open.close()

        // Assert
        #expect(!stuckAfterDelete)
        #expect(renames == 0)
    }

    /// Delete on a message whose request is on the wire: the queue refuses it (a request of it may already have reached
    /// the server), `discardOutgoing` answers `refused`, which the window says on the row, and the message stays queued.
    @Test func aDeleteOfAMessageOnTheWireIsRefused() async throws {
        // Arrange
        let open = try await SendQueueCompositionTests.launch()
        let transport = open.scene.transport
        let send = SendQueueCompositionTests.message("on the wire")
        transport.hold(.put, SendQueueCompositionTests.sendPrefix + send.transaction.rawValue)
        _ = try await open.session.surface.sends.submit(send, origin: .ui)
        _ = await transport.firstWrite(under: SendQueueCompositionTests.sendPrefix)

        // Act
        let answer = Mutex<DiscardEnd?>(nil)
        let actions = open.session.actions
        let task = Task {
            let end = try await actions.discardOutgoing(send.transaction, in: SendQueueCompositionTests.room)
            answer.withLock { $0 = end }
        }
        await open.scene.settle(until: { answer.withLock { $0 } != nil })
        task.cancel()
        let end = answer.withLock { $0 }
        let stored = await SendQueueCompositionTests.storedItem(send.transaction, in: open)
        await open.close()

        // Assert
        #expect(end == .refused)
        #expect(stored != nil)
    }
}
