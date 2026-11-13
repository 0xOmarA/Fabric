import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Testing

@testable import FabricUI

/// What the hover costs while the pointer rests over a long transcript that scrolls, and while it moves within one
/// message (`HoverWork`): a few window hit tests per scroll frame or move, no redraw while the hovered message stays the
/// same, and no walk over the loaded rows beyond those on screen, however many rows the table holds. Row I1 measures
/// scrolling smoothness with no pointer over the window, so only this test sees the hover's share.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct HoverCostTests {
    /// The pointer rests over a message of a 200-message transcript whose table holds every row view (as after a long
    /// scroll back), and the transcript scrolls 3 pt a frame for 40 frames: each frame costs at most 3 hit tests and
    /// walks at most the rows on screen, and the two rows whose hover look it moves in a frame where the hovered message
    /// changes; a frame where the hovered message stays the same redraws nothing.
    @Test func scrollingUnderARestingPointerCostsAFewHitTestsAndRedrawsNothingUnchanged() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 200, threadOn: 196)
        let timeline = scene.window.timeline
        for index in timeline.displayed.indices {
            _ = timeline.table.rowView(atRow: index, makeIfNecessary: true)
        }
        let pointer = PointerPath(window: scene.window.window)
        let resting = scene.inLowerRowAwayFromBar
        pointer.move(to: resting)
        timeline.pointerSource = { resting }

        // Act
        var frames: [(hitTests: Int, lookChanges: Int, rowVisits: Int, onScreen: Int, loaded: Int, changed: Bool)] = []
        for _ in 0..<40 {
            let before = timeline.hoveredItem
            HoverWork.reset()
            scene.scroll(by: 3)
            let onScreen = timeline.table.rows(in: timeline.scrollView.contentView.documentVisibleRect).length
            var loaded = 0
            timeline.table.enumerateAvailableRowViews { _, _ in loaded += 1 }
            frames.append((HoverWork.hitTests, HoverWork.lookChanges, HoverWork.rowVisits, onScreen, loaded, timeline.hoveredItem != before))
        }
        await scene.close()

        // Assert
        let unchanged = frames.filter { !$0.changed }
        #expect(frames.contains { $0.loaded > 3 * $0.onScreen }, "the table holds far more rows than show: \(frames.map(\.loaded))")
        #expect(unchanged.count > 20, "most frames keep the hovered message: \(frames.map(\.changed))")
        #expect(frames.allSatisfy { $0.hitTests <= 3 }, "hit tests per frame: \(frames.map(\.hitTests))")
        #expect(
            frames.allSatisfy { $0.rowVisits <= $0.onScreen + 2 }, "row visits per frame against rows on screen: \(frames.map { ($0.rowVisits, $0.onScreen) })")
        #expect(unchanged.allSatisfy { $0.lookChanges == 0 }, "redraws in frames that kept the hovered message: \(unchanged.map(\.lookChanges))")
    }

    /// The pointer moves 2 pt at a time within one message, 30 moves: each move costs one hit test, walks no row and
    /// redraws nothing.
    @Test func movingWithinOneMessageCostsOneHitTestAndRedrawsNothing() async throws {
        // Arrange
        let scene = try await HoverScene.make(direction: .leftToRight, messages: 200)
        let pointer = PointerPath(window: scene.window.window)
        let start = scene.inLowerRowAwayFromBar
        pointer.move(to: start)

        // Act
        var moves: [(hitTests: Int, lookChanges: Int, rowVisits: Int)] = []
        for step in 1...30 {
            HoverWork.reset()
            pointer.move(to: CGPoint(x: start.x - CGFloat(step) * 2, y: start.y))
            moves.append((HoverWork.hitTests, HoverWork.lookChanges, HoverWork.rowVisits))
        }
        let hovered = scene.state()
        await scene.close()

        // Assert
        #expect(hovered == scene.hoveredLower, "\(hovered)")
        #expect(moves.allSatisfy { $0.hitTests == 1 && $0.lookChanges == 0 && $0.rowVisits == 0 }, "\(moves)")
    }
}
