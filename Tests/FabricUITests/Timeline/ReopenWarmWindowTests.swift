import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A conversation opened again from its warm window (the window kept from its last showing, ES-B2) shows the rows it
/// showed and does not change them with nothing arriving.
@MainActor
@Suite(.scratchDirectory)
struct ReopenWarmWindowTests {
    @Test func theUsualHiddenActivityLinesAllowOnlyAnUnchangedRoomToReturnImmediately() async throws {
        let store = try await ListsStore.make()
        let room = try RoomId("!gallery:example.org")
        let other = try RoomId("!entrance:example.org")
        for id in [room, other] { try await store.join(id, name: id.rawValue, members: [ListsStore.alice]) }
        try await store.sync(TimelineWorkTests.messages(3, in: room))
        let choices = ActivityLineVisibility(settings: .standard, conversation: .sameAsSettings)
        let window = TimelineWindow(store: store)
        let warm = WarmTimelines()
        let first = window.model(of: room, warm: warm, visibility: choices)
        window.timeline.show(first, history: window.pagination)
        _ = await window.settle(first)

        try await store.sync(TimelineWorkTests.messages(1, in: other, from: 10))
        let again = window.model(of: room, warm: warm, visibility: choices)
        let same = again.content.displayed != nil
        let different = window.model(of: room, warm: warm, visibility: .everything).content.displayed
        try await store.sync(TimelineWorkTests.messages(1, in: room, from: 20))
        let stale = window.model(of: room, warm: warm, visibility: choices).content.displayed
        window.close()
        await store.release()
        #expect(same)
        #expect(different == nil && stale == nil)
    }

    /// A room of 150 messages ending in 450 joins (one folded line), shown, settled, left for another room and opened
    /// again with the same warm windows: the list shows the warm rows at once and every later update keeps every
    /// message it showed; the set of rows never shrinks to the folded line alone.
    @Test func reopeningAFoldedStretchKeepsItsRows() async throws {
        let store = try await FoldedNewestStretchTests.store(messages: 150, joins: 450)
        let other = try RoomId("!other:example.org")
        try await store.join(other, name: "Other", members: [ListsStore.alice])
        try await store.sync([ListsMessage("$o0", in: other, from: ListsStore.alice, body: "elsewhere", at: 1_757_600_000_000)])
        let window = TimelineWindow(store: store)
        let warm = WarmTimelines()
        let first = window.model(of: FoldedNewestStretchTests.room, warm: warm)
        window.timeline.show(first, history: window.pagination)
        _ = await window.settle(first)
        let shown = window.timeline.displayed.filter { if case .message = $0.content { true } else { false } }.count
        let away = window.model(of: other, warm: warm)
        window.timeline.show(away, history: window.pagination)
        _ = await window.settle(away)

        let again = window.model(of: FoldedNewestStretchTests.room, warm: warm)
        window.timeline.show(again, history: window.pagination)
        let run = await window.settle(again)
        let messagesPerUpdate = run.updates.map { update in update.rows.filter { if case .item(.event(let event)) = $0 { event.rawValue.hasPrefix("$m") } else { false } }.count }

        #expect(shown > 0)
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(messagesPerUpdate.allSatisfy { $0 >= shown }, "messages shown per update after reopening: \(messagesPerUpdate), \(shown) before")
        window.close()
        await store.release()
    }
}
