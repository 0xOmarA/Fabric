import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The Threads tab as Slack's Threads view (the owner's report of 2026-11-17: "quite bad and for sure doesn't match what
/// Slack has"; DESIGN.md C54, `threads/028`): one card per thread, most recently active first, the root and two newest
/// replies drawn by the conversation's own row view, "Show N more replies" for the rest; a reply arriving moves its card
/// to the top while every row on screen keeps its view, its configuration and its place, update by update; the arrow
/// keys open no thread.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadsTabCardsCompositionTests {
    /// The room.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The older thread's root, with two replies.
    nonisolated static let older = try! EventId("$older:fabric.test")
    /// The newer thread's root, with one reply.
    nonisolated static let newer = try! EventId("$newer:fabric.test")
    /// The sync path.
    static let syncPath = "/_matrix/client/v3/sync"
    /// The room's server thread list.
    static let threadsPath = "/_matrix/client/v1/rooms/!room0:fabric.test/threads"

    /// Each thread is a card: its top, its root and its two newest replies as `TimelineRowView`s (the conversation's rows),
    /// a short exchange shown in full, its bottom; the newer thread first. Nothing was reloaded but the
    /// first rows, no row is repeated, and every message row draws its message's words. The New lines of the replies
    /// nobody read yet are `theNewLineStandsAboveTheUnreadReplyUntilTheThreadIsRead`'s, so this leaves them out.
    @Test func cardsShowTheRootAndTwoRecentRepliesAsTheConversationsRows() async throws {
        // Arrange
        let open = try await Self.launch()

        // Act
        let list = try await Self.showThreadsTab(open)
        let parts = list.rows.map(Self.describe).filter { $0 != "new" }
        let views = list.rows.indices.compactMap { index -> String? in
            guard let item = list.rows[index].item, item.id != .readMarker else {
                return nil
            }
            return list.table.rowView(atRow: index, makeIfNecessary: true).map { String(describing: type(of: $0)) }
        }
        let wordless = list.rows.indices.filter { index in
            guard let item = list.rows[index].item, item.id != .readMarker,
                let view = list.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView
            else {
                return false
            }
            return view.textView.isHidden || view.textView.lineFrames.isEmpty
        }
        let statistics = list.statistics
        await open.close()

        // Assert
        #expect(
            parts == [
                "head newer", "top newer", "row $newer:fabric.test", "row $newer-1:fabric.test", "reply newer", "bottom newer", "gap newer",
                "head older", "top older", "row $older:fabric.test", "row $older-1:fabric.test", "row $older-2:fabric.test", "reply older", "bottom older", "gap older",
            ], "\(parts)")
        #expect(views == Array(repeating: "TimelineRowView", count: 5), "\(views)")
        #expect(wordless.isEmpty, "rows drawn without their message's words: \(wordless.map { Self.describe(list.rows[$0]) })")
        #expect(statistics.reloads == 1)
        #expect(statistics.repeatedRows == 0)
    }

    /// Each card has its head on the field above it (C54, Slack's Threads view, `threads/028`): the conversation's name over
    /// the thread's people, said to VoiceOver as one static text through the row's press target (the row view itself no
    /// element); and its root comes without the replies bar, the card being the thread.
    @Test func eachCardHasItsHeadAndItsRootHasNoRepliesBar() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = try await Self.showThreadsTab(open)

        // Act
        let head = try #require(list.rows.firstIndex { $0.id.root == Self.older && $0.id.place == .head })
        let headView = list.table.rowView(atRow: head, makeIfNecessary: true)
        let target = headView?.subviews.compactMap { $0 as? RowPressTarget }.first { !$0.isHidden }
        let said = target?.accessibilityLabel()
        let role = target?.accessibilityRole()
        let rowIsAnElement = headView.map { $0.isAccessibilityElement() || !($0.accessibilityLabel() ?? "").isEmpty } ?? true
        let part = try checked(head, of: list.rows, "the Threads tab's rows").part
        let root = list.rows.first { $0.item?.id == .item(.event(Self.older)) }?.item
        let rootMark = root.flatMap { TimelineRowHeader.header(of: $0.content)?.thread }
        let title = open.window.header.content?.name ?? ""
        await open.close()

        // Assert
        guard case .head(let people, let withYou, _) = part else {
            Issue.record("the row above the older card's top is \(part), not its head")
            return
        }
        let name = people.first?.name?.revealForDisplay() ?? ""
        #expect(people.map(\.user) == [AppScene.alice])
        #expect(!name.isEmpty)
        #expect(!withYou)
        #expect(!title.isEmpty)
        #expect(said == "\(title), \(name)", "\(String(describing: said))")
        #expect(role == .staticText)
        #expect(!rowIsAnElement, "the head's row view is an element or names itself, which the accessibility audit refuses")
        #expect(rootMark == ThreadMark.none, "\(String(describing: rootMark))")
    }

    /// A card shows a date and time including the year for older messages. A reply
    /// sent this moment says "Just now", and two minutes later "2 minutes ago" with no new read (the minute tick). The row's
    /// tooltip keeps the full date and time from the event's timestamp.
    @Test func aCardsTimesSayHowLongAgoAndMoveWithTheClock() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = try await Self.showThreadsTab(open)
        let rootTime = Self.time(of: Self.older, in: list)
        let reply = try EventId("$older-3:fabric.test")
        let now = open.scene.time.mac.now().milliseconds

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.replySync(at: now))
        await open.scene.settle { Self.time(of: reply, in: list) != nil }
        let fresh = Self.time(of: reply, in: list)
        for _ in 0..<8 {
            await open.scene.time.advance(by: .seconds(15))
            _ = await open.scene.rest()
        }
        await open.scene.settle { Self.time(of: reply, in: list) != fresh }
        let later = Self.time(of: reply, in: list)
        await open.close()

        // Assert
        #expect(rootTime?.contains("2023") == true && rootTime?.contains(" at ") == true, "\(String(describing: rootTime))")
        #expect(fresh == L10n.threadCardTimeJustNow(), "\(String(describing: fresh))")
        #expect(later == "2 minutes ago", "\(String(describing: later))")
    }

    /// A thread whose root was deleted keeps its card, the root drawn as Slack's (`threads/030`): the conversation's
    /// tombstone row [C40], its trash tile where the avatar goes and "This message was deleted.", the replies under it.
    @Test func aDeletedRootShowsAsSlacksTombstoneInItsCard() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = try await Self.showThreadsTab(open)

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.redactionSync)
        await open.scene.settle {
            list.rows.contains { row in row.item.map { if case .redacted = $0.content { true } else { false } } ?? false }
        }
        _ = await open.scene.rest()
        let root = try #require(list.rows.firstIndex { $0.item?.id == .item(.event(Self.older)) })
        let view = list.table.rowView(atRow: root, makeIfNecessary: true) as? TimelineRowView
        let words = view?.drawnLines.map(\.text) ?? []
        let trash = view?.drawnMarks.contains { if case .trash(side: 20, colour: .tombstoneGlyph) = $0.shape { true } else { false } } ?? false
        let parts = list.rows.filter { $0.id.root == Self.older }.map(Self.describe)
        await open.close()

        // Assert
        #expect(words.contains(L10n.timelineRedacted()), "\(words)")
        #expect(trash)
        #expect(parts.contains("row $older-2:fabric.test"), "\(parts)")
    }

    /// A reply arrives in the older thread: its card goes to the top with the new reply beside the previous one, and in
    /// every update the table applied, every other row the person could see kept its row view, was not configured again
    /// and stayed at its place on the screen (within a hundredth of a point: under any screen's pixel, over the
    /// floating-point remainder of a scroll origin); the table was never reloaded.
    @Test func aReplyArrivingKeepsEveryOtherRowStillUpdateByUpdate() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = try await Self.showThreadsTab(open)
        let before = Self.shot(of: list)
        var shots: [Shot] = []
        list.didApply = { shots.append(Self.shot(of: list)) }
        let reloads = list.statistics.reloads

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.newReplySync)
        await open.scene.settle { list.rows.contains { $0.item?.id == .item(.event(try! EventId("$older-3:fabric.test"))) } }
        let after = list.rows.map(Self.describe)
        let reloadsAfter = list.statistics.reloads
        await open.close()

        // Assert
        #expect(after.first == "head older", "\(after)")
        #expect(after.contains("row $older-2:fabric.test"))
        #expect(after.contains("row $older-3:fabric.test"))
        #expect(!after.contains("row $older-1:fabric.test"))
        #expect(!shots.isEmpty)
        let still = before.visible.filter { $0.key.root != Self.older }
        #expect(!still.isEmpty)
        for (index, shot) in shots.enumerated() {
            for (key, seen) in still {
                guard let now = shot.visible[key] ?? shot.all[key] else {
                    Issue.record("update \(index): \(key) left the table")
                    continue
                }
                #expect(now.view == seen.view, "update \(index): \(key) got another view")
                #expect(abs(now.top - seen.top) < 0.01, "update \(index): \(key) moved from \(seen.top) to \(now.top)")
            }
            #expect(shot.configurationsOfOthers == before.configurationsOfOthers, "update \(index): another card's row was configured again")
        }
        #expect(reloadsAfter == reloads)
    }

    /// The arrow keys (row selection) move over the rows and open no thread; "Show 1 more reply" opens the thread card.
    @Test func arrowKeysOpenNoThreadAndShowMoreRepliesOpensIt() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = try await Self.showThreadsTab(open)
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.newReplySync)
        await open.scene.settle { list.rows.contains { $0.id.place == .more } }
        let rootRow = try #require(list.rows.firstIndex { $0.item?.id == .item(.event(Self.newer)) })
        let replyRow = try #require(list.rows.firstIndex { $0.item?.id == .item(.event(try! EventId("$newer-1:fabric.test"))) })
        let moreRow = try #require(list.rows.firstIndex { if case .more = $0.part { true } else { false } })

        // Act
        await open.scene.settled { list.table.selectRowIndexes(IndexSet(integer: rootRow), byExtendingSelection: false) }
        await open.scene.settled { list.table.selectRowIndexes(IndexSet(integer: replyRow), byExtendingSelection: false) }
        _ = await open.scene.rest()
        let openedBySelection = Self.cardIsOpen(open, root: Self.newer) || Self.cardIsOpen(open, root: Self.older)
        await open.scene.settled { list.openThread(at: moreRow) }
        await open.scene.settle { Self.cardIsOpen(open, root: Self.older) }
        let opened = Self.cardIsOpen(open, root: Self.older)
        await open.close()

        // Assert
        #expect(!openedBySelection)
        #expect(opened)
    }

    /// Both threads read, then a reply arrives in the older one: its card shows the red New line, the conversation's own
    /// read-marker row, right above the unread reply, below the preceding reply; the other card shows none. Reading the
    /// thread (the user's receipt for it) takes the line away; looking at the tab marks nothing read.
    /// Under the New line the unread replies carry Slack's pale blue tint (`threads/031`), which goes with the line.
    @Test func theNewLineStandsAboveTheUnreadReplyUntilTheThreadIsRead() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = try await Self.showThreadsTab(open)
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.receiptSync(batch: "s-read", at: "$older-2", thread: Self.older, and: ("$newer-1", Self.newer)))
        await open.scene.settle { !list.rows.contains(where: Self.isNewLine) }
        let readBefore = list.rows.map(Self.describe)

        // Act
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.newReplySync)
        await open.scene.settle { list.rows.contains(where: Self.isNewLine) }
        _ = await open.scene.rest()
        let unread = list.rows.map(Self.describe)
        let tinted = list.unreadSpans.flatMap { Array($0) }.map { Self.describe(list.rows[$0]) }
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.receiptSync(batch: "s-read-again", at: "$older-3", thread: Self.older))
        await open.scene.settle { !list.rows.contains(where: Self.isNewLine) }
        let readAgain = list.rows.map(Self.describe)
        let tintedAfterReading = list.unreadSpans
        await open.close()

        // Assert
        #expect(!readBefore.contains("new"), "\(readBefore)")
        #expect(
            unread == [
                "head older", "top older", "row $older:fabric.test", "more 1", "row $older-2:fabric.test", "new", "row $older-3:fabric.test", "reply older", "bottom older", "gap older",
                "head newer", "top newer", "row $newer:fabric.test", "row $newer-1:fabric.test", "reply newer", "bottom newer", "gap newer",
            ], "\(unread)")
        #expect(!readAgain.contains("new"), "\(readAgain)")
        #expect(tinted == ["row $older-3:fabric.test"], "\(tinted)")
        #expect(tintedAfterReading.isEmpty, "\(tintedAfterReading)")
    }

    /// While the first read is under way the tab draws nothing for 150 ms, then skeleton cards (C38), which go when the
    /// read lands; a first read that lands sooner never shows them, so the cards never follow a flash of skeletons.
    @Test func skeletonCardsShowOnlyAfter150MillisecondsOfLoading() async throws {
        // Arrange
        let open = try await Self.launch()
        let list = try await Self.showThreadsTab(open)
        let skeletonsOfTheFirstRead = list.statistics.skeletons

        // Act
        list.showLoading(true)
        await open.scene.time.advance(by: .milliseconds(149))
        let at149 = list.skeleton != nil
        await open.scene.time.advance(by: .milliseconds(1))
        await open.scene.settle { list.skeleton != nil }
        let at150 = list.skeleton != nil
        let overTheField = list.skeleton.map { skeleton in list.view.subviews.contains { $0 === skeleton } && !skeleton.isHidden } ?? false
        list.showLoading(false)
        let afterLoading = list.skeleton != nil
        await open.close()

        // Assert
        #expect(skeletonsOfTheFirstRead == 0)
        #expect(!at149)
        #expect(at150)
        #expect(overTheField)
        #expect(!afterLoading)
    }

    // MARK: Support

    /// Whether `row` is a card's New line.
    static func isNewLine(_ row: ThreadsTabRow) -> Bool {
        row.item?.id == .readMarker
    }

    /// A `/sync` bringing the user's threaded read receipt at `event` in the thread of `root`, and at more events.
    static func receiptSync(batch: String, at event: String, thread root: EventId, and more: (String, EventId)...) -> String {
        let receipts = ([(event, root)] + more).map { event, root in
            #""\#(event):fabric.test":{"m.read":{"@me:fabric.test":{"ts":1700000400000,"thread_id":"\#(root.rawValue)"}}}"#
        }
        return #"{"next_batch":"\#(batch)","rooms":{"join":{"!room0:fabric.test":{"ephemeral":{"events":[{"type":"m.receipt","content":{\#(receipts.joined(separator: ","))}}]}}}}}"#
    }

    /// Where a row was and what showed it.
    struct Seen: Equatable {
        /// The row view.
        let view: ObjectIdentifier
        /// Its top, from the visible top of the list.
        let top: CGFloat
    }

    /// One update's frame of the table.
    struct Shot {
        /// The rows wholly in view.
        let visible: [ThreadsTabRowKey: Seen]
        /// Every row with a view.
        let all: [ThreadsTabRowKey: Seen]
        /// Message row configurations of the cards other than the older thread's, as far as the table counted them.
        let configurationsOfOthers: Int
    }

    /// The table as it is now.
    static func shot(of list: ThreadListViewController) -> Shot {
        let table = list.table
        let visibleRect = table.visibleRect
        var visible: [ThreadsTabRowKey: Seen] = [:]
        var all: [ThreadsTabRowKey: Seen] = [:]
        for index in list.rows.indices {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) else {
                continue
            }
            let frame = table.rect(ofRow: index)
            let seen = Seen(view: ObjectIdentifier(view), top: frame.minY - visibleRect.minY)
            all[list.rows[index].id] = seen
            if visibleRect.contains(frame) {
                visible[list.rows[index].id] = seen
            }
        }
        return Shot(visible: visible, all: all, configurationsOfOthers: list.configurations { $0 != older })
    }

    /// Whether the thread card of `root` is open: shown, its header in the slot, its composer made.
    static func cardIsOpen(_ open: OpenWindow, root: EventId) -> Bool {
        let window = open.window
        return window.inspector.content == .thread(open.rooms[0], root: root) && window.split.isRightCardShown
            && window.sideCard.slots.controller(in: .header) === window.threadCard.headerSlot && window.threadCard.composer != nil
    }

    /// The time words of the card row of `event`; nil while the tab shows no row of it.
    static func time(of event: EventId, in list: ThreadListViewController) -> String? {
        list.rows.first { $0.item?.id == .item(.event(event)) }?.item.flatMap { TimelineRowHeader.header(of: $0.content)?.time }
    }

    /// A row in words: its part and its card.
    static func describe(_ row: ThreadsTabRow) -> String {
        let card = row.id.root == older ? "older" : "newer"
        switch row.part {
        case .head: return "head \(card)"
        case .top: return "top \(card)"
        case .bottom: return "bottom \(card)"
        case .gap: return "gap \(card)"
        case .more(let count): return "more \(count)"
        case .reply: return "reply \(card)"
        case .row(let item):
            if item.id == .readMarker {
                return "new"
            }
            if case .item(.event(let event)) = item.id {
                return "row \(event.rawValue)"
            }
            return "row \(item.id)"
        }
    }

    /// Launches over one room holding the two threads, with their live reply order when the test opens the threads.
    static func launch(seedingThreadOrder: Bool = false) async throws -> OpenWindow {
        let messages = [
            message("$older", body: "who is coming on friday?", at: 1_700_000_100_000),
            reply("$older-1", body: "me", to: older, at: 1_700_000_110_000),
            reply("$older-2", body: "me too", to: older, at: 1_700_000_120_000),
            message("$newer", body: "lunch at noon?", at: 1_700_000_200_000),
            reply("$newer-1", body: "yes", to: newer, at: 1_700_000_210_000),
        ]
        let open = try await OpenWindow.launch(rooms: 1, extra: messages) { scene, account in
            scene.transport.answer(.get, Self.threadsPath, status: 200, body: #"{"chunk":[]}"#)
            if seedingThreadOrder {
                let replies = try [
                    ThreadLiveReply(event: EventId("$older-1:fabric.test"), root: older),
                    ThreadLiveReply(event: EventId("$older-2:fabric.test"), root: older),
                    ThreadLiveReply(event: EventId("$newer-1:fabric.test"), root: newer),
                ]
                let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
                try await scene.writeAsOwner(of: account.key, projections: false) { transaction throws(StoreFailure) in
                    try ThreadOrder.appendLive(replies, batch: batch, in: &transaction)
                }
            }
        }
        await open.waitUntilOwned()
        return open
    }

    /// Shows the room and its Threads tab; returns once both cards show their message rows (New lines aside).
    static func showThreadsTab(_ open: OpenWindow) async throws -> ThreadListViewController {
        try await open.showRoomWithRows(open.rooms[0])
        let window = open.window
        await open.scene.settle { window.shownFacts?.room == open.rooms[0] }
        window.perform(.threads)
        let list = try #require(window.threadsTab)
        await open.scene.settle { list.rows.filter { $0.item != nil && !Self.isNewLine($0) }.count == 5 }
        _ = await open.scene.rest()
        return list
    }

    /// Alice's message `id` saying `body`.
    static func message(_ id: String, body: String, at timestamp: Int64) -> SceneMessage {
        SceneMessage(room: room, id: "\(id):fabric.test", type: "m.room.message", content: #"{"msgtype":"m.text","body":"\#(body)"}"#, timestamp: timestamp)
    }

    /// Alice's reply `id` saying `body` in the thread of `root`.
    static func reply(_ id: String, body: String, to root: EventId, at timestamp: Int64) -> SceneMessage {
        SceneMessage(
            room: room, id: "\(id):fabric.test", type: "m.room.message", content: ThreadRootFetchCompositionTests.threadReply(body, to: root),
            timestamp: timestamp)
    }

    /// A `/sync` bringing Alice's deletion of the older thread's root.
    static let redactionSync = #"""
        {"next_batch":"s-redact","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[{"event_id":"$redaction:fabric.test","type":"m.room.redaction","sender":"@alice:fabric.test","origin_server_ts":1700000500000,"redacts":"$older:fabric.test","content":{"redacts":"$older:fabric.test"}}],"limited":false}}}}}
        """#

    /// A `/sync` bringing a third reply to the older thread, sent at 1 700 000 300 000.
    static let newReplySync = replySync(at: 1_700_000_300_000)

    /// A `/sync` bringing a third reply to the older thread, sent at `milliseconds`.
    static func replySync(at milliseconds: Int64) -> String {
        #"""
        {"next_batch":"s-reply","rooms":{"join":{"!room0:fabric.test":{"timeline":{"events":[{"event_id":"$older-3:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":\#(milliseconds),"content":{"msgtype":"m.text","body":"count me in","m.relates_to":{"rel_type":"m.thread","event_id":"$older:fabric.test","is_falling_back":true,"m.in_reply_to":{"event_id":"$older:fabric.test"}}}}],"limited":false}}}}}
        """#
    }
}
