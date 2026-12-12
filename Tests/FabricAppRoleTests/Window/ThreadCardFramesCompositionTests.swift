import AppKit
import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricPlatform
import FabricPresentation
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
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
    /// The first frame of a thread card, in the turn its thread's first read answers, has a visible Close control that
    /// accessibility can press.
    @Test func closeWorksOnTheFirstThreadCardFrame() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch()
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let window = open.window
        let shell = try #require(window.window)
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)

        // Act
        window.openThread(ThreadCardCompositionTests.root, in: key)
        await open.scene.settle { window.split.isRightCardShown }
        shell.contentView?.layoutSubtreeIfNeeded()
        shell.contentView?.displayIfNeeded()
        let shown = window.split.isRightCardShown && window.threadCard.timeline.table.numberOfRows > 0
        let button = window.threadCard.header.close
        let drawn = !button.isHiddenOrHasHiddenAncestor && !button.frame.isEmpty
        let close = FilesTabAccessibilityTests.find(in: shell) { element in
            element.role == "AXButton" && element.labels.contains(L10n.threadCardClose())
        }
        let enabled = close?.enabled == true
        let pressed = close?.perform("AXPress") == true
        if pressed {
            await open.scene.settle { ThreadCardCompositionTests.cardIsGone(open) }
        }
        let closed = ThreadCardCompositionTests.cardIsGone(open)
        await open.close()

        // Assert
        #expect(shown && drawn)
        #expect(enabled && pressed && closed)
    }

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

    /// The root with three replies opens and closes at both the default and a remembered wide width, in a window wide
    /// enough for the wide card beside the list pane's share and the conversation's minimum. The card's rows only grow
    /// while it opens, it goes in one frame, and every message row on screen keeps its view.
    @Test(arguments: [CGFloat(400), 650])
    func openingAndClosingTheThreadCardShowsItWholeOrNotAtAll(width: CGFloat) async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3, laterMessages: 6)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        let nsWindow = try #require(window.window)
        nsWindow.setContentSize(NSSize(width: 1600, height: 900))
        nsWindow.layoutIfNeeded()
        window.split.preferredRightCardWidth = width
        let account = try #require(window.session?.surface.key)
        var frames: [String] = []
        var widths: [CGFloat] = []
        let record = {
            let now = Self.frame(of: window)
            if window.split.isRightCardShown {
                widths.append(window.shell.rightCard.card.frame.width)
            }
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
        #expect(!widths.isEmpty && widths.allSatisfy { abs($0 - width) < 0.5 }, "the card's open widths: \(widths)")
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

    @Test func cachedReplyDrawsInTheFirstFrameWhileThreadHistoryIsHeld() async throws {
        let open = try await ThreadCardCompositionTests.launch(streaming: true, orderReplies: false, reportedReplies: 2)
        let room = open.rooms[0]
        let root = ThreadCardCompositionTests.root
        let reply = ThreadCardCompositionTests.reply
        let relations = "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(root.rawValue)"
        open.scene.transport.hold(.get, relations)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let window = open.window
        let card = window.threadCard.timeline
        let row = try ThreadCardCompositionTests.rowView(of: root.rawValue, in: window.timeline)
        let button = try #require(row.accessibilityChildren()?.compactMap { $0 as? RepliesBarView }.first)

        var firstEvents: [EventId]?
        let applied = card.onApplied
        card.onApplied = {
            applied()
            let events = card.displayed.compactMap(\.shownEvent)
            if firstEvents == nil, events.contains(root) {
                firstEvents = events
            }
        }
        #expect(button.accessibilityPerformPress())
        await open.scene.settle { firstEvents != nil && open.scene.transport.count(.get, relations) == 1 }
        #expect(firstEvents == [root, reply])

        let history = #"{"chunk":[{"event_id":"\#(reply.rawValue)","room_id":"\#(room.rawValue)","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000200000,"content":{"msgtype":"m.text","body":"reply 0","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}}]}"#
        open.scene.transport.answerOnce(.get, relations, status: 200, body: history)
        await open.scene.settle {
            guard case .loaded(let loaded)? = card.model?.content else { return false }
            return loaded.output.storedThreadReplies.isEmpty && loaded.output.items.contains { $0.shownEvent == reply }
        }
        #expect(card.displayed.compactMap(\.shownEvent) == [root, reply])
        card.onApplied = applied
        await open.close()
    }

    /// A first visit has no thread order yet. The composer must follow all the replies already in the room
    /// from the first frame, even when the network is slow.
    @Test func aFirstVisitShowsTheStoredConversationWhileThreadHistoryIsHeld() async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 3, streaming: true, orderReplies: false, reportedReplies: 4)
        let room = open.rooms[0]
        let root = ThreadCardCompositionTests.root
        let expected = [root, ThreadCardCompositionTests.reply, try EventId("$reply1:fabric.test"), try EventId("$reply2:fabric.test")]
        let relations = "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(root.rawValue)"
        open.scene.transport.hold(.get, relations)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(room)
        let window = open.window
        let card = window.threadCard.timeline
        var first: [EventId]?
        let applied = card.onApplied
        card.onApplied = {
            applied()
            if first == nil, card.displayed.contains(where: { $0.shownEvent == root }) {
                first = card.displayed.compactMap(\.shownEvent)
            }
        }
        window.openThread(root, in: TimelineKey(account: open.account.key, room: room, thread: .main))
        await open.scene.settle { first != nil && open.scene.transport.count(.get, relations) == 1 }
        card.onApplied = applied
        #expect(first == expected)
        #expect(window.threadCard.timeline.displayed.compactMap(\.shownEvent) == expected)
        open.scene.transport.answerOnce(.get, relations, status: 200, body: #"{"chunk":[]}"#)
        await open.close()
    }

    @Test func aVisibleThreadOpensWithItsCachedRepliesInTheClickTurn() async throws {
        let open = try await ThreadCardCompositionTests.launch(replies: 3)
        await open.waitUntilOwned()
        let room = open.rooms[0]
        try await open.showRoomWithRows(room)
        let window = open.window
        let root = ThreadCardCompositionTests.root
        let conversation = TimelineKey(account: open.account.key, room: room, thread: .main)
        let thread = TimelineKey(account: open.account.key, room: room, thread: .thread(root: root))
        await open.scene.settle { window.preparedThreadOpenings.contains { $0.key == thread && $0.isCurrent } }

        window.openThread(root, in: conversation)
        let rows = window.threadCard.timeline.displayed.compactMap(\.shownEvent)
        let shown = window.split.isRightCardShown
        await open.close()

        #expect(shown)
        #expect(rows.first == root && rows.contains(ThreadCardCompositionTests.reply))
    }

    /// A switch to an unread root shows a holding card. Releasing the root opens its content before the reply history
    /// arrives, and the first reply joins the root in view when the separate history request completes.
    @Test func switchingThreadsShowsTheReadStateThenTheRootBeforeTheReplies() async throws {
        // Arrange
        let open = try await ThreadCardCompositionTests.launch(replies: 3, streaming: true)
        let room = open.rooms[0]
        let root = try EventId("$next:fabric.test")
        let reply = try EventId("$next-reply:fabric.test")
        let rootPath = "/_matrix/client/v3/rooms/\(room.rawValue)/event/\(root.rawValue)"
        let repliesPath = "/_matrix/client/v1/rooms/\(room.rawValue)/relations/\(root.rawValue)"
        open.scene.transport.hold(.get, rootPath)
        open.scene.transport.hold(.get, repliesPath)
        await open.waitUntilOwned()
        try await ThreadCardCompositionTests.openFromRepliesBar(open, rows: 4)
        let window = open.window
        let oldComposer = try #require(window.threadCard.composer)

        // Act
        window.openThread(root, in: TimelineKey(account: open.account.key, room: room, thread: .main))
        await open.scene.settle { open.scene.transport.count(.get, rootPath) == 1 }
        await open.scene.time.advance(by: .seconds(1))
        let pending = window.split.isRightCardShown && window.inspector.content == .thread(room, root: root) && window.threadCard.awaitsRoot
        let pendingHeader = window.sideCard.slots.controller(in: .header) === window.threadCard.headerSlot
        let hidPreviousThread = window.threadCard.content == nil && window.threadCard.composer == nil
        let rootEvent = #"{"event_id":"\#(root.rawValue)","room_id":"\#(room.rawValue)","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000300000,"content":{"msgtype":"m.text","body":"Another thread"}}"#
        open.scene.transport.answerOnce(.get, rootPath, status: 200, body: rootEvent)
        await open.scene.settle { window.threadCard.content?.root == root }
        let first = Self.frame(of: window)
        let firstRows = window.threadCard.timeline.displayed.map(\.id)
        let newComposer = window.threadCard.composer.map { $0 !== oldComposer } == true
        await open.scene.settle { open.scene.transport.count(.get, repliesPath) == 1 }
        let historyRequests = open.scene.transport.count(.get, repliesPath)
        let history = #"{"chunk":[{"event_id":"\#(reply.rawValue)","room_id":"\#(room.rawValue)","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000400000,"content":{"msgtype":"m.text","body":"A reply","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}}]}"#
        let timeline = window.threadCard.timeline
        let onApplied = timeline.onApplied
        var firstReplyViewport: (height: CGFloat, fitted: CGFloat, clip: CGRect, root: CGRect, reply: CGRect)?
        timeline.onApplied = { [weak timeline] in
            onApplied()
            guard let timeline, firstReplyViewport == nil,
                let replyIndex = timeline.displayed.firstIndex(where: { $0.shownEvent == reply })
            else {
                return
            }
            firstReplyViewport = (
                timeline.view.frame.height, timeline.table.rowsHeight + timeline.scrollView.contentInsets.top,
                timeline.scrollView.contentView.documentVisibleRect, timeline.table.rect(ofRow: 0), timeline.table.rect(ofRow: replyIndex))
        }
        open.scene.transport.answerOnce(.get, repliesPath, status: 200, body: history)
        await open.scene.settle { window.threadCard.timeline.displayed.contains { $0.shownEvent == reply } }
        timeline.onApplied = onApplied
        let finalRows = timeline.displayed.compactMap(\.shownEvent)
        await open.close()

        // Assert
        #expect(pending)
        #expect(pendingHeader)
        #expect(hidPreviousThread)
        #expect(newComposer)
        #expect(first.hasSuffix("card with its header and 1 rows"), "\(first)")
        #expect(firstRows == [.item(.event(root))])
        #expect(historyRequests == 1)
        #expect(finalRows == [root, reply])
        let viewport = try #require(firstReplyViewport)
        #expect(abs(viewport.height - viewport.fitted) < 0.5, "\(viewport)")
        #expect(viewport.clip.intersects(viewport.root) && viewport.clip.intersects(viewport.reply), "\(viewport)")
    }
}
