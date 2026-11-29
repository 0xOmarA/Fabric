import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// The owner's R10 (window check B46, N28W-3): a conversation with unread messages opens at the first of them, under the
/// New line, even when it opens before its read position is stored. Here the account's own message, its only read
/// position, is in the gap before the first sync's 20 newest messages, as when one sync brings more messages than its
/// limit: the conversation first shows its newest messages, and when the page bringing its position arrives (the history
/// sync, no scroll or key of the person's) it lands at the first unread message once, in one update, as a late unread
/// choice does (build 48). Before this, the page arriving above the rows drawn kept the list at its newest messages
/// while the New line stood 858 pt above (gate 110, B46 run 2).
@MainActor
@Suite(.scratchDirectory)
struct UnreadOpeningLandsWhenItsPositionArrivesTests {
    /// The first unread message's row.
    static let firstUnread = TimelineRowID.item(.event(try! EventId("$p0")))

    /// Mistake: the conversation stays at its newest messages when its read position arrives later from history.
    @Test func anOpeningBeforeItsPositionIsStoredLandsAtTheFirstUnread() async throws {
        // Arrange
        let store = try await OlderPagesArriveAboveTheNewestTests.store()
        let window = TimelineWindow(store: store)
        let model = window.model(of: OlderPagesArriveAboveTheNewestTests.room, anchor: .readPosition)
        window.timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let gap = try OlderPagesArriveAboveTheNewestTests.gap(asked: window.pagination)
        let newestBefore = OlderPagesArriveAboveTheNewestTests.tops(in: window)

        // Act
        let drained = model.statistics.recordsDrained
        let page = [OlderPagesArriveAboveTheNewestTests.ownMessage] + Array(OlderPagesArriveAboveTheNewestTests.messages[..<23])
        try await store.fill(gap, with: page, in: OlderPagesArriveAboveTheNewestTests.room, end: nil)
        await FoldedNewestStretchTests.untilTheCommitReaches(model, in: window, after: drained)
        let run = await window.settle(model)
        let shown = window.visibleOffsets()
        let line = window.timeline.displayed.first { $0.content == .readMarker }?.id

        // Assert
        #expect(newestBefore.allSatisfy { $0 != nil }, "the opening drew its newest messages first: \(newestBefore)")
        #expect(shown[Self.firstUnread] != nil, "the first unread message is not on screen: \(shown.keys.count) rows")
        #expect(line.map { shown[$0] != nil } ?? false, "the New line is not on screen")
        #expect(run.swaps.isEmpty, "\(run.swaps)")
        #expect(run.moves.count <= 1, "the landing took more than one update: \(run.moves)")
        window.close()
        await store.release()
    }
}
