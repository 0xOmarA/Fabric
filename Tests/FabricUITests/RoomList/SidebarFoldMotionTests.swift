import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// B-24: a person's fold of a sidebar section moves, never snaps: its rows slide and fade over 250 ms and the section's
/// caret turns through its quarter over 150 ms (DESIGN §2.10); under Reduce Motion both swap at once.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SidebarFoldMotionTests {
    /// Folding the Rooms section, then unfolding it: each time the list asks the table for its slide over 250 ms and the
    /// header's caret is turning, on a manual clock the test moves four steps into the fold before unfolding, so the
    /// unfold turns back from part-way, where the caret is; the clock is waited on only while a turn runs, so a caret that
    /// snaps fails at once. With the Mac's Reduce Motion on, the rows and the caret take their places at once instead.
    @Test func aPersonsFoldSlidesTheRowsAndTurnsTheCaret() async throws {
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

        // Act
        list.toggle(.rooms)
        let folded = (list.rowMotion, header.caret.isTurning, header.caretPointsAhead)
        let steps = SectionCaretView.steps(for: 0.15)
        for _ in 0..<(folded.1 ? 4 : 0) {
            await clock.sleepers(atLeast: 1)
            await clock.advance(by: .seconds(0.15 / Double(steps)))
        }
        await clock.sleepers(atLeast: folded.1 ? 1 : 0)
        let partWay = header.caret.turn
        list.toggle(.rooms)
        let unfolded = (list.rowMotion, header.caret.isTurning, header.caretPointsAhead)
        window.close()
        await store.release()

        // Assert
        if reduced {
            #expect(folded.0 == .none && !folded.1 && unfolded.0 == .none && !unfolded.1)
        } else {
            #expect(folded.0 == .slide(seconds: 0.25), "the fold slides the rows: \(folded.0)")
            #expect(folded.1, "the caret turns over the fold instead of snapping")
            #expect(partWay > 0.05 && partWay < 0.95, "four steps in, the caret is part-way through the quarter: \(partWay)")
            #expect(unfolded.0 == .slide(seconds: 0.25), "the unfold slides the rows: \(unfolded.0)")
            #expect(unfolded.1, "the caret turns back over the unfold")
        }
        #expect(folded.2 && !unfolded.2)
    }
}
