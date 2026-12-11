import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
@testable import FabricUI
import Foundation
import Testing

/// The owner's report of 2026-11-17: while the window or the thread panel is resized, reactions jump to wrong places
/// and settle only when the resize ends. A live resize changes the conversation's width at every frame; at every frame
/// every row view is on its row, every row's reactions lie inside its row and clear of its words, its words are drawn
/// at the width the column has now, every row on screen draws (its frames and its pixels) what a row configured afresh
/// at that width draws, and the row being read keeps its top (the list its end, when it was at its end). Each frame is
/// judged as it is laid out, before any later frame could repair it. When the resize ends nothing moves again: the
/// last frame of the resize is already what the final width draws. A selection and a delivered emote stay through the
/// resize, and nothing is asked of the server.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TranscriptLiveResizeTests {
    /// The conversation.
    static let room = try! RoomId("!resize:example.org")
    /// A long message: two lines and more in the window.
    static let long = "Sharing a few field notes from our launch research before the review, the strongest signal is keeping the first week simple and visible for everyone."
    /// The first message's time.
    static let start: Int64 = 1_700_000_000_000

    /// How far a line's glyphs may reach past the column at the width they were laid out at.
    static let overhang: CGFloat = 4

    /// A window whose live resize the test starts and ends, as dragging its edge or a divider does.
    final class ResizingWindow: NSWindow {
        /// Whether a live resize is under way.
        var resizing = false

        override var inLiveResize: Bool {
            resizing
        }
    }

    /// Where the person is in the conversation.
    enum Place: String, CaseIterable, Sendable {
        /// At its end.
        case atEnd
        /// Reading in its middle.
        case reading
        /// A conversation a little shorter than the pane at 900 pt (the pane is made 24 pt taller than its rows there),
        /// whose rows wrap and outgrow it as it narrows (and fit again as it widens): the list stays at its end
        /// throughout.
        case short

        /// How many messages the conversation holds.
        var messages: Int {
            self == .short ? 4 : 60
        }
    }

    /// Which way the column's width goes.
    enum Way: String, CaseIterable, Sendable {
        /// From 900 to 520 pt.
        case narrower
        /// From 520 to 900 pt.
        case wider

        /// The window's widths, one per frame.
        var widths: [CGFloat] {
            let steps = stride(from: 900, through: 520, by: -20).map { CGFloat($0) }
            return self == .narrower ? steps : steps.reversed()
        }
    }

    /// One case.
    struct Case: Sendable, CustomTestStringConvertible {
        let place: Place
        let way: Way
        var testDescription: String { "\(place.rawValue) \(way.rawValue)" }
    }

    /// Every case.
    nonisolated static let cases = Place.allCases.flatMap { place in Way.allCases.map { Case(place: place, way: $0) } }

    /// `count` messages from Alice and Bob in turn, every third long, every fifth a picture whose box follows the
    /// column (in a conversation of twenty or more), every second with reactions of several keys that wrap when the column narrows.
    static func conversation(_ count: Int) throws -> [ListsMessage] {
        var events: [ListsMessage] = []
        for index in 0..<count {
            let sender = index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob
            if count >= 20, index % 5 == 4 {
                events.append(
                    ListsMessage(
                        "$m\(index)", in: room, from: sender, type: "m.room.message",
                        content: #"{"msgtype":"m.image","body":"picture \#(index).png","url":"mxc://example.org/p\#(index)","info":{"w":1600,"h":900,"mimetype":"image/png"}}"#,
                        at: start + Int64(index) * 60_000))
            } else {
                events.append(
                    ListsMessage(
                        "$m\(index)", in: room, from: sender, body: index.isMultiple(of: 3) ? "\(index): \(long)" : "message \(index)",
                        at: start + Int64(index) * 60_000))
            }
            guard index.isMultiple(of: 2) else {
                continue
            }
            for (number, key) in ["👍", "🎉", "👀", "🚀", "✅", "🙏", "💯", "🔥"].enumerated() {
                events.append(
                    ListsMessage(
                        "$r\(index)-\(number)", in: room, from: number.isMultiple(of: 2) ? ListsStore.bob : ListsStore.me, type: "m.reaction",
                        content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m\#(index)","key":"\#(key)"}}"#,
                        at: start + Int64(index) * 60_000 + Int64(number + 1) * 100))
            }
        }
        return events
    }

    /// What one row draws: its reactions' frames and its words' frames, in the row.
    struct Drawn: Equatable {
        let pills: [NSRect]
        let words: [NSRect]
    }

    /// What every loaded row of `timeline` draws, by row.
    static func drawn(_ timeline: TimelineViewController) -> [TimelineRowID: Drawn] {
        var drawn: [TimelineRowID: Drawn] = [:]
        timeline.table.enumerateAvailableRowViews { view, row in
            guard let view = view as? TimelineRowView, timeline.displayed.indices.contains(row) else {
                return
            }
            drawn[timeline.displayed[row].id] = Drawn(pills: view.pillFrames, words: view.textFrames)
        }
        return drawn
    }

    /// What is wrong with the rows `timeline` shows now, at the window's current width.
    static func faults(_ timeline: TimelineViewController) -> [String] {
        let table = timeline.table
        var faults: [String] = []
        let column = TimelineRowMetrics.textLeading + TimelineRowMetrics.textWidth(inTableOf: table.bounds.width)
        table.enumerateAvailableRowViews { view, row in
            let rect = table.rect(ofRow: row)
            if abs(view.frame.minY - rect.minY) > 0.5 || abs(view.frame.height - rect.height) > 0.5 {
                faults.append("row view \(row) at \(view.frame.minY) on \(rect.minY)")
            }
            guard let view = view as? TimelineRowView else {
                return
            }
            for pill in view.pillFrames where !view.bounds.insetBy(dx: -0.5, dy: -0.5).contains(pill) {
                faults.append("row \(row): a reaction at \(pill) outside the row \(view.bounds.size)")
            }
            for pill in view.pillFrames {
                for words in view.textFrames where words.intersects(pill.insetBy(dx: 0.5, dy: 0.5)) {
                    faults.append("row \(row): a reaction at \(pill) over words at \(words)")
                }
            }
            // A glyph's overhang (an italic, an emoji's side) may reach a point or two past the column; words laid out at
            // an older, wider column run tens of points past it.
            for words in view.textFrames where words.maxX > column + Self.overhang {
                faults.append("row \(row): words drawn to \(words.maxX), past the column's \(column)")
            }
        }
        return faults
    }

    /// The rows on screen that are not what a row laid out from nothing at the frame's width draws: words not laid out
    /// at that width, a height other than that width gives, or reactions, words or pixels other than a row view
    /// configured with a text typeset afresh (its own typesetter, no cache shared with the list) draws.
    static func stale(_ timeline: TimelineViewController, in host: NSWindow, model: TimelineModel) -> [String] {
        let table = timeline.table
        guard let width = timeline.layoutWidth else {
            return ["the list has no width"]
        }
        let typesetter = TimelineTextLayout(heights: HeightCache(), prepared: PreparedTextCache(), style: .standard, meter: UnmeteredLayout())
        let visible = table.rows(in: timeline.scrollView.contentView.documentVisibleRect)
        var found: [String] = []
        for row in visible.lowerBound..<visible.upperBound where timeline.displayed.indices.contains(row) {
            let item = timeline.displayed[row]
            guard let live = table.rowView(atRow: row, makeIfNecessary: false) as? TimelineRowView, let configuration = timeline.configuration(at: row) else {
                continue
            }
            var text: PreparedText?
            var textHeight = 0.0
            if let words = typesetter.textRow(for: item, width: width) {
                textHeight = typesetter.prepareNow(words, in: model.key)
                text = typesetter.preparedText(of: item, in: model.key, width: width)
                if timeline.environment.textLayout.preparedText(of: item, in: model.key, width: width) == nil {
                    found.append("row \(row): its words are not laid out at \(width.points) pt")
                    continue
                }
            }
            let height = TimelineRowMetrics.height(
                of: item, textHeight: textHeight, textWidth: CGFloat(width.points), intro: timeline.rowContext.intro, locale: timeline.environment.locale)
            let rect = table.rect(ofRow: row)
            if abs(rect.height - height) > 0.5 {
                found.append("row \(row): \(rect.height) pt high, \(height) at this width")
                continue
            }
            let fresh = TimelineRowView(frame: NSRect(x: 0, y: 0, width: rect.width, height: height))
            host.contentView?.addSubview(fresh)
            fresh.readMarkerLabelOverlaid = live.readMarkerLabelOverlaid
            fresh.configure(configuration.with(prepared: text))
            fresh.dividerPillHidden = live.dividerPillHidden
            fresh.thread = live.thread
            fresh.tableKeyboardFocus = live.tableKeyboardFocus
            fresh.layoutSubtreeIfNeeded()
            live.layoutSubtreeIfNeeded()
            if live.pillFrames != fresh.pillFrames {
                found.append("row \(row): reactions at \(live.pillFrames.first.map { "\($0)" } ?? "none"), at this width at \(fresh.pillFrames.first.map { "\($0)" } ?? "none")")
            } else if live.textFrames != fresh.textFrames {
                found.append("row \(row): words in \(live.textFrames.count) frames, at this width in \(fresh.textFrames.count)")
            } else if live.bounds.size == fresh.bounds.size, let difference = pixelsDiffer(live, fresh) {
                found.append("row \(row): pixels differ: \(difference)")
            }
            fresh.removeFromSuperview()
        }
        return found
    }

    /// How the drawings of `first` and `second`, of one size, differ; nil when they are the same.
    static func pixelsDiffer(_ first: NSView, _ second: NSView) -> String? {
        guard let a = first.bitmapImageRepForCachingDisplay(in: first.bounds), let b = second.bitmapImageRepForCachingDisplay(in: second.bounds) else {
            return "no drawing"
        }
        first.cacheDisplay(in: first.bounds, to: a)
        second.cacheDisplay(in: second.bounds, to: b)
        let left = ProbePixels(a)
        let right = ProbePixels(b)
        guard left.width == right.width, left.height == right.height else {
            return "sizes \(left.width)x\(left.height) and \(right.width)x\(right.height)"
        }
        var differing = 0
        for y in 0..<left.height where left.line(x: 0, y: y, count: left.width) != right.line(x: 0, y: y, count: right.width) {
            differing += 1
        }
        return differing == 0 ? nil : "\(differing) of \(left.height) pixel lines"
    }

    /// The row read: the first row whose top is on screen, with its top's distance from the viewport's top.
    static func reading(_ timeline: TimelineViewController) -> (row: TimelineRowID, offset: CGFloat)? {
        let viewport = timeline.scrollView.contentView.documentVisibleRect
        let range = timeline.table.rows(in: viewport)
        for index in range.lowerBound..<range.upperBound where timeline.displayed.indices.contains(index) {
            let rect = timeline.table.rect(ofRow: index)
            if rect.minY >= viewport.minY {
                return (timeline.displayed[index].id, rect.minY - viewport.minY)
            }
        }
        return nil
    }

    @Test(arguments: TranscriptLiveResizeTests.cases)
    func liveResizeKeepsReactionsAndRowsInPlace(_ test: Case) async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Resize", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(try Self.conversation(test.place.messages))
        let window = TimelineWindow(store: store)
        let host = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: test.way.widths[0], height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = window.timeline
        host.setContentSize(NSSize(width: test.way.widths[0], height: 600))
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        var paneHeight: CGFloat = 600
        if test.place == .short {
            host.setContentSize(NSSize(width: 900, height: 600))
            host.layoutIfNeeded()
            _ = await window.settle(model)
            let rows = timeline.table.rect(ofRow: timeline.table.numberOfRows - 1).maxY
            paneHeight = rows + 24 + (600 - timeline.scrollView.contentView.bounds.height)
            host.setContentSize(NSSize(width: test.way.widths[0], height: paneHeight))
            host.layoutIfNeeded()
            _ = await window.settle(model)
        }
        if test.place == .reading {
            let clip = timeline.scrollView.contentView
            clip.scroll(to: NSPoint(x: 0, y: timeline.table.rect(ofRow: 25).minY + 10))
            timeline.scrollView.reflectScrolledClipView(clip)
            host.layoutIfNeeded()
            _ = await window.settle(model)
        }
        let read = try #require(Self.reading(timeline))
        let fitsBefore = timeline.table.bounds.height <= timeline.scrollView.contentView.bounds.height
        var frames: [String] = []
        let asked = window.pagination.demands.count

        // Act
        host.resizing = true
        timeline.view.viewWillStartLiveResize()
        for width in test.way.widths.dropFirst() {
            host.setContentSize(NSSize(width: width, height: paneHeight))
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
            var faults = Self.faults(timeline) + Self.stale(timeline, in: host, model: model)
            let onScreen = timeline.table.rows(in: timeline.scrollView.contentView.documentVisibleRect).length
            if timeline.statistics.widthPasses > onScreen + 1 {
                faults.append("\(timeline.statistics.widthPasses) passes for \(onScreen) rows on screen")
            }
            switch test.place {
            case .atEnd, .short:
                if !timeline.isPinnedToLiveEdge {
                    faults.append("the list left its end")
                }
            case .reading:
                let place = timeline.displayed.firstIndex { $0.id == read.row }.map { timeline.table.rect(ofRow: $0).minY - timeline.scrollView.contentView.documentVisibleRect.minY }
                if place.map({ abs($0 - read.offset) > 0.5 }) ?? true {
                    faults.append("the row read moved from \(read.offset) to \(String(describing: place))")
                }
            }
            if !faults.isEmpty {
                frames.append("\(Int(width)) pt: \(faults.count) faults: \(faults.prefix(3))")
            }
            _ = await window.settle(model, bound: 4)
        }
        let lastLive = Self.drawn(timeline)
        host.resizing = false
        timeline.view.viewDidEndLiveResize()
        _ = await window.settle(model)
        host.layoutIfNeeded()
        let ended = Self.drawn(timeline)
        let askedDuringTheResize = window.pagination.demands.count - asked
        let changedAtTheEnd = ended.filter { row, drawn in lastLive[row].map { $0 != drawn } ?? false }.map(\.key)
        let endFaults = Self.faults(timeline)
        let narrowFits = test.way == .narrower ? timeline.table.bounds.height <= timeline.scrollView.contentView.bounds.height : fitsBefore
        host.close()
        window.close()
        await store.release()

        // Assert
        if test.place == .short {
            #expect(test.way == .narrower ? fitsBefore && !narrowFits : !fitsBefore, "the conversation fits the pane only at 900 pt")
        }
        #expect(askedDuringTheResize == 0, "the resize asked for history \(askedDuringTheResize) times")
        #expect(frames.isEmpty, "\(frames.count) of \(test.way.widths.count - 1) frames: \(frames.prefix(4))")
        #expect(changedAtTheEnd.isEmpty, "rows drawn otherwise once the resize ended: \(changedAtTheEnd.count): \(changedAtTheEnd.prefix(3))")
        #expect(endFaults.isEmpty, "\(endFaults.prefix(3))")
    }

    /// The cost of a live resize in a long conversation (four hundred messages, every third long, every fifth a
    /// picture, every second with eight reactions), at the list's end, narrowed from 900 to 520 pt and widened back by
    /// 10 pt a frame: each frame typesets on the main actor only rows its passes took, the rows on screen at the start of
    /// one of them, each once (not the rows on screen before and after the frame: a row revealed at the top can be pushed
    /// off again within the frame), never the conversation; a row typeset at a width is not
    /// typeset at it again, so a second layout at the same width and a frame that changes only the height typeset
    /// nothing. The counts are printed as the cost of a frame.
    @Test func aFrameOfALiveResizeTypesetsOnlyTheRowsOnScreen() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Resize", members: [ListsStore.alice, ListsStore.bob])
        let events = try Self.conversation(400)
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<min(first + 500, events.count)]))
        }
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, meter: work)
        let host = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = window.timeline
        host.setContentSize(NSSize(width: 900, height: 600))
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        let rowCount = timeline.displayed.count
        var steps: [(typeset: Int, seen: Int, again: Int)] = []
        let widths = Array(stride(from: 890, through: 520, by: -10)) + Array(stride(from: 530, through: 900, by: 10))

        // Act
        host.resizing = true
        timeline.view.viewWillStartLiveResize()
        for width in [520.0, 900.0] {
            host.setContentSize(NSSize(width: width, height: 600))
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
        }
        let restoredWidthFaults = Self.stale(timeline, in: host, model: model)
        for width in widths {
            let before = work.count(of: .rowMeasuredOnMainActor)
            host.setContentSize(NSSize(width: CGFloat(width), height: 600))
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
            let typeset = work.count(of: .rowMeasuredOnMainActor) - before
            let seen = timeline.statistics.widthRowsLaidOut
            host.setContentSize(NSSize(width: CGFloat(width), height: 600))
            timeline.view.needsLayout = true
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
            steps.append((typeset, seen, work.count(of: .rowMeasuredOnMainActor) - before - typeset + timeline.statistics.widthPasses))
            _ = await window.settle(model, bound: 4)
        }
        host.resizing = false
        timeline.view.viewDidEndLiveResize()
        _ = await window.settle(model)
        host.close()
        window.close()
        await store.release()
        print(
            "live-resize-cost: \(steps.count) frames in \(rowCount) rows; typeset per frame at most \(steps.map(\.typeset).max() ?? 0) "
                + "(\(steps.map(\.seen).max() ?? 0) rows taken by its passes), \(steps.map(\.typeset).reduce(0, +)) in all")

        // Assert
        #expect(restoredWidthFaults.isEmpty, "returning to the last complete width left stale rows: \(restoredWidthFaults.prefix(3))")
        #expect(steps.first.map { $0.typeset > 0 } == true, "the first frame typeset the rows on screen")
        #expect(steps.allSatisfy { $0.typeset <= $0.seen }, "\(steps.filter { $0.typeset > $0.seen }.prefix(3))")
        #expect(steps.allSatisfy { $0.again == 0 }, "a second layout at the same width laid rows out again: \(steps.filter { $0.again > 0 }.prefix(3))")
    }

    /// A chain the restored place reveals at the top, longer than any small number of passes: the list at its end in a
    /// tall pane over very long messages that each carry eight reactions, widened from 400 to 1600 pt in one frame of a
    /// live resize. Every row on screen shrinks; each pass's restore reveals rows above at their old height, which shrink in
    /// turn. The frame makes more than four passes, and every row on screen in it is laid out at 1600 pt.
    @Test func aLongChainOfRowsRevealedAtTheEndIsLaidOutInOneFrame() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Resize", members: [ListsStore.alice, ListsStore.bob])
        var events: [ListsMessage] = []
        for index in 0..<120 {
            events.append(
                ListsMessage(
                    "$m\(index)", in: Self.room, from: index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob,
                    body: "\(index): " + Array(repeating: Self.long, count: 5).joined(separator: " "), at: Self.start + Int64(index) * 60_000))
            for (number, key) in ["👍", "🎉", "👀", "🚀", "✅", "🙏", "💯", "🔥"].enumerated() {
                events.append(
                    ListsMessage(
                        "$r\(index)-\(number)", in: Self.room, from: number.isMultiple(of: 2) ? ListsStore.bob : ListsStore.me, type: "m.reaction",
                        content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"$m\#(index)","key":"\#(key)"}}"#,
                        at: Self.start + Int64(index) * 60_000 + Int64(number + 1) * 100))
            }
        }
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<min(first + 500, events.count)]))
        }
        let window = TimelineWindow(store: store)
        let host = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 2400), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = window.timeline
        host.setContentSize(NSSize(width: 400, height: 2400))
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)

        // Act
        host.resizing = true
        timeline.view.viewWillStartLiveResize()
        host.setContentSize(NSSize(width: 1600, height: 2400))
        host.layoutIfNeeded()
        timeline.view.layoutSubtreeIfNeeded()
        let passes = timeline.statistics.widthPasses
        let frame = Self.faults(timeline) + Self.stale(timeline, in: host, model: model)
        let pinned = timeline.isPinnedToLiveEdge
        host.resizing = false
        timeline.view.viewDidEndLiveResize()
        _ = await window.settle(model)
        host.close()
        window.close()
        await store.release()

        // Assert
        #expect(passes > 4, "the frame made \(passes) passes")
        #expect(pinned)
        #expect(frame.isEmpty, "\(frame.count) faults: \(frame.prefix(3))")
    }

    /// A message's content holding words, custom emote number `index` among them, and a long sentence.
    static func emoteContent(_ index: Int) -> String {
        #"{"msgtype":"m.text","body":"\#(index) :e\#(index): \#(long)","format":"org.matrix.custom.html","formatted_body":"\#(index) <img data-mx-emoticon src=\"mxc://s/e\#(index)\" alt=\"e\#(index)\" title=\"e\#(index)\" height=\"32\"> \#(long)"}"#
    }

    /// The source of custom emote number `index`.
    static func emote(_ index: Int) throws -> MxcUri {
        try MxcUri("mxc://s/e\(index)")
    }

    /// A conversation whose newest messages each hold a custom emote among their words: the emotes are delivered, the
    /// person selects the words of the newest message, and drags the window narrower. At every frame that row keeps its
    /// view, its selection and its emote (never its placeholder), and no emote is asked for again.
    @Test func aSelectionAndEmotesStayThroughALiveResize() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Resize", members: [ListsStore.alice, ListsStore.bob])
        try await store.sync(
            (0..<12).map { index in
                ListsMessage(
                    "$e\(index)", in: Self.room, from: index.isMultiple(of: 2) ? ListsStore.alice : ListsStore.bob, type: "m.room.message",
                    content: Self.emoteContent(index),
                    at: Self.start + Int64(index) * 600_000)
            })
        let source = RecordingInlineImages(delivering: nil)
        let window = TimelineWindow(store: store, inlineImages: TimelineInlineImages(source: source, scale: 2))
        let host = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = window.timeline
        host.setContentSize(NSSize(width: 900, height: 600))
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        source.deliverToAll(try InlineImageTests.red())
        let newest = timeline.displayed.count - 1
        let row = try #require(timeline.table.rowView(atRow: newest, makeIfNecessary: false) as? TimelineRowView)
        let emote = try Self.emote(11)
        row.textView.selectAll(nil)
        let selected = row.textView.selectedRange
        let asked = source.subscribed.count
        var frames: [String] = []

        // Act
        host.resizing = true
        timeline.view.viewWillStartLiveResize()
        for width in stride(from: 880, through: 560, by: -20) {
            host.setContentSize(NSSize(width: CGFloat(width), height: 600))
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
            let now = timeline.table.rowView(atRow: timeline.displayed.count - 1, makeIfNecessary: false)
            var faults: [String] = []
            if now !== row {
                faults.append("the row has another view")
            }
            if row.textView.selectedRange != selected {
                faults.append("the selection is \(String(describing: row.textView.selectedRange))")
            }
            if !row.textView.hasInlineImage(emote) {
                faults.append("the emote shows its placeholder")
            }
            if !faults.isEmpty {
                frames.append("\(width) pt: \(faults)")
            }
            _ = await window.settle(model, bound: 4)
        }
        let askedAgain = source.subscribed.prefix(asked).count == asked ? source.subscribed.dropFirst(asked).filter { $0.source == emote }.count : -1
        host.resizing = false
        timeline.view.viewDidEndLiveResize()
        _ = await window.settle(model)
        host.close()
        window.close()
        await store.release()

        // Assert
        #expect(selected != nil)
        #expect(frames.isEmpty, "\(frames.count) frames: \(frames.prefix(4))")
        #expect(askedAgain == 0, "the newest message's emote was asked for again \(askedAgain) times")
    }

    /// A width change in one step, as the thread panel opening makes it (the split laid out at the card's first width,
    /// then at its own), over a long conversation at its end: each of the two widths lays the rows on screen out once,
    /// typesetting only rows its passes took, each once, every row on screen is laid out at the width it ends
    /// at in that frame, and the layouts that follow at the same width, until the off-main job applies every row,
    /// lay out nothing.
    @Test func aWidthChangeInOneStepLaysTheRowsOnScreenOutOncePerWidth() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Resize", members: [ListsStore.alice, ListsStore.bob])
        let events = try Self.conversation(400)
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<min(first + 500, events.count)]))
        }
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, meter: work)
        let host = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = window.timeline
        host.setContentSize(NSSize(width: 900, height: 600))
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        var widths: [(typeset: Int, seen: Int, passes: Int)] = []
        var again: [Int] = []

        // Act
        for width in [720, 600] {
            let before = work.count(of: .rowMeasuredOnMainActor)
            host.setContentSize(NSSize(width: CGFloat(width), height: 600))
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
            widths.append((work.count(of: .rowMeasuredOnMainActor) - before, timeline.statistics.widthRowsLaidOut, timeline.statistics.widthPasses))
        }
        let frame = Self.faults(timeline) + Self.stale(timeline, in: host, model: model)
        let pinned = timeline.isPinnedToLiveEdge
        for _ in 0..<3 {
            let before = work.count(of: .rowMeasuredOnMainActor)
            timeline.view.needsLayout = true
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
            again.append(work.count(of: .rowMeasuredOnMainActor) - before + timeline.statistics.widthPasses)
        }
        _ = await window.settle(model)
        host.layoutIfNeeded()
        let settled = Self.faults(timeline) + Self.stale(timeline, in: host, model: model)
        host.close()
        window.close()
        await store.release()

        // Assert
        #expect(widths.allSatisfy { $0.passes >= 1 && $0.typeset <= $0.seen }, "\(widths)")
        #expect(frame.isEmpty, "the frame of the change: \(frame.prefix(3))")
        #expect(pinned, "the list kept its end")
        #expect(again == [0, 0, 0], "layouts at the same width laid rows out again: \(again)")
        #expect(settled.isEmpty, "\(settled.prefix(3))")
    }

    /// A width change in one step over a conversation short enough to show its intro, whose words wrap with the column:
    /// the frame of the change gives the intro and every row its height at the new width, so the off-main job that
    /// follows moves nothing (the shell pass's report: the list dropped some frames after the window narrowed).
    @Test func theIntroTakesItsHeightInTheFrameOfAWidthChange() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "a-conversation-name-long-enough-to-wrap-the-intro", members: [ListsStore.alice, ListsStore.bob])
        let create = ListsMessage(
            "$create", in: Self.room, from: ListsStore.alice, type: "m.room.create", content: #"{"room_version":"11"}"#, at: Self.start - 1_000, stateKey: "")
        try await store.sync([create] + (try Self.conversation(3)))
        let window = TimelineWindow(store: store)
        let host = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 900), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = window.timeline
        host.setContentSize(NSSize(width: 900, height: 900))
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        await window.run { timeline.rowContext.intro != .unknown }
        _ = await window.settle(model)
        let intro = try #require(timeline.displayed.firstIndex { $0.content == .boundary(.roomStart) }, "the intro shows")
        let wide = timeline.table.rect(ofRow: intro).height - RoomIntroTokens.top(at: CGFloat(try #require(timeline.layoutWidth).points))
        var moved: [String] = []

        // Act
        host.setContentSize(NSSize(width: 420, height: 900))
        host.layoutIfNeeded()
        timeline.view.layoutSubtreeIfNeeded()
        let frame = Self.stale(timeline, in: host, model: model)
        let narrow = timeline.table.rect(ofRow: intro).height - RoomIntroTokens.top(at: CGFloat(try #require(timeline.layoutWidth).points))
        let tops = Self.tops(timeline)
        _ = await window.settle(model)
        host.layoutIfNeeded()
        let settledTops = Self.tops(timeline)
        for (row, top) in tops {
            if let settled = settledTops[row], abs(top - settled) > 0.5 {
                moved.append("\(row): \(top) to \(settled)")
            }
        }
        host.close()
        window.close()
        await store.release()

        // Assert
        #expect(narrow > wide, "the intro's words wrap at the narrow width: \(wide) to \(narrow)")
        #expect(frame.isEmpty, "the frame of the change: \(frame.prefix(3))")
        #expect(moved.isEmpty, "rows moved after the frame of the change: \(moved)")
    }

    /// Where each row's top lies below the viewport's top, by row.
    static func tops(_ timeline: TimelineViewController) -> [TimelineRowID: CGFloat] {
        Dictionary(uniqueKeysWithValues: timeline.displayed.indices.map { index in
            (timeline.displayed[index].id, timeline.table.rect(ofRow: index).minY - timeline.scrollView.contentView.bounds.minY)
        })
    }

    /// Two width changes in one step each, the second before the off-main job the first started has applied (the panel
    /// opening, then the list pane giving way): what the job measured at the first width is never applied once the list
    /// has the second, so the heights are never those of the first width again, and no layout after the change makes a
    /// further pass at the second width until its own job applies.
    @Test func aLateResultForAnEarlierWidthIsNotApplied() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Resize", members: [ListsStore.alice, ListsStore.bob])
        let events = try Self.conversation(400)
        for first in stride(from: 0, to: events.count, by: 500) {
            try await store.sync(Array(events[first..<min(first + 500, events.count)]))
        }
        let window = TimelineWindow(store: store)
        let host = ResizingWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: true)
        host.isReleasedWhenClosed = false
        host.contentViewController = window.timeline
        host.setContentSize(NSSize(width: 900, height: 600))
        let timeline = window.timeline
        let model = window.model(of: Self.room)
        timeline.show(model, history: window.pagination)
        _ = await window.settle(model)
        host.setContentSize(NSSize(width: 720, height: 600))
        host.layoutIfNeeded()
        timeline.view.layoutSubtreeIfNeeded()
        let first = try #require(timeline.layoutWidth)
        window.frames.refresh()
        let jobs = timeline.statistics.layoutJobs
        var appliedFirst = 0
        var passes: [Int] = []

        // Act
        host.setContentSize(NSSize(width: 600, height: 600))
        host.layoutIfNeeded()
        timeline.view.layoutSubtreeIfNeeded()
        let second = try #require(timeline.layoutWidth)
        for _ in 0..<80 {
            await model.untilQueryRunning(atMost: 1)
            await timeline.tasks.untilRunning(atMost: 0)
            if window.scheduler.state == .paused {
                break
            }
            window.frames.refresh()
            if timeline.heightsWidth == .width(first) {
                appliedFirst += 1
            }
            timeline.view.needsLayout = true
            host.layoutIfNeeded()
            timeline.view.layoutSubtreeIfNeeded()
            passes.append(timeline.statistics.widthPasses)
        }
        let final = timeline.heightsWidth
        let faults = Self.faults(timeline) + Self.stale(timeline, in: host, model: model)
        host.close()
        window.close()
        await store.release()

        // Assert
        #expect(timeline.statistics.layoutJobs >= jobs && jobs > 0, "the first width started its job")
        #expect(appliedFirst == 0, "the first width's heights were applied \(appliedFirst) times after the list had the second")
        #expect(passes.allSatisfy { $0 == 0 }, "layouts after the change made passes: \(passes)")
        #expect(final == .width(second))
        #expect(faults.isEmpty, "\(faults.prefix(3))")
    }
}
