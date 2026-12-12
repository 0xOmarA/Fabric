import AppKit
import FabricAppRole
import FabricComponents
import FabricCore
import FabricStrings
import FabricTestScratchTesting
import FabricUI
import Testing

/// The Files tab's grid under a window resize (DECISIONS.md, Motion; the viewer helper's B-30 line): a resize that adds a
/// column keeps the tiles at their measured size, and the new grid is final in the first frame, with no tile
/// moving afterwards and the file that led the visible rows still on screen.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct FilesTabResizeTests {
    /// The media menu and the empty-state wording must leave the category buttons usable.
    @Test func shortWindowsKeepTheControlsAndEmptyMessageSeparate() async throws {
        let (open, tab) = try await FilesTabPointerTests.filesTab()
        let window = try #require(open.window.window)
        window.setContentSize(CGSize(width: 472, height: 480))
        window.layoutIfNeeded()
        tab.view.layoutSubtreeIfNeeded()
        let filter = tab.filterButton.frame
        #expect(tab.pills.allSatisfy { !$0.frame.intersects(filter) })
        #expect(tab.gridArea.frame.minY > filter.maxY)
        tab.choose(FilesTabSegment.links)
        await open.scene.settle { tab.stateView is TextStateView }
        let empty = try #require(tab.stateView as? TextStateView)
        tab.view.layoutSubtreeIfNeeded()
        let title = try #require(empty.titleLabel)
        let frame = title.convert(title.bounds, to: tab.view)
        let bottom = tab.pills.map(\.frame.maxY).max() ?? 0
        await open.close()
        #expect(frame.minY > bottom)
    }

    /// A file search that excludes the final tile has a way straight back to the same segment.
    @Test func clearingAnUnmatchedFileSearchRestoresTheGrid() async throws {
        let (open, tab) = try await FilesTabPointerTests.filesTab()
        let ids = tab.shownEntries.map(\.id)
        tab.searchField.stringValue = "missing-file-1234"
        _ = tab.searchField.sendAction(tab.searchField.action, to: tab.searchField.target)
        let empty = try #require(tab.stateView as? TextStateView)
        let clear = try #require(empty.buttons.first)
        #expect(empty.titleLabel?.stringValue == L10n.searchNoResults())
        #expect(tab.shownEntries.isEmpty)
        clear.performClick(nil)
        #expect(tab.searchField.stringValue.isEmpty)
        #expect(tab.stateView == nil && tab.shownEntries.map(\.id) == ids)
        await open.close()
    }

    /// How many columns the laid-out tiles stand in, read from their window frames (only tiles near the visible rows are
    /// laid out).
    static func columns(in tab: FilesTabViewController, of ids: [EventId]) -> Int {
        Set(ids.compactMap { tab.windowFrame(of: $0)?.minX.rounded() }).count
    }

    /// Whether any layer under the grid still runs an animation.
    static func moving(_ view: NSView) -> Bool {
        if view.layer?.animationKeys()?.isEmpty == false {
            return true
        }
        return view.subviews.contains { moving($0) }
    }

    /// Widening the window 2 pt at a time, the run loop never turning between steps: some step shows a column more
    /// than the grid had, in the same pass as the resize, with no tile animating, every tile of one side, and the file
    /// at the top of the scrolled grid still shown. A reflow that waits for a transition never shows the new column
    /// here. The window is on screen, as the grid's reflow differs off it, yet seen by nobody and closed to the pointer:
    /// behind every window, transparent, with no activation.
    @Test func aColumnAddedByAResizeLandsInOneFrame() async throws {
        // Arrange
        let (open, tab) = try await FilesTabPointerTests.filesTab()
        let window = try #require(open.window.window)
        let ids = tab.shownEntries.map(\.id)
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderBack(nil)
        window.setContentSize(CGSize(width: 900, height: 700))
        window.layoutIfNeeded()
        let scroll = try #require(tab.grid.enclosingScrollView)
        let clip = scroll.contentView
        clip.scroll(to: CGPoint(x: 0, y: 3 * 168))
        scroll.reflectScrolledClipView(clip)
        window.layoutIfNeeded()
        let shown = clip.convert(clip.bounds, to: nil)
        let leading = try #require(ids.first { tab.windowFrame(of: $0).map { shown.contains(CGPoint(x: $0.midX, y: $0.maxY - 1)) } == true })
        let before = Self.columns(in: tab, of: ids)
        var step: (columns: Int, moving: Bool, sides: Set<CGFloat>, leadingShown: Bool)?

        // Act
        var width: CGFloat = 900
        while step == nil, width < 1_500 {
            width += 2
            window.setContentSize(CGSize(width: width, height: 700))
            window.layoutIfNeeded()
            let columns = Self.columns(in: tab, of: ids)
            if columns != before {
                let visible = clip.convert(clip.bounds, to: nil)
                step = (columns, Self.moving(tab.grid), Set(ids.compactMap { tab.windowFrame(of: $0)?.width.rounded() }),
                        tab.windowFrame(of: leading).map { visible.intersects($0) } == true)
            }
        }
        window.orderOut(nil)
        await open.close()

        // Assert
        let added = try #require(step, "no step from 900 to 1500 pt showed an added column in the pass of its resize")
        #expect(added.columns == before + 1)
        #expect(!added.moving, "a tile was still moving after the resize that added a column")
        #expect(added.sides.count == 1, "tiles of different sides in the step that added a column: \(added.sides)")
        #expect(added.leadingShown, "the file that led the visible rows left the screen")
    }
}
