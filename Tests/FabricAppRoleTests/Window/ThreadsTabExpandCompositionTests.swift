import AppKit
import FabricAppRole
import FabricComponents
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
    /// The thread's replies: two show in the card, four behind "Show 4 more replies".
    static let replies = 6

    /// Empty rows carry the card background and its accessible top, without stashing a reply editor on every edge.
    @Test func replyEditorsHaveTheirOwnReusePool() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: Self.replies)
        try await open.showRoomWithRows(open.rooms[0])

        // Act
        open.window.perform(.threads)
        await open.scene.settle { open.window.threadsTab?.rows.contains { $0.id.place == .reply } == true }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        func row(_ place: ThreadsTabRowKey.Place) throws -> NSTableRowView {
            let index = try #require(tab.rows.firstIndex { $0.id.place == place })
            return try #require(tab.table.rowView(atRow: index, makeIfNecessary: true))
        }
        let reply = try row(.reply)
        let more = try row(.more)

        // Assert
        #expect(reply.identifier != more.identifier)
        #expect(reply.subviews.contains { $0 is ThreadCardRowFace })
        for place in [ThreadsTabRowKey.Place.top, .bottom] {
            let edge = try row(place)
            #expect(edge.identifier != reply.identifier)
            #expect(!edge.subviews.contains { $0 is ThreadCardRowFace })
        }
        await open.close()
    }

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
        let link = try #require(Self.moreLink(in: tab.table.rowView(atRow: index, makeIfNecessary: true)))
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

    /// Finds the visible native More button mounted by the card face.
    static func moreLink(in row: NSTableRowView?) -> NSButton? {
        let face = row?.subviews.compactMap { $0 as? ThreadCardRowFace }.first
        return face?.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden }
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

    /// A thread never opened has no stored order: its card previews the newest replies by ID, and "Show N more replies"
    /// opens the thread in the thread card (which seeds the order) instead of expanding nothing.
    @Test func showMoreRepliesOnAThreadNeverOpenedOpensItsThread() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let root = try EventId("$fresh:fabric.test")
        let relation = #""m.relates_to":{"rel_type":"m.thread","event_id":"$fresh:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$fresh:fabric.test"}}"#
        let messages = [SceneMessage.text(root.rawValue, in: room, body: "never opened", at: 1_700_000_100_000)]
            + (1...3).map { index in
                SceneMessage(
                    room: room, id: "$fresh\(index):fabric.test", type: "m.room.message", content: #"{"msgtype":"m.text","body":"reply \#(index)",\#(relation)}"#,
                    timestamp: 1_700_000_100_000 + Int64(index) * 10_000)
            }
        let open = try await OpenWindow.launch(rooms: 1, extra: messages)
        try await open.showRoomWithRows(open.rooms[0])
        open.window.perform(.threads)
        await open.scene.settle { open.window.threadsTab?.rows.contains { $0.id.root == root && $0.id.place == .more } == true }
        let tab = try #require(open.window.threadsTab)
        tab.view.layoutSubtreeIfNeeded()
        let index = try #require(tab.rows.firstIndex { $0.id.root == root && $0.id.place == .more })
        let link = try #require(Self.moreLink(in: tab.table.rowView(atRow: index, makeIfNecessary: true)))

        // Act
        link.performClick(nil)
        await open.scene.settle { open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) } }
        let opened = open.window.threadCard.timeline.displayed.contains { $0.id == .item(.event(root)) }
        await open.close()

        // Assert
        #expect(opened)
    }
}
