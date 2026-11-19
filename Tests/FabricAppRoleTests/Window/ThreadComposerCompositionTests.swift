import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricNotify
import FabricPresentation
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A thread's view writes into its thread, through the production composition (R077; `threading.md` 14 to 21): the room
/// shown in a thread the way View › Threads shows it (`AccountSession.show` with `.thread(root:)`) and the way a thread
/// notification's activation shows it, the text typed and sent with Return. The send the account records carries the
/// `m.thread` relation to the root and goes into the thread; before, it went out as a plain main-timeline message.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadComposerCompositionTests {
    /// The thread's root, Alice's.
    nonisolated static let root = try! EventId("$root:fabric.test")
    /// Alice's reply in the thread.
    nonisolated static let reply = try! EventId("$reply:fabric.test")

    /// Launches over one room holding Alice's root and her thread reply, placed in the thread's order as the sync
    /// engine places a live thread reply.
    static func launch() async throws -> OpenWindow {
        let room = try RoomId("!room0:fabric.test")
        return try await OpenWindow.launch(rooms: 1, extra: thread(in: room)) { scene, account in
            let replies = [ThreadLiveReply(event: reply, root: root)]
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive(replies, batch: batch, in: &txn)
            }
        }
    }

    /// The root and the thread reply in `room`.
    static func thread(in room: RoomId) -> [SceneMessage] {
        [
            .text(root.rawValue, in: room, body: "where should we meet?", at: 1_700_000_100_000),
            SceneMessage(
                room: room, id: reply.rawValue, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"the cafe","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#,
                timestamp: 1_700_000_200_000),
        ]
    }

    /// Shown in the thread through `AccountSession.show`, the composer sends plain text as a thread message of the root,
    /// into the thread, whose fallback names the thread's newest message.
    @Test func threadViewComposerSendsIntoTheThread() async throws {
        // Arrange
        let open = try await Self.launch()
        let room = open.rooms[0]
        let session = open.session
        await open.scene.settled { session.show(room, anchor: .liveEnd, thread: .thread(root: Self.root)) }

        // Act
        await open.sendInComposer("see you there")
        let sent = await Self.outgoing(in: open, room: room) { $0.content["body"] == "see you there" }
        await open.close()

        // Assert
        #expect(sent?.thread == .thread(root: Self.root))
        #expect(Self.relation(of: sent)?["rel_type"] == "m.thread")
        #expect(Self.relation(of: sent)?["event_id"] == .string(Self.root.rawValue))
        #expect(Self.relation(of: sent)?["is_falling_back"] == true)
        #expect(Self.relation(of: sent)?["m.in_reply_to"] == ["event_id": .string(Self.reply.rawValue)])
    }

    /// A thread notification's click opens the thread card beside the conversation, which keeps its main timeline; the
    /// card's composer sends into the thread (DESIGN.md 3.9).
    @Test func threadNotificationActivationComposerSendsIntoTheThread() async throws {
        // Arrange
        let open = try await Self.launch()
        let room = open.rooms[0]
        let url = try await Self.threadActivation(of: Self.reply, root: Self.root, in: room, open: open)

        // Act
        let queue = open.composition.queue
        let window = open.window
        await open.scene.settled { await queue.open(urls: [url.text]) }
        await open.scene.settle { window.inspector.content == .thread(room, root: Self.root) && window.threadCard.composer != nil && window.split.isRightCardShown }
        let conversationThread = open.session.shownThread
        let composer = try #require(window.threadCard.composer)
        await ThreadCardCompositionTests.send("on my way", in: composer, open: open)
        let sent = await Self.outgoing(in: open, room: room) { $0.content["body"] == "on my way" }
        await open.close()

        // Assert
        #expect(conversationThread == .main)
        #expect(sent?.thread == .thread(root: Self.root))
        #expect(Self.relation(of: sent)?["rel_type"] == "m.thread")
        #expect(Self.relation(of: sent)?["event_id"] == .string(Self.root.rawValue))
    }

    /// The activation URL of `event` in the thread of `root` in `room`, with the store's nids, as the poster writes a
    /// thread notification's.
    static func threadActivation(of event: EventId, root: EventId, in room: RoomId, open: OpenWindow) async throws -> ActivationURL {
        let target = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> DestinationTarget? in
            guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event),
                case .interned(let rootReference) = try snapshot.lookup(root)
            else {
                return nil
            }
            return .event(room: roomNid, event: reference.nid, threadRoot: rootReference.nid)
        }
        guard let target else {
            throw ThreadCompositionError.notInterned
        }
        return ActivationURL(.notification(NotificationDestination(account: open.account.key, target: target)))
    }

    /// The first outgoing item of `room` that `accept` takes, read now, at every commit of the window's feed and at rest
    /// (`AppScene.committed(feed:_:)`); `nil` once the scene came to rest without one, where the wait recorded its issue.
    static func outgoing(
        in open: OpenWindow, room: RoomId, sourceLocation: SourceLocation = #_sourceLocation, where accept: @escaping @Sendable (OutgoingItem) -> Bool
    ) async -> OutgoingItem? {
        let echoes = open.session.surface.echoes
        return await open.scene.committed(feed: open.session.surface.feed, sourceLocation: sourceLocation) { () async -> OutgoingItem? in
            guard let items = try? await echoes.echoes(in: room) else {
                return nil
            }
            return items.first(where: accept)
        }
    }

    /// The `m.relates_to` object of an outgoing item.
    static func relation(of item: OutgoingItem?) -> JSONObject? {
        guard case .object(let relation)? = item?.content["m.relates_to"] else {
            return nil
        }
        return relation
    }
}

/// Why a thread composition test could not set up.
enum ThreadCompositionError: Error {
    /// The store does not hold the thread's events.
    case notInterned
}
