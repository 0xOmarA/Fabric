import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// A person's fold of a sidebar section changes its rows at once, as Slack's sidebar does, while the section's caret turns
/// through its quarter over Slack's turn; under Reduce Motion the caret swaps at once too.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarFoldMotionTests {
    /// Folding the Rooms section, then unfolding it: each time the table holds the new rows in the same turn and the
    /// header's caret is turning, on a manual clock the test moves two steps into the fold before unfolding, so the
    /// unfold turns back from part-way, where the caret is; the clock is waited on only while a turn runs, so a caret that
    /// snaps fails at once. With the Mac's Reduce Motion on, the caret takes its place at once instead.
    @Test func aPersonsFoldChangesTheRowsAtOnceAndTurnsTheCaret() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let alpha = SidebarListControllerTests.id("alpha"), beta = SidebarListControllerTests.id("beta")
        try await store.joinAll([ListsRoom(room: alpha, name: "Alpha"), ListsRoom(room: beta, name: "Beta")])
        let window = RoomListWindow(store: store)
        let list = window.list
        await window.run { list.displayed.count == 2 && window.scheduler.state == .paused }
        let reduced = DisplayOptions.reading(.shared).motion == .reduced
        let clock = ManualClock()
        let headerRow = try #require(list.rows.indices.first { index in
            if case .header(let header) = list.rows[index] { header.section == .rooms } else { false }
        })
        let header = try #require(list.table.rowView(atRow: headerRow, makeIfNecessary: true) as? SidebarSectionHeaderView)
        header.caret.pause = { try await clock.sleep(for: $0) }

        let rowsBefore = list.table.numberOfRows

        // Act
        list.toggle(.rooms)
        let folded = (list.table.numberOfRows, header.caret.isTurning, header.caretPointsAhead)
        let seconds = SectionCaretView.turnSeconds
        let steps = SectionCaretView.steps(for: seconds)
        for _ in 0..<(folded.1 ? 2 : 0) {
            await clock.sleepers(atLeast: 1)
            await clock.advance(by: .seconds(seconds / Double(steps)))
        }
        await clock.sleepers(atLeast: folded.1 ? 1 : 0)
        let partWay = header.caret.turn
        list.toggle(.rooms)
        let unfolded = (list.table.numberOfRows, header.caret.isTurning, header.caretPointsAhead)
        window.close()
        await store.release()

        // Assert
        #expect(folded.0 < rowsBefore && unfolded.0 == rowsBefore, "the rows fold and unfold in the toggle's turn")
        if reduced {
            #expect(!folded.1 && !unfolded.1)
        } else {
            #expect(folded.1, "the caret turns over the fold instead of snapping")
            #expect(partWay > 0.05 && partWay < 0.95, "two steps in, the caret is part-way through the quarter: \(partWay)")
            #expect(unfolded.1, "the caret turns back over the unfold")
        }
        #expect(folded.2 && !unfolded.2)
    }
}
