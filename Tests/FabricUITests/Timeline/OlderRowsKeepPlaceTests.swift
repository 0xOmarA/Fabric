import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// Older messages arriving above the person who reads at the top of the list leave every row on screen where it was
/// (ES 1.8.5, C93). Found 2026-11-17: each time the window grew while the list sat at its top, every row on screen moved
/// up by a day line's height, because the day line above the first message takes a new identity as older messages of its
/// day arrive.
@MainActor
@Suite(.scratchDirectory)
struct OlderRowsKeepPlaceTests {
    /// The room.
    static let room = try! RoomId("!older:example.org")

    /// 1,200 messages of one day, opened at the newest and scrolled to the top four times: each time the window grows by a
    /// page above, no row on screen moves, and the list never shows a set of rows twice.
    @Test func olderMessagesLoadingAboveMoveNoRowOnScreen() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Older", members: [ListsStore.alice])
        let messages = (0..<1_200).map {
            ListsMessage("$m\($0)", in: Self.room, from: ListsStore.alice, body: "message \($0)", at: 1_756_000_000_000 + Int64($0) * 1_000)
        }
        for first in stride(from: 0, to: messages.count, by: 500) {
            try await store.sync(Array(messages[first..<min(first + 500, messages.count)]))
        }
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        var problems = await window.settle(model).problems
        var grown = 0

        // Act
        for _ in 0..<4 {
            let rows = window.timeline.displayed.count
            let clip = window.timeline.scrollView.contentView
            clip.scroll(to: .zero)
            window.timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
            problems += await window.settle(model).problems
            grown += window.timeline.displayed.count > rows ? 1 : 0
        }

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(grown == 3)
        window.close()
        await store.release()
    }

    /// Open at the New line and scroll back through stored pages past the account's own join.
    /// At each top edge, give layout the bounds it would see during rubber-banding. Programmatic scrolling clamps
    /// bounds to zero at the top, so the test supplies the negative offset at the layout call.
    @Test func momentumAtTheTopNeverJumpsToNewerHistory() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Older", members: [ListsStore.alice, ListsStore.bob])
        let join = 325
        let long = String(repeating: "A longer message with enough text to wrap. ", count: 6)
        let messages = (0..<750).map { index in
            let time = 1_700_000_000_000 + Int64(index) * 28_800_000
            let id = "$history\(index)"
            if index == join {
                return ListsMessage(
                    id, in: Self.room, from: ListsStore.me, type: "m.room.member", content: #"{"membership":"join"}"#,
                    at: time, stateKey: ListsStore.me.rawValue)
            }
            let sender = index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob
            return ListsMessage(id, in: Self.room, from: sender, body: index.isMultiple(of: 3) ? long : "Message \(index)", at: time)
        }
        try await store.sync(messages)
        try await store.receipt(Self.room, from: ListsStore.me, at: "$history550")
        let order = try Dictionary(uniqueKeysWithValues: messages.enumerated().map { (try EventId($0.element.id), $0.offset) })
        let window = TimelineWindow(store: store)
        defer { window.close() }
        let model = window.model(of: Self.room, anchor: .readPosition)
        window.timeline.show(model, history: window.pagination)
        let opening = await window.settle(model)
        try #require(opening.settled)
        try #require(window.visibleOffsets()[.readMarker] != nil)
        let clip = try #require(window.timeline.scrollView.contentView as? TimelineClipView)
        try #require(window.timeline.table.rowsHeight > clip.bounds.height)
        var previous = try #require(Self.firstVisibleEvent(in: window, order: order))
        var prepends = 0
        let ownJoin = TimelineRowID.item(.event(try EventId("$history\(join)")))
        var showedJoin = false

        // Act
        for _ in 0..<4 {
            let start = max(clip.bounds.minY - 120, 0)
            for y in stride(from: start, through: -120, by: -120) {
                clip.scroll(to: NSPoint(x: 0, y: max(y, 0)))
                window.timeline.scrollView.reflectScrolledClipView(clip)
                let top = try #require(Self.firstVisibleEvent(in: window, order: order))
                try #require(top <= previous, "Scroll step moved forward from event \(previous) to \(top)")
                previous = top
            }
            try #require(abs(clip.bounds.minY) < 0.5)
            clip.followRows(in: clip.bounds.offsetBy(dx: 0, dy: -16))
            let afterLayout = try #require(Self.firstVisibleEvent(in: window, order: order))
            try #require(afterLayout <= previous, "Layout during overscroll moved forward from event \(previous) to \(afterLayout)")

            let run = await window.settle(model)
            try #require(run.settled)
            let top = try #require(Self.firstVisibleEvent(in: window, order: order))
            try #require(top <= afterLayout, "History prepend moved forward from event \(afterLayout) to \(top)")
            prepends += run.updates.count
            showedJoin = showedJoin || window.timeline.displayed.contains { $0.id == ownJoin }
            previous = top
        }

        // Assert
        #expect(prepends >= 3)
        #expect(showedJoin)
        #expect(previous < join)
        await store.release()
    }

    /// The first visible stored event, skipping dividers and the New line.
    private static func firstVisibleEvent(in window: TimelineWindow, order: [EventId: Int]) -> Int? {
        let visible = window.visibleOffsets()
        return window.timeline.displayed.lazy.compactMap { item -> Int? in
            guard visible[item.id] != nil, case .item(.event(let id)) = item.id else {
                return nil
            }
            return order[id]
        }.first
    }

    /// Every message on screen deleted in one update: every visible row changes height, so no row on screen kept its
    /// height and the update holds the first row still shown. Its top stays where it was, and the rows under it close up
    /// by exactly the height the rows above them lost. The deletions reach the window's live query before the list is let
    /// settle: a settle alone returns at once while the commit has not yet asked for a frame, and the rows were read
    /// before they changed (the test's fault behind two failures on 2026-11-17).
    @Test func everyVisibleMessageDeletedAtOnceKeepsTheFirstRowsTopAndClosesUp() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Older", members: [ListsStore.alice])
        let long = String(repeating: "a long message that wraps over several lines of the list ", count: 4)
        try await store.sync(
            (0..<120).map {
                ListsMessage("$l\($0)", in: Self.room, from: ListsStore.alice, body: "\(long)\($0)", at: 1_756_000_000_000 + Int64($0) * 60_000)
            })
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let clip = window.timeline.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: (window.timeline.table.bounds.height / 2).rounded()))
        window.timeline.scrollView.reflectScrolledClipView(clip)
        window.layout()
        _ = await window.settle(model)
        let before = window.visibleOffsets()
        let order = window.timeline.displayed.map(\.id).filter { before[$0] != nil }
        let deleted = order.compactMap { row -> String? in if case .item(.event(let event)) = row { event.rawValue } else { nil } }

        let drained = model.statistics.recordsDrained

        // Act
        try await store.sync(
            deleted.enumerated().map { index, event in
                ListsMessage(
                    "$x\(index)", in: Self.room, from: ListsStore.alice, type: "m.room.redaction", content: #"{"redacts":"\#(event)"}"#,
                    at: 1_756_100_000_000 + Int64(index))
            })
        await FoldedNewestStretchTests.untilTheCommitReaches(model, in: window, after: drained)
        _ = await window.settle(model)
        let after = window.visibleOffsets(onScreenOnly: false)

        // Assert
        let held = try #require(order.first { (before[$0]?.offset ?? -1) >= 0 })
        let shown = order.drop { $0 != held }
        #expect(deleted.count > 2)
        #expect(shown.allSatisfy { row in
            guard let was = before[row], let now = after[row] else { return false }
            return abs(was.height - now.height) > 0.5 || !Self.isMessage(row)
        })
        #expect(abs((after[held]?.offset ?? .infinity) - (before[held]?.offset ?? 0)) < 0.5)
        var lost: CGFloat = 0
        for row in shown {
            guard let was = before[row], let now = after[row] else {
                Issue.record("\(row) is gone")
                continue
            }
            #expect(abs(now.offset - (was.offset - lost)) < 0.5, "\(row) at \(now.offset), expected \(was.offset - lost)")
            lost += was.height - now.height
        }
        window.close()
        await store.release()
    }

    /// Whether `row` shows a stored event.
    static func isMessage(_ row: TimelineRowID) -> Bool {
        if case .item(.event) = row { true } else { false }
    }
}
