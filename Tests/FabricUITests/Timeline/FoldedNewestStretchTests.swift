import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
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
    /// The room.
    static let room = try! RoomId("!folded:example.org")
    /// The first message's time: late August 2025.
    static let start: Int64 = 1_756_000_000_000

    /// Opened at its newest end, a conversation whose newest 450 stored events (more than the 400 stored rows a window
    /// moved by 100 held before) are joins shows the folded line at the bottom with the messages before it above, and
    /// settles.
    @Test func aNewestStretchThatFoldsToOneLineFillsTheListAndSettles() async throws {
        // Arrange
        let store = try await Self.store(messages: 150, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.anchor == .liveEnd)
        #expect(Self.isFoldedLine(rows.last))
        #expect(Self.messages(in: rows) > 0)
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// With joins and leaves hidden the newest 450 stored events draw no row at all: the list, empty at first, still
    /// asks for older rows, and the window grows through the stretch in three reads (100, 300 and 700 stored rows: each
    /// step adds a page and as many rows again as drew nothing) and two updates of the list, then settles at the newest
    /// message.
    @Test func aNewestStretchThatDrawsNothingIsReadThroughInThreeReads() async throws {
        // Arrange
        let store = try await Self.store(messages: 1_000, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, churn: .hidden)

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.statistics.readsStarted == 3)
        #expect(model.windowRows.value == 700)
        #expect(run.updates.count <= 2)
        #expect(model.anchor == .liveEnd)
        #expect(rows.last?.id == .item(.event(try EventId("$m999"))))
        #expect(Self.messages(in: rows) == 250)
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// The bound: a newest stretch that draws nothing and is longer than the window's cap of stored rows (1,000 here; the
    /// app's is `TimelineRows.storedCap`, 10,000) is read in four reads (100, 300, 700, 1,000 stored rows), never holds
    /// more than the cap, applies no update to the list (nothing it read draws a row) and settles there.
    @Test func aStretchLongerThanTheCapIsReadToTheCapAndSettles() async throws {
        // Arrange
        let store = try await Self.store(messages: 300, joins: 1_200)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, churn: .hidden, storedRowCap: 1_000)

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.statistics.readsStarted == 4)
        #expect(model.windowRows.value == 1_000)
        #expect(run.updates.isEmpty)
        #expect(model.anchor == .liveEnd)
        window.close()
        await store.release()
    }

    /// A conversation whose every stored event draws nothing (only joins, hidden) is read to its first stored event and
    /// settles without asking for more.
    @Test func aConversationWhoseEveryEventDrawsNothingSettles() async throws {
        // Arrange
        let store = try await Self.store(messages: 0, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, churn: .hidden)

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)

        // Assert
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(model.olderRows == .none)
        #expect(model.statistics.readsStarted <= 3)
        window.close()
        await store.release()
    }

    /// Scrolling up from the newest messages through a folded stretch in the middle of history (400 messages, 450 joins,
    /// 400 messages) reaches the oldest message: at every step the list settles, never shows a set of rows twice and
    /// never hands the list back and forth. Only swaps are checked: on develop too, a window growing while the list sits
    /// at its top moves the rows on screen by a day line's height (the day line above the first message takes a new
    /// identity as older rows of its day arrive), a fault of the update's anchoring, not of the window's size.
    @Test func scrollingUpThroughAFoldedStretchInHistoryReachesTheOldestMessage() async throws {
        // Arrange
        let store = try await Self.store(messages: 400, joins: 450, after: 400)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        let opened = await window.settle(model)
        var problems = opened.swaps
        var sawFoldedLine = false
        let oldest = TimelineRowID.item(.event(try EventId("$m0")))

        // Act
        for _ in 0..<40 where !window.timeline.displayed.contains(where: { $0.id == oldest }) {
            let clip = window.timeline.scrollView.contentView
            clip.scroll(to: .zero)
            window.timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
            let step = await window.settle(model)
            problems += step.swaps
            sawFoldedLine = sawFoldedLine || window.timeline.displayed.contains { Self.isFoldedLine($0) }
        }

        // Assert
        #expect(problems.isEmpty, "\(problems)")
        #expect(window.timeline.displayed.contains { $0.id == oldest })
        #expect(sawFoldedLine)
        window.close()
        await store.release()
    }

    /// A jump to a join inside the folded stretch (a link, a search result) opens the window around it: the list shows
    /// the folded line with messages on both sides and settles without swapping (swaps only, as in the test above). The
    /// window grows from its own rows and drops none while it draws too few: the folded line's first join (which names
    /// it) never becomes a newer one from one update to the next.
    @Test func aJumpIntoAFoldedStretchSettlesAroundIt() async throws {
        // Arrange
        let store = try await Self.store(messages: 600, joins: 450, after: 600)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, anchor: .around(try EventId("$j225")))

        // Act
        window.timeline.show(model, history: window.pagination)
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        // Assert
        #expect(run.swaps.isEmpty, "\(run.swaps)")
        let firstJoins = run.updates.compactMap { update in update.rows.lazy.compactMap(Self.firstJoin).first }
        #expect(firstJoins.count >= 2)
        #expect(zip(firstJoins, firstJoins.dropFirst()).allSatisfy { $0 >= $1 }, "\(firstJoins)")
        #expect(rows.contains { Self.isFoldedLine($0) })
        #expect(Self.messages(in: rows) > 0)
        window.close()
        await store.release()
    }

    /// A message arriving after the window grew through the folded stretch shows at the bottom, and the list settles
    /// again without swapping or moving what was on screen.
    @Test func aMessageArrivingAfterTheWindowGrewShowsAndTheListSettles() async throws {
        // Arrange
        let store = try await Self.store(messages: 150, joins: 450)
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        let opened = await window.settle(model)

        // Act
        try await store.sync([ListsMessage("$late", in: Self.room, from: ListsStore.alice, body: "late", at: Self.start + 86_400_000 * 19)])
        let run = await window.settle(model)
        let rows = window.timeline.displayed

        // Assert
        #expect(opened.problems.isEmpty, "\(opened.problems)")
        #expect(run.problems.isEmpty, "\(run.problems)")
        #expect(rows.last?.id == .item(.event(try EventId("$late"))))
        #expect(window.timeline.isPinnedToLiveEdge)
        window.close()
        await store.release()
    }

    /// A store holding the room with `messages` messages from late August 2025, then `joins` joins of as many people
    /// eighteen days later, then `after` more messages, in sync commits of 500 events (a commit as long as the sync's
    /// limit would read as cut short and leave a gap).
    static func store(messages: Int, joins: Int, after: Int = 0) async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Folded", members: [ListsStore.alice])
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
