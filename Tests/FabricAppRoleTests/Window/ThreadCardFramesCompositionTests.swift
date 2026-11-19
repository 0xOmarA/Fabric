import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The thread card, frame by frame (the owner's report of 2026-11-18, "the app seems to be full of these flickers"):
/// opened from a conversation, the card shows with its header and its root in its first frame, then its replies as the
/// thread is read (DESIGN.md 3.9, "the root when held"), never empty, never without its header, and never with fewer
/// rows than a frame before; closed, it goes in one frame. The conversation beside it keeps every message row's view.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadCardFramesCompositionTests {
    /// What the window shows now: the card, with its header and rows, and the conversation's rows.
    static func frame(of window: MainWindowController) -> String {
        window.window?.contentView?.layoutSubtreeIfNeeded()
        let messages = "messages with \(window.timeline.table.numberOfRows) rows"
        guard window.split.isRightCardShown else {
            return "\(messages), no card"
        }
        let header = window.sideCard.slots.controller(in: .header) === window.threadCard.headerSlot ? "its header" : "no header"
        return "\(messages), card with \(header) and \(window.threadCard.timeline.table.numberOfRows) rows"
    }

    /// The conversation's message rows that have a view, by row.
    static func views(of timeline: TimelineViewController) -> [TimelineRowID: ObjectIdentifier] {
        var views: [TimelineRowID: ObjectIdentifier] = [:]
        timeline.table.enumerateAvailableRowViews { view, _ in
            guard let row = view as? TimelineRowView, let id = row.item?.id else {
                return
            }
            views[id] = ObjectIdentifier(row)
        }
        return views
    }

    /// The root with three replies, opened and closed: the card's rows only grow while it opens (measured before the
    /// fix: the card's header over 0 rows, then 4 rows), it goes in one frame, and every message row on screen keeps
    /// its view.
    @Test func openingAndClosingTheThreadCardShowsItWholeOrNotAtAll() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3, laterMessages: 6)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let account = try #require(window.session?.surface.key)
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: window)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()
        let views = Self.views(of: window.timeline)

        // Act
        window.openThread(ThreadCardCompositionTests.root, in: TimelineKey(account: account, room: open.rooms[0], thread: .main))
        record()
        await open.scene.settle {
            record()
            return window.threadCard.timeline.displayed.contains { $0.id == .item(.event(ThreadCardCompositionTests.reply)) }
        }
        let opening = frames.dropFirst().map { frame in
            frame.split(separator: " ").reversed().dropFirst().first.flatMap { Int($0) } ?? -1
        }
        window.closeThread()
        record()
        await open.scene.settle {
            record()
            return ThreadCardCompositionTests.cardIsGone(open)
        }
        let after = Self.views(of: window.timeline)
        let lost = views.keys.filter { after[$0] != nil && after[$0] != views[$0] }
        await open.close()

        // Assert
        #expect(opening.first.map { $0 > 0 } == true, "the card's first frame shows rows: \(frames)")
        #expect(zip(opening, opening.dropFirst()).allSatisfy { $0 <= $1 }, "the card's rows only grow while it opens: \(frames)")
        #expect(frames.last == frames.first, "closed in one frame, as it was: \(frames)")
        #expect(!frames.contains { $0.contains("no header") || $0.hasSuffix(" 0 rows") }, "\(frames)")
        #expect(lost.isEmpty, "\(lost.prefix(4))")
    }

    /// The thread of "lunch at noon?" open, then the thread of "who is coming on friday?" opened in its place: the card
    /// stays open, and no frame shows it with its header over no row (measured before the fix: the card's 1 row, then
    /// 0 rows, then the other thread's 1 row).
    @Test func anotherThreadOpenedInTheOpenCardShowsNoEmptyFrame() async throws {
        // Arrange
        let open = try await ThreadsTabCardsCompositionTests.launch()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let account = try #require(window.session?.surface.key)
        let key = TimelineKey(account: account, room: open.rooms[0], thread: .main)
        let older = TimelineRowID.item(.event(ThreadsTabCardsCompositionTests.older))
        let newer = TimelineRowID.item(.event(ThreadsTabCardsCompositionTests.newer))
        window.openThread(ThreadsTabCardsCompositionTests.newer, in: key)
        await open.scene.settle { window.split.isRightCardShown && window.threadCard.timeline.displayed.contains { $0.id == newer } }
        var frames: [String] = []
        let record = {
            let now = Self.frame(of: window)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()

        // Act
        window.openThread(ThreadsTabCardsCompositionTests.older, in: key)
        record()
        await open.scene.settle {
            record()
            return window.threadCard.timeline.displayed.contains { $0.id == older }
        }
        await open.close()

        // Assert
        #expect(!frames.contains { $0.contains("no header") || $0.hasSuffix(" 0 rows") || $0.hasSuffix("no card") }, "\(frames)")
    }
}
