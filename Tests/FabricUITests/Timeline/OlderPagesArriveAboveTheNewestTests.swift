import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// A person reading a conversation's newest messages sees none of them move while older pages arrive above, whether
/// the history sync writes them into the store or the list asked for them (row B33, 2026-11-23: on the rebuilt UI the
/// newest messages dropped 836 pt down the window when older ones loaded above).
@MainActor
@Suite(.scratchDirectory)
struct OlderPagesArriveAboveTheNewestTests {
    /// The room.
    static let room = try! RoomId("!pages:example.org")
    /// The first message's time.
    static let start: Int64 = 1_756_000_000_000

    /// The conversation's 43 messages from Alice, oldest first, a second apart.
    static let messages = (0..<43).map {
        ListsMessage("$p\($0)", in: room, from: ListsStore.alice, body: "message \($0)", at: start + Int64($0) * 1_000)
    }

    /// The rows of the three newest messages.
    static let newest = (40..<43).map { TimelineRowID.item(.event(try! EventId("$p\($0)"))) }

    /// The account's own message, before every message of Alice's: its read position, so everything after it is unread.
    static let ownMessage = ListsMessage("$mine", in: room, from: ListsStore.me, body: "where I stopped", at: start - 1_000)

    /// A store whose first sync of the room is limited to its 20 newest messages, with a gap before them.
    static func store() async throws -> ListsStore {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Pages", members: [ListsStore.alice])
        try await store.syncLimited(Array(messages[23...]), prevBatch: "t-before-23")
        return store
    }

    /// The gap the list asked to fill.
    static func gap(asked pagination: ListsPagination) throws -> GapID {
        try #require(
            pagination.demands.lazy.compactMap { demand -> GapID? in
                if case .visibleGap(let gap, _) = demand { gap } else { nil }
            }.first)
    }

    /// The tops of the newest messages' rows from the top of the pane.
    static func tops(in window: TimelineWindow) -> [CGFloat?] {
        let places = window.visibleOffsets()
        return newest.map { places[$0]?.offset }
    }

    /// One page of 23 older messages fills the gap after the list settled: the newest messages stay where they were.
    @Test func aPageArrivingAboveLeavesTheNewestWhereTheyWere() async throws {
        // Arrange
        let store = try await Self.store()
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let gap = try Self.gap(asked: window.pagination)
        let before = Self.tops(in: window)
        let rows = window.timeline.displayed.count

        // Act
        let drained = model.statistics.recordsDrained
        try await store.fill(gap, with: Array(Self.messages[..<23]), in: Self.room, end: nil)
        await FoldedNewestStretchTests.untilTheCommitReaches(model, in: window, after: drained)
        let run = await window.settle(model)
        let after = Self.tops(in: window)

        // Assert
        #expect(window.timeline.displayed.count > rows, "the page showed: \(rows) rows, then \(window.timeline.displayed.count)")
        #expect(before.allSatisfy { $0 != nil }, "the newest were on screen: \(before)")
        #expect(zip(before, after).allSatisfy { was, now in was.flatMap { was in now.map { abs($0 - was) < 0.5 } } ?? false }, "before \(before), after \(after)")
        #expect(run.problems.isEmpty, "\(run.problems)")
        window.close()
        await store.release()
    }

    /// Everything after the account's own message is unread and the first unread message is not stored, so the conversation
    /// opens at its newest messages (row B33's conversation). Once the person scrolled, the page that brings the first
    /// unread message, and with it the New line, arrives above them and leaves them where they were; without a scroll it
    /// lands at the first unread (`UnreadOpeningLandsWhenItsPositionArrivesTests`, B46).
    @Test func thePageThatBringsTheFirstUnreadAfterAScrollLeavesTheNewestWhereTheyWere() async throws {
        // Arrange
        let store = try await Self.store()
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room, anchor: .readPosition)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let gap = try Self.gap(asked: window.pagination)
        model.keepOpeningPosition()
        _ = await window.settle(model)
        let before = Self.tops(in: window)
        let lineBefore = window.timeline.displayed.contains { $0.content == .readMarker }

        // Act
        let drained = model.statistics.recordsDrained
        try await store.fill(gap, with: [Self.ownMessage] + Array(Self.messages[..<23]), in: Self.room, end: nil)
        await FoldedNewestStretchTests.untilTheCommitReaches(model, in: window, after: drained)
        let run = await window.settle(model)
        let after = Self.tops(in: window)
        let lineAfter = window.timeline.displayed.contains { $0.content == .readMarker }

        // Assert
        #expect(!lineBefore && lineAfter, "the New line came with the page: before \(lineBefore), after \(lineAfter)")
        #expect(before.allSatisfy { $0 != nil }, "the newest were on screen: \(before)")
        #expect(zip(before, after).allSatisfy { was, now in was.flatMap { was in now.map { abs($0 - was) < 0.5 } } ?? false }, "before \(before), after \(after)")
        #expect(run.problems.isEmpty, "\(run.problems)")
        window.close()
        await store.release()
    }

    /// Two pages fill the gap back to back, the second while the list still lays out the first (the history sync asks
    /// for three pages at once): the newest messages stay where they were.
    @Test func pagesArrivingWhileTheListLaysOutLeaveTheNewestWhereTheyWere() async throws {
        // Arrange
        let store = try await Self.store()
        let window = TimelineWindow(store: store)
        let model = window.model(of: Self.room)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let gap = try Self.gap(asked: window.pagination)
        let before = Self.tops(in: window)

        // Act
        let drained = model.statistics.recordsDrained
        let asked = window.pagination.demands.count
        try await store.fill(gap, with: Array(Self.messages[12..<23]), in: Self.room, end: "t-before-12")
        await FoldedNewestStretchTests.untilTheCommitReaches(model, in: window, after: drained)
        await window.run { window.pagination.demands.count > asked }
        let next = try #require(window.pagination.demands.dropFirst(asked).lazy.compactMap { demand -> GapID? in
            if case .visibleGap(let gap, _) = demand { gap } else { nil }
        }.last)
        let drainedAgain = model.statistics.recordsDrained
        try await store.fill(next, with: Array(Self.messages[..<12]), in: Self.room, end: nil)
        await FoldedNewestStretchTests.untilTheCommitReaches(model, in: window, after: drainedAgain)
        let run = await window.settle(model)
        let after = Self.tops(in: window)

        // Assert
        #expect(before.allSatisfy { $0 != nil }, "the newest were on screen: \(before)")
        #expect(zip(before, after).allSatisfy { was, now in was.flatMap { was in now.map { abs($0 - was) < 0.5 } } ?? false }, "before \(before), after \(after)")
        #expect(run.problems.isEmpty, "\(run.problems)")
        window.close()
        await store.release()
    }
}
