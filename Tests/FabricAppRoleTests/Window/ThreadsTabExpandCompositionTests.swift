import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The Threads tab's "Show N more replies" in the production window (R8, as Slack's Threads view expands a thread in
/// place): pressing it shows the card's older replies above the newest one, in the card, without opening the thread
/// panel. At every frame from the press until the card holds every reply, the card's root keeps its top where it was on
/// screen, every row view is on its row, and no row repeats in the tab's table. Nothing is sent: no receipt, read marker
/// or typing notice leaves.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabExpandCompositionTests {
    /// The thread's replies: one shows in the card, five behind "Show 5 more replies".
    static let replies = 6

    @Test func showMoreRepliesExpandsTheCardInPlaceFrameByFrame() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: Self.replies)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.threads)
        let thread = ThreadCardCompositionTests.root
        let root: ThreadsTabRowKey.Place = .row(.item(.event(thread)))
        let more: ThreadsTabRowKey.Place = .more
        await open.scene.settle { open.window.threadsTab?.rows.contains { $0.id.root == thread && $0.id.place == more } == true }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        let top = try #require(Self.top(of: root, in: tab))
        let index = try #require(tab.rows.firstIndex { $0.id.root == thread && $0.id.place == more })
        let link = try #require(tab.table.rowView(atRow: index, makeIfNecessary: true)?.subviews.compactMap { $0 as? NSButton }.first)
        let sentBefore = Self.seenByOthers(in: open)
        var frames: [String] = []

        // Act
        link.performClick(nil)
        await open.scene.settle {
            tab.view.layoutSubtreeIfNeeded()
            frames += Self.faults(in: tab, root: root, top: top)
            return Self.replyRows(in: tab) == Self.replies
        }
        tab.view.layoutSubtreeIfNeeded()
        frames += Self.faults(in: tab, root: root, top: top).map { "settled: \($0)" }
        let shown = Self.replyRows(in: tab)
        let moreLeft = tab.rows.contains { $0.id.root == thread && $0.id.place == more }
        let panelOpen = open.window.threadCard.timeline.displayed.isEmpty == false
        let sentAfter = Self.seenByOthers(in: open)
        await open.close()

        // Assert
        #expect(shown == Self.replies)
        #expect(!moreLeft)
        #expect(!panelOpen)
        #expect(frames.isEmpty, "\(frames.count) faults: \(frames.prefix(4))")
        #expect(sentAfter == sentBefore)
    }

    /// The top of the row at `place` of the thread's card from the top of the tab's visible area, when the table holds it.
    static func top(of place: ThreadsTabRowKey.Place, in tab: ThreadListViewController) -> CGFloat? {
        guard let index = tab.rows.firstIndex(where: { $0.id.root == ThreadCardCompositionTests.root && $0.id.place == place }), let clip = tab.table.enclosingScrollView?.contentView else {
            return nil
        }
        return tab.table.rect(ofRow: index).minY - clip.bounds.minY
    }

    /// What is wrong with the tab now: the root moved, a row view is off its row, or a row repeats.
    static func faults(in tab: ThreadListViewController, root: ThreadsTabRowKey.Place, top: CGFloat) -> [String] {
        var faults: [String] = []
        if let now = Self.top(of: root, in: tab) {
            if abs(now - top) > 0.5 {
                faults.append("the root moved from \(top) to \(now)")
            }
        } else {
            faults.append("the root left the table")
        }
        if Set(tab.rows.map(\.id)).count != tab.rows.count {
            faults.append("a row repeats")
        }
        tab.table.enumerateAvailableRowViews { view, row in
            let rect = tab.table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                faults.append("row view \(row) at \(view.frame.minY) on \(rect.minY)")
            }
        }
        return faults
    }

    /// The thread's reply rows the tab shows.
    static func replyRows(in tab: ThreadListViewController) -> Int {
        tab.rows.count { row in
            guard case .row(let item) = row.part, case .item(.event(let event)) = item.id else {
                return false
            }
            return event != ThreadCardCompositionTests.root
        }
    }

    /// What another person could see that the scene's server received: receipts, read markers and typing notices.
    static func seenByOthers(in open: OpenWindow) -> [String] {
        open.scene.transport.paths.filter { $0.contains("/receipt/") || $0.contains("/read_markers") || $0.contains("/typing/") }
    }
}
