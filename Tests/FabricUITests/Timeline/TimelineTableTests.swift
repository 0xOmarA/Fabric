import AppKit
import FabricComponents
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Testing

@testable import FabricUI

/// The timeline table over a real account store (ES 1.8.5): rows measured before insertion, anchored updates, the
/// live-edge pin and the new-messages pill.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TimelineTableTests {
    static let room = try! RoomId("!table:example.org")

    /// Thirty messages placed `count` apart in time from `start`.
    static func messages(_ count: Int, from start: Int = 0, prefix: String = "m") -> [ListsMessage] {
        (start..<(start + count)).map { index in
            ListsMessage("$\(prefix)\(index)", in: room, body: "message number \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
    }

    /// A cold room shows every row of its window at once, pinned to the live edge, every text row measured before it
    /// was inserted and the visible rows' lines prepared.
    @Test func coldRoomShowsEveryRowPinnedToTheLiveEdgeWithMeasuredHeights() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        try await store.sync(Self.messages(30))
        let window = TimelineWindow(store: store)

        let model = await window.show(Self.room)
        let table = window.timeline.table
        let visible = window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first?.contentView.documentVisibleRect ?? .zero
        let lastRect = table.rect(ofRow: table.numberOfRows - 1)
        let lastView = window.rowViews()[table.numberOfRows - 1]

        #expect(table.numberOfRows == model.rows.count)
        #expect(window.timeline.displayed.map(\.id) == model.rows.map(\.id))
        #expect(window.timeline.statistics.unmeasuredInserts == 0)
        #expect(lastRect.maxY <= visible.maxY + 1)
        #expect(lastRect.maxY >= visible.maxY - 3)
        #expect(lastView?.textView.text != nil)
        window.close()
        await store.release()
    }

    /// The sticky date pill shows the topmost visible day once that day's divider has scrolled above the top of the list,
    /// and that divider's own row hides its pill meanwhile; scrolled back into the earlier day, the pill shows that day and
    /// the later divider's row shows its own pill again. A jump pill replaces the sticky date. A clipped inline
    /// date stays hidden until its whole pill fits in the list.
    @Test func stickyDatePillShowsTheTopmostDayAndGivesTheDividerItsPillBack() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        let nextDay = (20..<50).map { index in
            ListsMessage("$m\(index)", in: Self.room, body: "message number \(index)", at: 1_700_000_100_000 + 86_400_000 + Int64(index) * 1_000)
        }
        try await store.sync(Self.messages(20) + nextDay)
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let timeline = window.timeline
        let separators = timeline.displayed.indices.filter { if case .daySeparator = timeline.displayed[$0].content { true } else { false } }
        try #require(separators.count == 2)
        let (first, second) = (separators[0], separators[1])
        let scroll = try #require(timeline.view.subviews.compactMap { $0 as? NSScrollView }.first)
        func scrolled(to y: CGFloat) -> (label: String?, pillHidden: Bool?) {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
            scroll.reflectScrolledClipView(scroll.contentView)
            window.layout()
            let row = timeline.table.rowView(atRow: second, makeIfNecessary: false) as? TimelineRowView
            return (timeline.stickyDate.isHidden ? nil : timeline.stickyDate.label, row?.dividerPillHidden)
        }
        func label(_ index: Int) -> String? {
            guard case .daySeparator(let day) = timeline.displayed[index].content else {
                return nil
            }
            return DayDividerLabel.text(of: day, today: .unknown, locale: Locale(identifier: "en_US_POSIX"))
        }

        NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
        let bottom = timeline.table.rect(ofRow: second).minY - scroll.contentSize.height
        let clippedAtFoot = scrolled(to: bottom + 14)
        let completeAtFoot = scrolled(to: bottom + 48)
        let stuck = scrolled(to: timeline.table.rect(ofRow: second).minY + 5)
        let earlier = scrolled(to: timeline.table.rect(ofRow: second).minY - 40)
        _ = scrolled(to: timeline.table.rect(ofRow: second).minY + 5)
        try await store.sync([ListsMessage("$late", in: Self.room, body: "arriving below", at: 1_700_000_100_000 + 86_400_000 + 60_000)])
        await window.run { timeline.jumpPillCount != nil }
        let withJumpPill = (
            label: timeline.stickyDate.isHidden ? nil : timeline.stickyDate.label,
            pillHidden: (timeline.table.rowView(atRow: second, makeIfNecessary: false) as? TimelineRowView)?.dividerPillHidden
        )

        let partlyCovered = scrolled(to: timeline.table.rect(ofRow: second).minY - 18)
        let fullyVisible = scrolled(to: timeline.table.rect(ofRow: second).minY - 68)

        #expect(clippedAtFoot.pillHidden == true && completeAtFoot.pillHidden == false)
        #expect(stuck.label != nil && stuck.label == label(second))
        #expect(stuck.pillHidden == true)
        #expect(earlier.label != nil && earlier.label == label(first))
        #expect(earlier.pillHidden == false)
        #expect(withJumpPill.label == nil)
        #expect(withJumpPill.pillHidden == true)
        #expect(partlyCovered.label == nil && partlyCovered.pillHidden == true)
        #expect(fullyVisible.label == nil)
        #expect(fullyVisible.pillHidden == false)
        window.close()
        await store.release()
    }

    /// A change of appearance shows the timeline again from nothing; it opens where the user was reading, not at its
    /// anchor again, so the light and the dark window of one conversation show the same rows in the same places.
    @Test func restyledTimelineOpensWhereTheUserWasReading() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        try await store.sync(Self.messages(40))
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        let timeline = window.timeline
        timeline.scrollView.contentView.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: 12).minY + 7))
        timeline.scrollView.reflectScrolledClipView(timeline.scrollView.contentView)
        window.layout()
        func reading() -> (row: TimelineRowID?, offset: CGFloat) {
            let visible = timeline.scrollView.contentView.documentVisibleRect
            let first = timeline.table.rows(in: visible).location
            return (timeline.displayed.indices.contains(first) ? timeline.displayed[first].id : nil, timeline.table.rect(ofRow: first).minY - visible.minY)
        }
        let before = reading()

        timeline.keepReadingPlace(of: model)
        timeline.hide()
        timeline.show(model, history: window.pagination)
        await window.run { !timeline.displayed.isEmpty }
        let after = reading()

        #expect(before.row != nil && after.row == before.row)
        #expect(abs(after.offset - before.offset) < 0.5)
        window.close()
        await store.release()
    }

    /// Repeated scrolls may share a measured date until the calendar, language or geometry changes.
    @Test func pinnedDayFollowsMidnightLocaleAndWidth() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        try await store.sync(Self.messages(64))
        let day = SteppedDay(.known(try DayStamp(year: 2023, month: 11, day: 14)))
        let window = TimelineWindow(store: store, today: day)
        _ = await window.show(Self.room)
        let timeline = window.timeline
        let scroll = timeline.scrollView
        scroll.contentView.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: 16).minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        window.layout()
        let initial = try #require(timeline.stickyDate.presentation.pill)
        let english = Locale(identifier: "en_US")
        let french = Locale(identifier: "fr_FR")
        let later = TranscriptToday.known(try DayStamp(year: 2023, month: 11, day: 20))
        func label(in locale: Locale) -> String? {
            timeline.rowContext = TimelineRowContext(
                backward: .idle, freshness: .neverLoaded, names: timeline.rowContext.names, locale: locale, today: later)
            timeline.placeStickyDate()
            return timeline.stickyDate.label
        }

        day.current = .known(try DayStamp(year: 2023, month: 11, day: 15))
        window.frames.refresh()
        window.layout()
        let afterMidnight = timeline.stickyDate.label
        let first = label(in: english)
        let translated = label(in: french)
        scroll.setFrameSize(NSSize(width: scroll.frame.width - 120, height: scroll.frame.height))
        timeline.stickyDate.userInterfaceLayoutDirection = .rightToLeft
        timeline.placeStickyDate()
        let resized = try #require(timeline.stickyDate.presentation.pill)

        #expect(initial.label == "Today")
        #expect(afterMidnight == "Yesterday")
        #expect(first?.contains("November") == true)
        #expect(translated?.contains("novembre") == true)
        #expect(resized.label == translated)
        #expect(resized.direction == .rightToLeft)
        #expect(abs(resized.frame.midX - scroll.frame.width / 2) < 1)
        window.close()
        await store.release()
    }

    @Test func theDateLeavesTheWholeImageVisibleAtRest() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Proofs", members: [ListsStore.alice])
        let photo = ListsMessage(
            "$proof", in: Self.room, from: ListsStore.alice, type: "m.room.message",
            content: #"{"msgtype":"m.image","body":"Cover","url":"mxc://example.org/cover","info":{"w":1600,"h":900}}"#,
            at: 1_700_000_109_500)
        try await store.sync(Self.messages(10) + [photo] + Self.messages(24, from: 10))
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let timeline = window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(try EventId("$proof"))) })
        let scroll = timeline.scrollView
        scroll.contentView.scroll(to: .init(x: 0, y: timeline.table.rect(ofRow: index).minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        window.layout()
        let row = try #require(timeline.table.rowView(atRow: index, makeIfNecessary: true) as? TimelineRowView)
        let image = timeline.table.convert(try #require(row.mediaFrame), from: row)
        scroll.contentView.scroll(to: .init(x: 0, y: image.minY))
        scroll.reflectScrolledClipView(scroll.contentView)
        window.layout()
        let overlaps = timeline.stickyDate.presentation.pill.map { timeline.table.convert($0.frame, from: timeline.stickyDate).intersects(image) }
        #expect(overlaps != true)
        window.close()
        await store.release()
    }

    @Test func jumpingPastAFullScreenOfHistoryLeavesThePhotoUncovered() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Proofs", members: [ListsStore.alice])
        let pictures = (1...3).map { index in
            ListsMessage(
                "$photo\(index)", in: Self.room, from: ListsStore.alice, type: "m.room.message",
                content: #"{"msgtype":"m.image","body":"Poster","url":"mxc://example.org/concert","info":{"w":1600,"h":900}}"#,
                at: 1_700_000_150_000 + Int64(index) * 1_000)
        }
        try await store.sync(Self.messages(36) + pictures + Self.messages(2, from: 56))
        let window = TimelineWindow(store: store)
        window.window.setContentSize(NSSize(width: 400, height: 405))
        _ = await window.show(Self.room)
        let timeline = window.timeline
        let index = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(try EventId("$photo2"))) })
        timeline.scroll(toY: 0)
        window.layout()
        timeline.jumpToLatestRows(nil)
        window.layout()
        let row = try #require(window.rowViews()[index])
        let image = timeline.table.convert(try #require(row.mediaFrame), from: row)
        let visible = timeline.scrollView.contentView.documentVisibleRect
        #expect(image.contains(CGPoint(x: visible.midX, y: visible.minY + 20)))
        #expect(timeline.stickyDate.isHidden)
        window.close()
        await store.release()
    }

    /// During a gesture keep the same date visible. Once the reader stops, expose the whole line.
    @Test func stickyDateClearsTheLineWhenReadingResumes() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        let words = String(repeating: "Spacing between the header capsules and the tabs needs one more point everywhere. ", count: 4)
        let firstDay = (1..<14).map { index in ListsMessage("$long\(index)", in: Self.room, body: "\(index) \(words)", at: 1_700_000_100_000 + Int64(index) * 1_000) }
        let nextDay = (20..<23).map { index in
            ListsMessage("$m\(index)", in: Self.room, body: "message number \(index)", at: 1_700_000_100_000 + 86_400_000 + Int64(index) * 1_000)
        }
        try await store.sync(firstDay + nextDay)
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let timeline = window.timeline
        let target = try #require(timeline.displayed.firstIndex { $0.id == .item(.event(try EventId("$long5"))) })
        timeline.scrollView.contentView.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: target).minY))
        timeline.scrollView.reflectScrolledClipView(timeline.scrollView.contentView)
        window.layout()
        await timeline.tasks.untilRunning(atMost: 0)
        window.layout()
        let view = try #require(timeline.table.rowView(atRow: target, makeIfNecessary: false) as? TimelineRowView)
        try #require(view.textView.text != nil)
        view.layoutSubtreeIfNeeded()
        let line = try #require(view.textFrames.max { $0.width < $1.width })
        let pillMiddle: CGFloat = 20.5
        func shown(_ post: Notification.Name? = nil) -> String? {
            if let post {
                NotificationCenter.default.post(name: post, object: timeline.scrollView)
            }
            return timeline.stickyDate.isHidden ? nil : timeline.stickyDate.label
        }

        timeline.scrollView.contentView.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: target).minY + line.midY - pillMiddle))
        timeline.scrollView.reflectScrolledClipView(timeline.scrollView.contentView)
        window.layout()
        let atRest = shown()
        let initialFrame = timeline.stickyDate.frame
        let touched = shown(NSScrollView.willStartLiveScrollNotification)
        let clip = timeline.scrollView.contentView
        func move(_ distance: CGFloat) {
            clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY + distance))
            timeline.scrollView.reflectScrolledClipView(clip)
            window.layout()
        }
        move(4)
        let nudged = shown()
        move(104)
        let browsing = shown()
        move(-108)
        let paused = shown(NSScrollView.didEndLiveScrollNotification)
        await timeline.tasks.untilRunning(atMost: 0)
        let ended = shown()

        #expect(line.width > TimelineWindow.size.width / 2)
        #expect(atRest == nil && ended == nil)
        #expect(touched != nil && [nudged, browsing, paused].allSatisfy { $0 == touched })
        #expect(timeline.stickyDate.frame == initialFrame)
        window.close()
        await store.release()
    }

    /// A restyle of the text layout the timeline shares (light to dark, as with a thread card open beside the
    /// conversation, which nobody shows again) lays the shown rows out again on its own: the timeline asks for a frame,
    /// takes the new style, and every visible row gets lines typeset in it, none left without text.
    @Test func restyleLaysTheShownRowsOutAgain() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        try await store.sync(Self.messages(30))
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let before = window.rowViews().mapValues { $0.textView.text }
        let dark = StyleSheet(textSize: .standard, appearance: .dark)

        window.textLayout.restyle(dark)
        let asked = window.frames.running
        try #require(asked)
        await window.run { window.timeline.shownStyle == dark.revision }
        let after = window.rowViews()

        #expect(!before.isEmpty)
        #expect(!after.isEmpty)
        for (index, row) in after {
            let text = try #require(row.textView.text, "row \(index) has no text")
            if let old = before[index] ?? nil {
                #expect(text !== old, "row \(index) kept the light lines")
            }
        }
        window.close()
        await store.release()
    }

    /// A list pinned to the newest message stays pinned when its height changes, as when the composer under it grows
    /// by a reply row (86 pt) and shrinks back: the last row stays at the viewport's bottom, and a message that arrives
    /// while the composer is tall is followed into view.
    @Test func pinnedListKeepsTheNewestMessageInViewWhenItsHeightChanges() async throws {
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Table", members: [ListsStore.alice])
        try await store.sync(Self.messages(30))
        let window = TimelineWindow(store: store)
        _ = await window.show(Self.room)
        let table = window.timeline.table
        let scroll = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first)

        window.window.setContentSize(NSSize(width: TimelineWindow.size.width, height: TimelineWindow.size.height - 86))
        window.layout()
        let grown = (visible: scroll.contentView.documentVisibleRect, document: table.bounds.height)
        let rows = table.numberOfRows
        let arriving = TimelineRowID.item(.event(try EventId("$m30")))
        try await store.sync(Self.messages(1, from: 30))
        await window.run { window.timeline.displayed.contains { $0.id == arriving } }
        let followed = (visible: scroll.contentView.documentVisibleRect, last: table.rect(ofRow: table.numberOfRows - 1))
        window.window.setContentSize(TimelineWindow.size)
        window.layout()
        let shrunk = (visible: scroll.contentView.documentVisibleRect, document: table.bounds.height)

        #expect(grown.visible.height == TimelineWindow.size.height - 86)
        #expect(grown.document > TimelineWindow.size.height)
        #expect(abs(grown.visible.maxY - grown.document) <= 1)
        #expect(table.numberOfRows == rows + 1)
        #expect(window.timeline.displayed.last?.id == arriving)
        #expect(followed.last.maxY <= followed.visible.maxY + 1)
        #expect(followed.last.maxY >= followed.visible.maxY - 3)
        #expect(abs(shrunk.visible.maxY - shrunk.document) <= 1)
        window.close()
        await store.release()
    }

    /// The count part of ES-B11: once an open room is shown, traffic in another room costs its timeline no update,
    /// the window's display link stays paused, and no row layer carries a Core Animation animation.
    @Test func trafficElsewhereLeavesTheOpenTimelineIdle() async throws {
        let store = try await ListsStore.make()
        let other = try RoomId("!other:example.org")
        try await store.join(Self.room, name: "Open", members: [ListsStore.alice])
        try await store.join(other, name: "Busy", members: [ListsStore.alice])
        try await store.sync(Self.messages(30))
        let window = TimelineWindow(store: store)
        let model = await window.show(Self.room)
        await window.run { window.scheduler.state == .paused }
        let applications = window.timeline.statistics.applications
        let drained = model.statistics.recordsDrained
        let feed = store.feed.subscribeToEveryCommit()

        for index in 0..<20 {
            try await store.sync([ListsMessage("$busy\(index)", in: other, body: "busy \(index)", at: 1_700_000_500_000 + Int64(index))])
        }
        await window.run { model.statistics.recordsDrained >= drained + 20 && window.scheduler.state == .paused }
        let commits = feed.drain().count
        let animated = window.rowViews().values.filter { !($0.layer?.animationKeys() ?? []).isEmpty }.count

        #expect(commits == 20)
        #expect(model.statistics.recordsDrained == drained + 20)
        #expect(window.timeline.statistics.applications == applications)
        #expect(window.scheduler.state == .paused)
        #expect(animated == 0)
        window.close()
        await store.release()
    }
}
