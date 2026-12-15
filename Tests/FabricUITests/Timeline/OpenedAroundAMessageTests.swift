import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A conversation opened around a message (a search result, a link, a notification) opens centred on it with its rows
/// whole: from its warm window while the read around the message runs, when that window draws the message (a search
/// result's conversation opened beside the results with no rows for 110 ms, 2026-12-05), and with the rows around the
/// message typeset before the first frame that shows them.
@MainActor
@Suite(.scratchDirectory)
struct OpenedAroundAMessageTests {
    /// An unresolved permalink initially has a loaded but empty window. Loading the
    /// surrounding history must never announce those earlier messages as new.
    @Test(arguments: [false, true])
    func loadingALinkCountsJustTheLiveDelivery(duringFetch: Bool) async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!linked:example.org")
        try await store.join(room, name: "Printing", members: [ListsStore.alice])
        let messages = TimelineWorkTests.messages(190, in: room)
        try await store.syncLimited(Array(messages[175...]), prevBatch: "before-175")
        let window = TimelineWindow(store: store)
        let latest = window.model(of: room)
        window.timeline.show(latest, history: window.pagination)
        _ = await window.settle(latest)
        let gap = try OlderPagesArriveAboveTheNewestTests.gap(asked: window.pagination)
        let event = try EventId("$w3-linked")
        let model = window.model(of: room, anchor: .around(event))
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let awaiting = window.timeline.displayed

        // Act
        if duringFetch {
            let drained = model.statistics.recordsDrained
            try await store.sync(TimelineWorkTests.messages(1, in: room, from: 191))
            await FoldedNewestStretchTests.untilTheCommitReaches(model, in: window, after: drained)
            _ = await window.settle(model)
        }
        try await store.fill(gap, with: Array(messages[..<175]), in: room, end: nil)
        await window.run { model.rows.contains { $0.id == .item(.event(event)) } }
        _ = await window.settle(model)
        let shown = window.timeline.displayed
        let count = window.timeline.jumpPillCount
        window.close()
        await store.release()

        // Assert
        #expect(awaiting.isEmpty)
        #expect(shown.contains { $0.id == .item(.event(event)) })
        #expect(count == (duringFetch ? 1 : nil))
    }

    /// The first frame can be empty while a search opens. Messages already in the store
    /// beyond the target belong to history. Only a later delivery should raise the pill.
    @Test func jumpingIntoHistoryCountsOnlySubsequentDeliveries() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!review:example.org")
        try await store.join(room, name: "Review", members: [ListsStore.alice])
        try await TimelineWorkTests.fill(room, with: 190, in: store)
        let reader = GatedReader(store.readers)
        let window = TimelineWindow(store: store, reader: reader)
        reader.close()
        let selected = try EventId("$w25-review")
        let model = window.model(of: room, anchor: .around(selected))

        // Act
        window.timeline.show(model, history: window.pagination)
        window.timeline.drawNow()
        reader.open()
        _ = await window.settle(model)

        // Assert
        #expect(!model.reachesLiveEnd)
        #expect(model.rows.contains { $0.id == .item(.event(selected)) })
        #expect(model.newestBeyond.isEmpty)
        #expect(window.timeline.jumpPillCount == nil)

        let id = try EventId("$actuallyNew")
        try await store.sync([ListsMessage(id.rawValue, in: room, from: ListsStore.alice, body: "Just arrived", at: 1_900_000_000_000)])
        await window.run { model.newestBeyond.contains { $0.id == .item(.event(id)) } }
        _ = await window.settle(model)
        #expect(window.timeline.jumpPillCount == 1)
        let reading = window.timeline.scrollView.contentView.bounds.origin
        reader.close()
        window.timeline.jumpToLatestRows(nil)
        #expect(window.timeline.scrollView.contentView.bounds.origin == reading)
        reader.open()
        _ = await window.settle(model)
        let newest = try #require(window.timeline.displayed.lastIndex { $0.id == .item(.event(id)) })
        #expect(window.timeline.scrollView.contentView.documentVisibleRect.intersects(window.timeline.table.rect(ofRow: newest)))
        #expect(window.timeline.jumpPillCount == nil)
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// A room of 60 messages shown at its newest, then opened around its 31st with every read held: the list draws the
    /// warm window at once, the message's row centred in the viewport. It is drawn the turn it shows (`drawNow`, as a
    /// thread card's first frame is): the read around the message is held, so only the warm window can give it rows.
    @Test func aWarmWindowThatDrawsTheMessageShowsCentredOnItBeforeAnyRead() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!recent:example.org")
        try await store.join(room, name: "Recent", members: [ListsStore.alice])
        try await TimelineWorkTests.fill(room, with: 60, in: store)
        let reader = GatedReader(store.readers)
        let window = TimelineWindow(store: store, reader: reader)
        let warm = WarmTimelines()
        window.timeline.show(window.model(of: room, warm: warm), history: window.pagination)
        await window.run { !window.timeline.displayed.isEmpty && window.scheduler.state == .paused }
        await window.timeline.tasks.untilRunning(atMost: 0)
        let message = try EventId("$w30-recent")
        reader.close()

        // Act
        let around = window.model(of: room, warm: warm, anchor: .around(message))
        window.timeline.show(around, history: window.pagination)
        window.timeline.drawNow()
        window.layout()
        let row = window.timeline.displayed.firstIndex { $0.id == .item(.event(message)) }.map { window.timeline.table.rect(ofRow: $0) }
        let viewport = window.timeline.scrollView.contentView.documentVisibleRect
        let messages = TimelineWorkTests.messages(in: window.timeline.displayed.map(\.id))
        reader.open()

        // Assert
        #expect(messages == 60)
        #expect(row.map { abs($0.midY - viewport.midY) < 1 } == true, "row \(String(describing: row)), viewport \(viewport)")
        window.close()
        await store.release()
    }

    /// A room of 60 messages opened cold around its 21st, far above its newest screen: every message row the first frame
    /// shows has its text, none an empty body waiting for its lines.
    @Test func theRowsAroundTheMessageShowTheirTextInTheFirstFrame() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!around:example.org")
        try await store.join(room, name: "Around", members: [ListsStore.alice])
        try await TimelineWorkTests.fill(room, with: 60, in: store)
        let window = TimelineWindow(store: store)
        let message = try EventId("$w20-around")

        // Act
        window.timeline.show(window.model(of: room, anchor: .around(message)), history: window.pagination)
        await window.frames.run { !window.timeline.displayed.isEmpty }
        window.layout()
        let viewport = window.timeline.scrollView.contentView.documentVisibleRect
        let messageRows = Set(window.timeline.displayed.indices.filter { if case .message = window.timeline.displayed[$0].content { true } else { false } })
        let shown = window.rowViews().filter { index, _ in messageRows.contains(index) && window.timeline.table.rect(ofRow: index).intersects(viewport) }
        let withoutText = shown.filter { $0.value.textView.text == nil }.keys.sorted()

        // Assert
        #expect(shown.keys.contains { window.timeline.displayed[$0].id == .item(.event(message)) })
        #expect(withoutText.isEmpty, "message rows on screen without their text: \(withoutText) of \(shown.keys.sorted())")
        window.close()
        await store.release()
    }
}
