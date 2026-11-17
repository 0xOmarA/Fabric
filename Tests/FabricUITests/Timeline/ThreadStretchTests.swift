import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A thread whose newest stretch draws nothing, opened in the list with nothing arriving: its window is sized by the rows
/// it draws as a conversation's is, so it is read through that stretch and never handed back and forth
/// (`TimelineWindow.settle`).
@MainActor
@Suite(.scratchDirectory)
struct ThreadStretchTests {
    /// The room.
    static let room = try! RoomId("!threadstretch:example.org")
    /// The thread's root.
    static let root = "$root-threadstretch"

    /// A thread of 150 replies followed by 450 thread events that draw nothing (an unknown state-like event the
    /// timeline hides) settles at its newest reply, with the replies before the stretch drawn.
    @Test func aThreadWhoseNewestStretchDrawsNothingSettles() async throws {
        // Arrange
        let store = try await Self.seed(replies: 150, hidden: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, thread: .thread(root: try EventId(Self.root)))

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let replies = window.timeline.displayed.filter { if case .message = $0.content { true } else { false } }

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(replies.last?.id == .item(.event(try EventId("$r149"))))
        #expect(replies.count > 1)
        window.close()
        await store.release()
    }

    /// What an assistive client walks in a thread of 150 replies then 450 events that draw nothing (row B29's thread):
    /// the list exposes one accessibility row per row it holds, and the elements under them; printed as a measure
    /// (`MEASURE thread card`) for the real-window check, which reads the whole tree each time.
    @Test func theThreadsListExposesOneAccessibilityRowPerRow() async throws {
        // Arrange
        let store = try await Self.seed(replies: 150, hidden: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, thread: .thread(root: try EventId(Self.root)))
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)

        // Act
        let table = window.timeline.table
        let rows = table.accessibilityRows()?.count ?? 0
        let elements = Self.elementCount(table)
        let onScreen = table.rows(in: window.timeline.scrollView.contentView.documentVisibleRect).length
        print("MEASURE thread card: \(window.timeline.displayed.count) rows held, \(rows) accessibility rows, \(elements) accessibility elements under the list, \(onScreen) rows on screen")

        // Assert
        #expect(rows == window.timeline.displayed.count)
        window.close()
        await store.release()
    }


    /// Joins the room, places the root, `replies` thread replies and `hidden` thread events of an unknown state-like
    /// type in sync commits of 500, and appends the thread's events to its order as the sync merge does.
    static func seed(replies: Int, hidden: Int) async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Thread", members: [ListsStore.alice])
        try await store.sync([ListsMessage(root, in: room, from: ListsStore.alice, body: "a thread starts here", at: 1_700_000_100_000)])
        let relation = #""m.relates_to":{"rel_type":"m.thread","event_id":"\#(root)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root)"}}"#
        let events =
            (0..<replies).map { index in
                ListsMessage(
                    "$r\(index)", in: room, from: ListsStore.alice, type: "m.room.message",
                    content: #"{"msgtype":"m.text","body":"reply \#(index)",\#(relation)}"#, at: 1_700_000_200_000 + Int64(index) * 1_000)
            }
            + (0..<hidden).map { index in
                ListsMessage(
                    "$h\(index)", in: room, from: ListsStore.alice, type: "org.example.marker", content: #"{\#(relation)}"#,
                    at: 1_700_001_000_000 + Int64(index) * 1_000, stateKey: "marker \(index)")
            }
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<min(first + 500, events.count)]))
        }
        let rootId = try EventId(root)
        let live = try events.map { ThreadLiveReply(event: try EventId($0.id), root: rootId) }
        let order = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
        _ = try await store.writer.write(.commandImport(TraceID.random()), context: store.context) { txn throws(StoreFailure) in
            try ThreadOrder.appendLive(live, batch: order, in: &txn)
        }
        return store
    }

    /// The accessibility elements under `element`, itself excluded.
    static func elementCount(_ element: Any) -> Int {
        guard let children = (element as? any NSAccessibilityProtocol)?.accessibilityChildren() else {
            return 0
        }
        return children.reduce(children.count) { $0 + elementCount($1) }
    }
}
