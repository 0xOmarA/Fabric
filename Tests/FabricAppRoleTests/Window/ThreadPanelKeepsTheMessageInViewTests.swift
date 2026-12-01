import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
@testable import FabricUI
import Foundation
import Testing

/// The owner's report of 2026-11-17: pressing a message's thread opener scrolls the conversation strangely as the
/// thread panel opens, and again when it closes; Slack's conversation keeps the message whose thread opened where it
/// was. The panel takes the conversation's width in one step and gives it back the same way, and the rows above the
/// message (long paragraphs, reactions that wrap) change height with it. At every frame from the press until the panel
/// shows, and from the close until the conversation has its width back, the message's top does not move by a point
/// (the list keeps its end, when it was at its end), every row view is on its row, no words run past the column, and
/// every row on screen draws (its frames and its pixels) what a row configured afresh at that width draws.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ThreadPanelKeepsTheMessageInViewTests {
    /// The conversation.
    nonisolated static let room = try! RoomId("!room0:fabric.test")
    /// The thread's message, in the middle of the conversation.
    nonisolated static let root = try! EventId("$root:fabric.test")
    /// Its reply.
    nonisolated static let reply = try! EventId("$reply:fabric.test")
    /// A paragraph: several lines, more when the conversation narrows.
    static let long =
        "Sharing a few field notes from our launch research before the review, the strongest signal is keeping the first week simple and visible for everyone who joins, and the second is a short written summary."

    /// Where the thread's message is when its opener is pressed.
    enum Place: String, CaseIterable, Sendable, CustomTestStringConvertible {
        /// In the middle of the screen, under rows that rewrap, the list scrolled back from its end.
        case middle
        /// Near the end, the list at its end.
        case atEnd

        var testDescription: String { rawValue }
    }

    /// Launches over two rooms, the first holding thirty long messages from Alice and Bob in turn (every second with
    /// eight reactions that wrap), then Alice's long message with a thread reply, then `after` more long messages.
    static func launch(after: Int) async throws -> OpenWindow {
        let start: Int64 = 1_700_000_100_000
        var events: [SceneMessage] = []
        for index in 0..<30 {
            var message = SceneMessage.text("$above\(index):fabric.test", in: room, body: "\(index): \(long)", at: start + Int64(index) * 60_000)
            message.sender = index.isMultiple(of: 2) ? AppScene.alice : try UserId("@bob:fabric.test")
            events.append(message)
            guard index.isMultiple(of: 2) else {
                continue
            }
            for (number, key) in ["👍", "🎉", "👀", "🚀", "✅", "🙏", "💯", "🔥"].enumerated() {
                var reaction = SceneMessage(
                    room: room, id: "$r\(index)-\(number):fabric.test", type: "m.reaction",
                    content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$above\#(index):fabric.test","key":"\#(key)"}}"#,
                    timestamp: start + Int64(index) * 60_000 + Int64(number + 1) * 100)
                reaction.sender = try UserId("@reactor\(number):fabric.test")
                events.append(reaction)
            }
        }
        events.append(SceneMessage.text(root.rawValue, in: room, body: "the thread: \(long)", at: start + 31 * 60_000))
        events.append(
            SceneMessage(
                room: room, id: reply.rawValue, type: "m.room.message",
                content: #"{"msgtype":"m.text","body":"reply","m.relates_to":{"rel_type":"m.thread","event_id":"\#(root.rawValue)","is_falling_back":true,"m.in_reply_to":{"event_id":"\#(root.rawValue)"}}}"#,
                timestamp: start + 32 * 60_000))
        for index in 0..<after {
            var message = SceneMessage.text("$below\(index):fabric.test", in: room, body: "below \(index): \(long)", at: start + Int64(33 + index) * 60_000)
            message.sender = index.isMultiple(of: 2) ? try UserId("@bob:fabric.test") : AppScene.alice
            events.append(message)
        }
        let open = try await OpenWindow.launch(rooms: 2, extra: events) { scene, account in
            let batch = ThreadLiveBatch(room: room, nextBatch: try SyncToken("s1"), liveGapSequence: 0)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                try ThreadOrder.appendLive([ThreadLiveReply(event: reply, root: root)], batch: batch, in: &txn)
            }
        }
        try await open.showRoomWithRows(room)
        return open
    }

    /// The conversation shown with the thread's message where `place` puts it; the message's top on screen.
    static func shown(_ place: Place) async throws -> (OpenWindow, CGFloat) {
        let open = try await launch(after: place == .middle ? 30 : 0)
        let timeline = open.window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(root)) })
        if place == .middle {
            let clip = timeline.scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: index).minY - clip.bounds.height / 2))
            timeline.scrollView.reflectScrolledClipView(clip)
            await open.scene.settle { true }
        }
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let top = timeline.table.rect(ofRow: index).minY - timeline.scrollView.contentView.documentVisibleRect.minY
        return (open, top)
    }

    /// What is wrong with the conversation's list in the frame laid out now.
    static func faults(_ open: OpenWindow, top: CGFloat, place: Place, foot: Bool = false) -> [String] {
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        let timeline = open.window.timeline
        let table = timeline.table
        var faults: [String] = []
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        switch place {
        case .middle:
            if let index = timeline.displayed.firstIndex(where: { $0.id == .item(.event(root)) }) {
                let now = (foot ? table.rect(ofRow: index).maxY : table.rect(ofRow: index).minY) - viewport.minY
                if abs(now - top) > 0.5 {
                    faults.append("the message's \(foot ? "replies line" : "top") moved from \(top) to \(now) on screen")
                }
            } else {
                faults.append("the message left the list")
            }
        case .atEnd:
            if viewport.maxY < table.bounds.height - 2 {
                faults.append("the list left its end by \(table.bounds.height - viewport.maxY)")
            }
        }
        let column = TimelineRowMetrics.textLeading + TimelineRowMetrics.textWidth(inTableOf: table.bounds.width)
        let visible = table.rows(in: viewport)
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                faults.append("row view \(row) at \(view.frame.minY) on \(rect.minY)")
            }
            guard let live = view as? TimelineRowView, visible.contains(row) else {
                return
            }
            // A glyph's overhang may reach a point or two past the column; words of an older, wider column run far past.
            for words in live.textFrames where words.maxX > column + 4 {
                faults.append("row \(row): words drawn to \(words.maxX), past the column's \(column)")
            }
            if let stale = Self.stale(live, row: row, in: timeline) {
                faults.append(stale)
            }
        }
        return faults
    }

    /// How `live`, the view of `row`, is not what a row laid out from nothing at the list's width draws: its words not
    /// laid out at that width, a height other than that width gives, or reactions, words or pixels other than a row view
    /// configured with a text typeset afresh (its own typesetter, no cache shared with the list) draws; nil when it is.
    static func stale(_ live: TimelineRowView, row: Int, in timeline: TimelineViewController) -> String? {
        guard let configuration = timeline.configuration(at: row), let width = timeline.layoutWidth, let key = timeline.model?.key else {
            return nil
        }
        let item = timeline.displayed[row]
        let typesetter = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: timeline.environment.textLayout.style, meter: UnmeteredLayout())
        var text: PreparedText?
        var textHeight = 0.0
        if let words = typesetter.textRow(for: item, width: width) {
            textHeight = typesetter.prepareNow(words, in: key)
            text = typesetter.preparedText(of: item, in: key, width: width)
            if timeline.environment.textLayout.preparedText(of: item, in: key, width: width) == nil {
                return "row \(row): its words are not laid out at \(width.points) pt"
            }
        }
        let height = TimelineRowMetrics.height(
            of: item, textHeight: textHeight, textWidth: CGFloat(width.points), intro: timeline.rowContext.intro, locale: timeline.environment.locale)
        let rect = timeline.table.rect(ofRow: row)
        if abs(rect.height - height) > 0.5 {
            return "row \(row): \(rect.height) pt high, \(height) at this width"
        }
        let fresh = TimelineRowView(frame: NSRect(x: 0, y: 0, width: rect.width, height: height))
        timeline.view.addSubview(fresh)
        defer {
            fresh.removeFromSuperview()
        }
        fresh.configure(configuration.with(prepared: text))
        fresh.dividerPillHidden = live.dividerPillHidden
        fresh.thread = live.thread
        fresh.tableKeyboardFocus = live.tableKeyboardFocus
        fresh.layoutSubtreeIfNeeded()
        live.layoutSubtreeIfNeeded()
        if live.pillFrames != fresh.pillFrames {
            return "row \(row): reactions at \(live.pillFrames.first.map { "\($0)" } ?? "none"), at this width at \(fresh.pillFrames.first.map { "\($0)" } ?? "none")"
        }
        if live.textFrames != fresh.textFrames {
            return "row \(row): words in \(live.textFrames.count) frames, at this width in \(fresh.textFrames.count)"
        }
        guard live.bounds.size == fresh.bounds.size, let a = live.bitmapImageRepForCachingDisplay(in: live.bounds),
            let b = fresh.bitmapImageRepForCachingDisplay(in: fresh.bounds)
        else {
            return nil
        }
        live.cacheDisplay(in: live.bounds, to: a)
        fresh.cacheDisplay(in: fresh.bounds, to: b)
        return a.representation(using: .png, properties: [:]) == b.representation(using: .png, properties: [:]) ? nil : "row \(row): pixels differ"
    }

    /// The rows already missing prepared text before the press, and their width. Read the cache without preparing it.
    static func textBeforeOpening(in timeline: TimelineViewController) -> String {
        guard let width = timeline.layoutWidth, let key = timeline.model?.key else {
            return "no timeline width or model"
        }
        let layout = timeline.environment.textLayout
        let visible = timeline.table.rows(in: timeline.scrollView.contentView.documentVisibleRect)
        let missing = timeline.displayed.indices.filter { index in
            let item = timeline.displayed[index]
            return visible.contains(index) && layout.textRow(for: item, width: width) != nil && layout.preparedText(of: item, in: key, width: width) == nil
        }
        return "\(width.points) pt; visible \(visible), missing prepared text in rows \(missing)"
    }

    /// Presses the thread's opener in its row, as a click does, and judges every frame until the panel shows it.
    static func open(_ open: OpenWindow, top: CGFloat, place: Place) async throws -> (frames: [String], widths: (CGFloat, CGFloat), beforePress: String) {
        let timeline = open.window.timeline
        let before = timeline.table.bounds.width
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(root)) })
        let row = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        let bar = try #require(row.accessibilityChildren()?.compactMap { $0 as? RepliesBarView }.first)
        let beforePress = Self.textBeforeOpening(in: timeline)
        await open.scene.settled { _ = bar.accessibilityPerformPress() }
        var frames = Self.faults(open, top: top, place: place).map { "first frame: \($0)" }
        await open.scene.settle {
            frames += Self.faults(open, top: top, place: place).map { "\(Int(timeline.table.bounds.width)) pt: \($0)" }
            return open.window.threadCard.timeline.displayed.count >= 2
        }
        await open.scene.settle { true }
        frames += Self.faults(open, top: top, place: place).map { "settled: \($0)" }
        return (frames, (before, timeline.table.bounds.width), beforePress)
    }

    /// At the live edge with the root above newer messages, opening the thread rewraps and grows those messages.
    /// The root stays in the conversation at its previous height in the window through both width passes.
    @Test func openingAnEarlierVisibleThreadAtTheLiveEdgeKeepsItsRootInPlace() async throws {
        // Arrange
        let open = try await Self.launch(after: 4)
        let window = open.window
        let timeline = window.timeline
        let rootID = TimelineRowID.item(.event(Self.root))
        let newer = TimelineRowID.item(.event(try EventId("$below0:fabric.test")))
        let laterIndex = try #require(timeline.displayed.firstIndex { $0.id == newer })
        timeline.jumpToLatestRows(nil)
        let rootTop = { () -> CGFloat? in
            window.window?.contentView?.layoutSubtreeIfNeeded()
            guard let index = timeline.displayed.firstIndex(where: { $0.id == rootID }),
                timeline.table.rect(ofRow: index).intersects(timeline.scrollView.contentView.documentVisibleRect),
                let row = timeline.table.rowView(atRow: index, makeIfNecessary: false)
            else {
                return nil
            }
            return row.convert(row.bounds, to: nil).maxY
        }
        let before = try #require(rootTop())
        let height = timeline.table.rect(ofRow: laterIndex).height
        let clip = timeline.scrollView.contentView.documentVisibleRect
        #expect(clip.maxY >= timeline.table.rowsHeight - 2)
        let key = TimelineKey(account: open.account.key, room: Self.room, thread: .main)

        // Act
        window.openThread(Self.root, in: key)
        var tops = [rootTop()]
        let end = await open.scene.settleEnding {
            tops.append(rootTop())
            return false
        }
        let grew = timeline.table.rect(ofRow: laterIndex).height > height
        let showsThread = window.split.isRightCardShown
        await open.close()

        // Assert
        #expect(end == .resting)
        #expect(showsThread && grew, "the thread opened and the messages below the root rewrapped")
        #expect(tops.allSatisfy { top in top.map { abs($0 - before) <= 1 } ?? false }, "the root began at \(before) and read \(tops)")
    }

    /// C-435: in a 760 by 480 pt window the thread opened from the conversation shows its root whole at its top, author
    /// line and picture included. Mistake: the root's top cut above the card's content edge, a question with no asker.
    @Test func aThreadInASmallWindowShowsItsRootWhole() async throws {
        // Arrange
        let open = try await Self.launch(after: 4)
        let window = open.window
        let host = try #require(window.window)
        SearchWindowTests.resize(host, to: NSSize(width: 760, height: 480))
        let key = TimelineKey(account: open.account.key, room: Self.room, thread: .main)

        // Act
        await open.scene.settled { window.openThread(Self.root, in: key) }
        await open.scene.settle { window.threadCard.timeline.displayed.count >= 2 }
        await open.scene.settle { true }
        host.contentView?.layoutSubtreeIfNeeded()
        let thread = window.threadCard.timeline
        let rootIndex = thread.displayed.firstIndex { $0.id == .item(.event(Self.root)) }
        let rootRow = rootIndex.flatMap { thread.table.rowView(atRow: $0, makeIfNecessary: false) }
        let rootFrame = rootRow.map { $0.convert($0.bounds, to: nil) }
        let visible = thread.scrollView.contentView.convert(thread.scrollView.contentView.bounds, to: nil)
        await open.close()

        // Assert
        #expect(rootFrame != nil, "the root has no row in view")
        #expect(rootFrame.map { $0.maxY <= visible.maxY + 0.5 } == true, "the root's top \(String(describing: rootFrame?.maxY)) above the card's edge \(visible.maxY)")
    }

    /// The reading anchor holds across Home and DMs at the chosen sidebar width.
    @Test func switchingListsKeepsTheWidthAndConversationReadingAnchor() async throws {
        // Arrange
        let (open, _) = try await Self.shown(.middle)
        let timeline = open.window.timeline
        let split = open.window.split
        let list = open.session.list
        let window = try #require(open.window.window)
        window.setContentSize(NSSize(width: 1440, height: 900))
        window.layoutIfNeeded()
        await open.scene.settle { !list.displayed.isEmpty }
        split.resizeList(by: 1)
        window.layoutIfNeeded()
        let chosenWidth = split.listItem.viewController.view.frame.width
        let viewport = { timeline.scrollView.contentView.documentVisibleRect }
        let visible = timeline.table.rows(in: viewport())
        let indices = visible.lowerBound..<visible.upperBound
        let anchor = try #require(indices.first { index in
            timeline.displayed.indices.contains(index) && !TimelineViewController.isGap(timeline.displayed[index])
                && timeline.table.rect(ofRow: index).minY >= viewport().minY
        })
        let anchorID = timeline.displayed[anchor].id
        let top = { () -> CGFloat? in
            guard let row = timeline.displayed.firstIndex(where: { $0.id == anchorID }) else { return nil }
            return timeline.table.rect(ofRow: row).minY - viewport().minY
        }
        let before = try #require(top())
        let homeWidth = timeline.table.bounds.width
        var tops: [CGFloat?] = []
        var mismatches: [CGFloat] = []
        let sample = {
            window.layoutIfNeeded()
            let width = split.listItem.viewController.view.frame.width
            tops.append(top())
            if abs(width - chosenWidth) > 1 { mismatches.append(width) }
        }

        // Act
        open.session.chooseView(.directMessages)
        sample()
        await open.scene.settle {
            sample()
            return list.scope == .directMessages
        }
        let dmWidth = timeline.table.bounds.width
        open.session.chooseView(.home)
        sample()
        await open.scene.settle {
            sample()
            return list.scope == .account
        }
        let restoredWidth = timeline.table.bounds.width
        await open.close()

        // Assert
        #expect(chosenWidth > MainSplitViewController.listWidth)
        #expect(abs(homeWidth - dmWidth) <= 1)
        #expect(abs(homeWidth - restoredWidth) <= 1)
        #expect(mismatches.isEmpty, "list widths paired with the wrong rows: \(mismatches)")
        #expect(tops.allSatisfy { $0.map { abs($0 - before) <= 1 } ?? false }, "the anchor began at \(before) and read \(tops)")
    }

    /// Closing the thread keeps what the opening kept, at every frame: it was opened by the message's replies line, so
    /// that line (the row's foot) stays where it was while the thread was open (Motion rule 5).
    @Test(arguments: Place.allCases)
    func closingTheThreadKeepsTheMessageWhereItWas(_ place: Place) async throws {
        // Arrange
        let (open, top) = try await Self.shown(place)
        let opening = try await Self.open(open, top: top, place: place)
        let timeline = open.window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(Self.root)) })
        let footOpen = timeline.table.rect(ofRow: index).maxY - timeline.scrollView.contentView.documentVisibleRect.minY

        // Act
        open.window.closeThread()
        var closing = Self.faults(open, top: footOpen, place: place, foot: true).map { "first frame: \($0)" }
        await open.scene.settle {
            closing += Self.faults(open, top: footOpen, place: place, foot: true).map { "\(Int(timeline.table.bounds.width)) pt: \($0)" }
            return !open.window.split.isRightCardShown
        }
        await open.scene.settle { true }
        closing += Self.faults(open, top: footOpen, place: place, foot: true).map { "settled: \($0)" }
        let widthClosed = timeline.table.bounds.width
        await open.close()

        // Assert
        #expect(widthClosed == opening.widths.0, "the conversation had its width back: \(widthClosed), \(opening.widths)")
        #expect(closing.isEmpty, "\(closing.count) faults: \(closing.prefix(4))")
    }
}
