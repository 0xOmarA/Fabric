import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Synchronization
import Testing

@testable import FabricUI

/// Stretches of the stored timeline that draw one folded line or nothing (joins, leaves and profile changes, folded, or
/// hidden with the conversation's joins and leaves off), with nothing arriving unless a test sends it (the owner's report
/// of 2026-11-16, 21:13: the list swapped three times a second between "two screens of messages ending at a folded line"
/// and "one folded line" until he left the conversation).
///
/// The window's size is counted in the rows the list draws: a window that draws too few grows, dropping nothing, and
/// never hands the list a window at its other end. Every test runs the list's frames through `TimelineWindow.settle`:
/// it must stop asking for frames, never show a set of rows twice, and never move a row that stays on screen.
@MainActor
@Suite(.scratchDirectory)
struct FoldedNewestStretchTests {
    static let room = try! RoomId("!folded:example.org")
    /// The first message's time: late August 2025.
    static let start: Int64 = 1_756_000_000_000

    /// Opened at its newest end, a conversation whose newest 450 stored events (more than the 400 stored rows a window
    /// moved by 100 held before) are joins shows the folded line at the bottom with the messages before it above, and
    /// settles.
    @Test func aNewestStretchThatFoldsToOneLineFillsTheListAndSettles() async throws {
        let store = try await Self.store(messages: 150, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)

        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        #expect(run.updates.count > 1, "the window grew: \(run.updates.count) updates")
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.anchor == .liveEnd)
        #expect(Self.isFoldedLine(rows.last))
        #expect(Self.messages(in: rows) > 0)
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    @Test func activityDisclosureAtTheEndRevealsEventsAndKeepsTheSummaryReachable() async throws {
        let store = try await Self.store(messages: 28, joins: 12)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        let timeline = window.timeline
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        window.layout()
        let index = try #require(timeline.displayed.firstIndex { Self.isFoldedLine($0) })
        let summary = timeline.displayed[index].id
        let offset = try #require(timeline.topOffset(of: summary))
        let expected = try (0..<12).map { TimelineRowID.item(.event(try EventId("$j\($0)"))) }
        let view = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        let disclosure = try #require(view.subviews.compactMap { $0 as? NSButton }.first {
            $0.identifier?.rawValue == "fabric.part.activity-disclosure"
        })
        #expect(disclosure.title == "Show events" || disclosure.attributedTitle.string == "Show events")

        disclosure.performClick(nil)
        _ = await window.settle(model)
        window.layout()
        #expect(Array(timeline.displayed.dropFirst(index + 1).prefix(12).map(\.id)) == expected)
        #expect(timeline.displayed[index].id == summary)
        let visible = timeline.scrollView.contentView.documentVisibleRect
        #expect(visible.contains(timeline.table.rect(ofRow: index)))
        #expect(visible.contains(timeline.table.rect(ofRow: index + 1)))
        #expect(disclosure.title == "Hide events" || disclosure.attributedTitle.string == "Hide events")

        disclosure.performClick(nil)
        _ = await window.settle(model)
        #expect(timeline.displayed[index].id == summary)
        #expect(!timeline.displayed.contains { expected.contains($0.id) })
        #expect(abs((timeline.topOffset(of: summary) ?? 0) - offset) <= 1)

        disclosure.performClick(nil)
        _ = await window.settle(model)
        model.showActivity(.joinsAndLeavesOff)
        _ = await window.settle(model)
        #expect(!timeline.displayed.contains { $0.id == summary || expected.contains($0.id) })
        window.close()
        await store.release()
    }

    @Test(arguments: [0, 6])
    func aShortDisclosureUsesOnlyTheSpaceItNeeds(laterMessages: Int) async throws {
        let store = try await Self.store(messages: 28, joins: 2, after: laterMessages)
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        _ = await window.settle(model)
        let timeline = window.timeline
        let index = try #require(timeline.displayed.firstIndex { Self.isFoldedLine($0) })
        let summary = timeline.displayed[index].id
        let offset = try #require(timeline.topOffset(of: summary))
        timeline.toggleActivityRun(summary)
        _ = await window.settle(model)
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        let last = timeline.table.rect(ofRow: index + 2)
        let now = try #require(timeline.topOffset(of: summary))
        #expect(viewport.contains(last))
        if laterMessages == 0 {
            #expect(abs(viewport.maxY - last.maxY) <= 1)
        } else {
            #expect(abs(now - offset) <= 1)
        }
        window.close()
        await store.release()
    }

    /// The first answer opens on the newest messages across a run of hidden joins.
    @Test func hiddenRecentActivityDoesNotDelayTheNewestMessages() async throws {
        let store = try await Self.store(messages: 1_000, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, visibility: .joinsAndLeavesOff)

        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.statistics.readsStarted == 1)
        #expect(run.updates.count == 1)
        #expect(model.anchor == .liveEnd)
        #expect(rows.last?.id == .item(.event(try EventId("$m999"))))
        #expect(Self.messages(in: rows) > 0)
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// The room opens on its last message even if all recent rows within the ordinary cap are hidden.
    @Test func anOpeningSkipsHiddenActivityBeyondTheCapWithoutAButton() async throws {
        let store = try await Self.store(messages: 300, joins: 1_200)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, visibility: .joinsAndLeavesOff, storedRowCap: 1_000)

        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)

        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.statistics.readsStarted == 1)
        #expect(run.updates.count == 1)
        #expect(window.timeline.displayed.last?.id == .item(.event(try EventId("$m299"))))
        #expect(!window.timeline.displayed.contains { $0.id == .windowEdge(.older) || $0.id == .windowEdge(.newer) })
        #expect(model.anchor == .liveEnd)
        window.close()
        await store.release()
    }

    /// A conversation whose every stored event draws nothing (only joins, hidden) is read to its first stored event,
    /// shows where its history begins, and settles without asking for more: it never loads for ever. Its start shows:
    /// the list is never empty, it says where history begins (DESIGN 3.8.8.7).
    @Test func aConversationWhoseEveryEventDrawsNothingSettles() async throws {
        let store = try await Self.store(messages: 0, joins: 1_350, includeCreation: true)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, visibility: .joinsAndLeavesOff, storedRowCap: 400)

        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)

        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.olderRows == .none)
        #expect(model.statistics.readsStarted == 1)
        #expect(window.timeline.displayed.count == 1)
        #expect(window.timeline.displayed.first?.content == .boundary(.roomStart))
        if let folder = ProcessInfo.processInfo.environment["FABRIC_DESIGN_RENDERS"], !folder.isEmpty {
            _ = try WindowEdgeRowTests.render(window, as: "window-history-hidden", into: URL(filePath: folder, directoryHint: .isDirectory))
        }
        window.close()
        await store.release()
    }

    /// Scrolling up from the newest messages through a folded stretch in the middle of history (400 messages, 450 joins,
    /// 400 messages) reaches the oldest message: at every step the list settles, never shows a set of rows twice and
    /// never hands the list back and forth, and keeps the rows on screen where they were.
    @Test func scrollingUpThroughAFoldedStretchInHistoryReachesTheOldestMessage() async throws {
        let store = try await Self.store(messages: 400, joins: 450, after: 400)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        let opened = await window.settle(model)
        var problems = opened.problems
        var sawFoldedLine = false
        let oldest = TimelineRowID.item(.event(try EventId("$m0")))

        for _ in 0..<40 where !window.timeline.displayed.contains(where: { $0.id == oldest }) {
            let clip = window.timeline.scrollView.contentView
            clip.scroll(to: .zero)
            window.timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
            let step = await window.settle(model)
            problems += step.problems
            sawFoldedLine = sawFoldedLine || window.timeline.displayed.contains { Self.isFoldedLine($0) }
        }

        #expect(problems.isEmpty, "\(problems)")
        #expect(window.timeline.displayed.contains { $0.id == oldest })
        #expect(sawFoldedLine)
        window.close()
        await store.release()
    }

    /// A jump to a join inside the folded stretch (a link, a search result) opens the window around it: the list shows
    /// the folded line with messages on both sides and settles without swapping or moving a row on screen. The
    /// window grows from its own rows and drops none while it draws too few: the folded line's first join (which names
    /// it) never becomes a newer one from one update to the next.
    @Test func aJumpIntoAFoldedStretchSettlesAroundIt() async throws {
        let store = try await Self.store(messages: 600, joins: 450, after: 600)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, anchor: .around(try EventId("$j225")))
        let firstAfter = TimelineRowID.item(.event(try EventId("$m600")))

        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        #expect(run.problems.isEmpty, "\(run.problems)")
        let firstJoins = run.updates.compactMap { update in update.rows.lazy.compactMap(Self.firstJoin).first }
        #expect(firstJoins.count >= 2)
        #expect(zip(firstJoins, firstJoins.dropFirst()).allSatisfy { $0 >= $1 }, "\(firstJoins)")
        #expect(rows.contains { Self.isFoldedLine($0) })
        #expect(Self.messages(in: rows) > 0)
        #expect(rows.contains { $0.id == firstAfter }, "the window grew toward newer rows past the stretch to its first message after")
        window.close()
        await store.release()
    }

    /// A jump to a join of a stretch that opens the stored history (450 joins, then 100 messages): the window opened
    /// around it draws one folded line, shorter than the pane, nothing older is stored, and only newer rows can fill
    /// the list: it grows toward them and shows the first message after the stretch, then settles.
    @Test func aJumpIntoAStretchAtTheStartOfHistoryGrowsTowardNewerRows() async throws {
        let store = try await Self.store(messages: 0, joins: 450, after: 100)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, anchor: .around(try EventId("$j225")))
        let firstAfter = TimelineRowID.item(.event(try EventId("$m0")))

        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        #expect(run.swaps.isEmpty, "\(run.swaps)")
        #expect(rows.contains { $0.id == firstAfter }, "the rows: \(rows.prefix(4).map(\.id))")
        window.close()
        await store.release()
    }

    /// A message arriving after the window grew through the folded stretch shows at the bottom, and the list settles
    /// again without swapping or moving what was on screen.
    @Test func aMessageArrivingAfterTheWindowGrewShowsAndTheListSettles() async throws {
        let store = try await Self.store(messages: 150, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        let opened = await window.settle(model)

        let late = TimelineRowID.item(.event(try EventId("$late")))
        let drained = model.statistics.recordsDrained

        try await store.sync([ListsMessage("$late", in: Self.room, from: ListsStore.alice, body: "late", at: Self.start + 86_400_000 * 19)])
        await Self.untilTheCommitReaches(model, in: window, after: drained)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        #expect(opened.problems.isEmpty, "\(opened.problems)")
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(rows.last?.id == late, "the newest rows: \(rows.suffix(3).map(\.id))")
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// The same message arriving between a read of the window and its application, the order forced: the window's
    /// first read reads the store, and before its answer goes back the message is committed (`ArrivalAfterRead`), so the
    /// answer lacks it. The commit reaches the window's live query while that read runs and asks for the window again,
    /// and the window that lands ends at the message, which shows at the bottom; the list settles without swapping.
    /// Only swaps are checked: while the window grows the list is shorter than the screen and its rows sit at its top,
    /// so the rows already shown drop to the bottom when the older rows arrive above them (develop does the same; the
    /// list does not draw short content from the bottom).
    @Test(arguments: [(ArrivalShape.growing, 1), (.growing, 2), (.growing, 3), (.notGrowing, 1)])
    func aMessageArrivingBeforeTheWindowsReadLandsShowsAndTheListSettles(_ shape: ArrivalShape, afterRead: Int) async throws {
        let store = try await Self.store(messages: shape.messages, joins: shape.joins)
        let late = ListsMessage("$late", in: Self.room, from: ListsStore.alice, body: "late", at: Self.start + 86_400_000 * 19)
        let reader = ArrivalAfterRead(store.readers, afterRead: afterRead) { _ = try? await store.sync([late]) }
        let window = TimelineWindow(store: store, reader: reader)
        let model = window.model(of: Self.room)
        let lateRow = TimelineRowID.item(.event(try EventId("$late")))

        window.timeline.show(model, history: window.pagination)
        await window.run { reader.arrived && model.statistics.recordsDrained > 0 }
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        #expect(model.statistics.readsStarted > 1, "the window was read again after the message: \(model.statistics.readsStarted) reads")
        #expect(run.swaps.isEmpty, "\(run.swaps)")
        #expect(rows.last?.id == lateRow, "the newest rows: \(rows.suffix(3).map(\.id))")
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// The conversation an arrival is forced into: one whose window grows through a folded stretch (every growth read is
    /// taken after the message too), and one of 100 messages whose first window fills the list and does not grow (the
    /// held answer is the last read unless the commit asks for another).
    enum ArrivalShape: Sendable, CustomTestStringConvertible {
        /// 150 messages, then 450 joins.
        case growing
        /// 100 messages.
        case notGrowing

        /// The messages before the stretch.
        var messages: Int {
            switch self {
            case .growing: 150
            case .notGrowing: 100
            }
        }

        /// The joins of the stretch.
        var joins: Int {
            switch self {
            case .growing: 450
            case .notGrowing: 0
            }
        }

        /// The shape's name in the results.
        var testDescription: String {
            switch self {
            case .growing: "a window that grows"
            case .notGrowing: "a window that does not grow"
            }
        }
    }

    /// Runs the frames the list asks for until `model`'s query has drained a commit record after `drained`: the commit
    /// reached the window, so a settle that follows waits for what it brings (a settle alone returns at once when the
    /// change has not yet asked for a frame).
    static func untilTheCommitReaches(_ model: TimelineModel, in window: TimelineWindow, after drained: Int) async {
        await window.run { model.statistics.recordsDrained > drained }
    }

    /// A store holding the room with `messages` messages from late August 2025, then `joins` joins of as many people
    /// eighteen days later, then `after` more messages, in sync commits of 500 events (a commit as long as the sync's
    /// limit would read as cut short and leave a gap).
    static func store(messages: Int, joins: Int, after: Int = 0, includeCreation: Bool = false) async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Folded", members: [ListsStore.alice])
        if includeCreation {
            try await store.sync([
                ListsMessage("$folded-create", in: room, from: ListsStore.alice, type: "m.room.create",
                             content: #"{"room_version":"11"}"#, at: 1_700_000_000_000, stateKey: ""),
            ])
        }
        let people = try (0..<joins).map { try UserId("@p\($0):example.org") }
        let joined = start + 86_400_000 * 18
        let events =
            (0..<messages).map { ListsMessage("$m\($0)", in: room, from: ListsStore.alice, body: "message \($0)", at: start + Int64($0) * 1_000) }
            + people.enumerated().map { index, person in
                ListsMessage(
                    "$j\(index)", in: room, from: person, type: "m.room.member", content: #"{"membership":"join","displayname":"Person \#(index)"}"#,
                    at: joined + Int64(index) * 1_000, stateKey: person.rawValue)
            }
            + (0..<after).map { index in
                ListsMessage(
                    "$m\(messages + index)", in: room, from: ListsStore.alice, body: "message \(messages + index)",
                    at: joined + 86_400_000 + Int64(index) * 1_000)
            }
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<min(first + 500, events.count)]))
        }
        return store
    }

    /// The number of the join that names `row` when it is a folded line (`$j17` is 17).
    static func firstJoin(_ row: TimelineRowID) -> Int? {
        guard case .collapsed(first: .event(let event)) = row else {
            return nil
        }
        return Int(event.rawValue.dropFirst(2))
    }

    /// Whether `row` is a folded line of membership changes.
    static func isFoldedLine(_ row: TimelineItem?) -> Bool {
        if case .collapsedRun = row?.content { true } else { false }
    }

    /// The message rows among `rows`.
    static func messages(in rows: [TimelineItem]) -> Int {
        rows.filter { if case .message = $0.content { true } else { false } }.count
    }
}

/// The store's readers, with one message committed after a given read of a timeline page (the window's first read, or
/// a later one as it grows) and before its answer goes back: that answer predates the message, which reaches the
/// window's live query while the read still runs.
final class ArrivalAfterRead: SnapshotReading {
    /// The real readers.
    private let pool: any SnapshotReading
    /// The commit made after the chosen page's read.
    private let arrival: @Sendable () async -> Void
    /// Which read of a timeline page the commit follows (1 for the window's first).
    private let afterRead: Int
    /// The timeline pages read so far, and whether the commit was made.
    private let state = Mutex((pages: 0, done: false))

    /// Readers in front of `pool` that run `arrival` after the `afterRead`th read of a timeline page.
    init(_ pool: any SnapshotReading, afterRead: Int = 1, arrival: @escaping @Sendable () async -> Void) {
        self.pool = pool
        self.afterRead = afterRead
        self.arrival = arrival
    }

    /// Whether the message was committed.
    var arrived: Bool {
        state.withLock { $0.done }
    }

    /// Reads through the pool; after the chosen timeline page, commits the message before answering.
    func read<Value: Sendable>(
        _ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Versioned<Value> {
        let answer = try await pool.read(body)
        // A cancelled live query returns nil. Count actual pages even when the query
        // wraps them in an optional, so the arrival happens before its answer returns.
        let chosen = answer.value is TimelinePage && state.withLock { counted in
            counted.pages += 1
            guard counted.pages == afterRead, !counted.done else {
                return false
            }
            counted.done = true
            return true
        }
        if chosen {
            await arrival()
        }
        return answer
    }
}
