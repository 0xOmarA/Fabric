import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// Every frame of a conversation switch (the owner's recording of 2026-11-24 11:18, three faults in one switch;
/// DECISIONS "Motion"): until the swap the window shows the conversation shown before as it was, and the picture laid
/// over its pane while the next one is read draws its dates as the pane drew them (no second date at the pane's leading
/// edge, the pinned date keeps its capsule); from the frame that shows the next conversation every row and every date is
/// where it stays, and the scroller does not show because the conversation changed. Three conversations are switched
/// among in both directions, by pointer and by key: one that opens at its newest messages with three days, one that
/// opens at its first unread message, and one that reopens where it was read, in the middle of its history.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationSwitchEveryFrameCompositionTests {
    /// One frame of the window: the conversation the list draws selected, the one the pane shows, where each shown row
    /// and each date lies (window points), and the transcript's scroller.
    struct Frame: Equatable, CustomStringConvertible {
        let selected: [String]
        let shown: String
        let rows: [String]
        let markers: [String]
        let scroller: String

        var description: String { "selected \(selected), shows \(shown), \(rows.count) rows, markers \(markers), scroller \(scroller)" }
    }

    /// The window now; under the picture of the conversation shown before, that conversation, as the picture shows it.
    static func frame(_ open: OpenWindow, underPicture: String?, before: Frame?) -> Frame {
        let window = open.window
        window.window?.contentView?.layoutSubtreeIfNeeded()
        var selected: [String] = []
        open.session.list.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? RoomListRowView, row.isSelected, let item = row.item {
                selected.append(open.rooms.firstIndex(of: item.id).map { "Room \($0)" } ?? item.id.rawValue)
            }
        }
        if let underPicture, let before {
            return Frame(selected: selected, shown: underPicture, rows: before.rows, markers: before.markers, scroller: before.scroller)
        }
        let timeline = window.timeline
        let table = timeline.table
        let clip = timeline.scrollView.contentView
        let shownRect = clip.convert(clip.bounds, to: nil)
        let visible = table.rows(in: table.visibleRect)
        var rows: [String] = []
        var rooms = Set<String>()
        for index in visible.location..<NSMaxRange(visible) where timeline.displayed.indices.contains(index) {
            guard let view = table.rowView(atRow: index, makeIfNecessary: false) else {
                continue
            }
            let box = view.convert(view.bounds, to: nil)
            guard box.intersects(shownRect) else {
                continue
            }
            rows.append("\(timeline.displayed[index].id) \(Int(box.minY.rounded()))")
            if case .item(.event(let event)) = timeline.displayed[index].id, let room = Int(event.rawValue.dropFirst(2).prefix(1)) {
                rooms.insert("Room \(room)")
            }
        }
        var markers: [String] = []
        let sticky = timeline.stickyDate
        if !sticky.isHidden, let pill = sticky.presentation.pill {
            markers.append(Self.marker(pill, in: sticky))
        }
        for index in visible.location..<NSMaxRange(visible) {
            if let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView,
                let pill = row.subviews.compactMap({ $0 as? DatePillView }).first, !pill.isHidden, let layout = pill.presentation.pill
            {
                markers.append(Self.marker(layout, in: pill))
            }
        }
        let scroller = timeline.scrollView.verticalScroller
        let scrollerState = scroller.map { "\($0.isHidden ? "hidden" : "shown") \(($0.alphaValue * 10).rounded() / 10)" } ?? "none"
        return Frame(selected: selected.sorted(), shown: rooms.isEmpty ? "none" : rooms.sorted().joined(separator: "+"), rows: rows,
                     markers: markers.sorted(), scroller: scrollerState)
    }

    /// A drawn pill: its words, its frame in the window, its opacity and whether a layer animation runs on it.
    static func marker(_ layout: DatePillLayout, in view: DatePillView) -> String {
        let frame = view.convert(layout.frame, to: nil)
        let animating = !(view.layer?.animationKeys() ?? []).isEmpty
        return "\(layout.label) \(Int(frame.minX.rounded())),\(Int(frame.minY.rounded())) \(view.alphaValue)\(animating ? " animating" : "")"
    }

    /// The dates the pane draws just before the press, in window points: each divider's pill and the pinned date's.
    struct DatesBefore {
        let dividers: [CGRect]
        let sticky: CGRect?
    }

    /// Reads the dates the pane draws before the press.
    static func readDatesBefore(_ open: OpenWindow) -> DatesBefore {
        let timeline = open.window.timeline
        let table = timeline.table
        let visible = table.rows(in: table.visibleRect)
        let dividers = (visible.location..<NSMaxRange(visible)).compactMap { index -> CGRect? in
            guard let row = table.rowView(atRow: index, makeIfNecessary: false) as? TimelineRowView,
                let pill = row.subviews.compactMap({ $0 as? DatePillView }).first, !pill.isHidden, let layout = pill.presentation.pill
            else {
                return nil
            }
            return pill.convert(layout.frame, to: nil)
        }
        let sticky = timeline.stickyDate
        return DatesBefore(dividers: dividers, sticky: !sticky.isHidden ? sticky.presentation.pill.map { sticky.convert($0.frame, to: nil) } : nil)
    }

    /// What the pane's picture draws wrong against the dates the pane drew before: ink at the pane's leading edge on the
    /// line of a divider's date, just above its rule, where the same line far to the trailing side is bare; and a pinned
    /// date drawn without its capsule (the capsule's padding before its words as bare as the background beside it).
    static func pictureFaults(_ open: OpenWindow, dates: DatesBefore) -> [String] {
        guard let cover = (open.window.window as? ShellWindow)?.conversationCover, let image = cover.image,
            let rep = image.representations.first as? NSBitmapImageRep
        else {
            return ["no picture covers the pane"]
        }
        let pane = cover
        let scale = CGFloat(rep.pixelsWide) / max(pane.bounds.width, 1)
        func colour(at point: CGPoint) -> NSColor? {
            // A point of the pane, as a pixel of the picture counted from its top.
            let fromTop = pane.isFlipped ? point.y : pane.bounds.height - point.y
            return rep.colorAt(x: Int(point.x * scale), y: Int(fromTop * scale))
        }
        func differs(_ a: NSColor?, _ b: NSColor?) -> Bool {
            guard let a = a?.usingColorSpace(.sRGB), let b = b?.usingColorSpace(.sRGB) else {
                return false
            }
            return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent) > 0.15
        }
        var faults: [String] = []
        for pill in dates.dividers {
            let line = pane.convert(pill, from: nil)
            let above = pane.isFlipped ? line.midY - 4 : line.midY + 4
            let bare = colour(at: CGPoint(x: pane.bounds.width - 12, y: above))
            let probe = stride(from: CGFloat(4), to: line.minX - 12, by: 2).map { CGPoint(x: $0, y: above) }
            if probe.contains(where: { differs(colour(at: $0), bare) }) {
                faults.append("ink at the pane's leading edge on the line of the date at \(Int(line.minY))")
            }
        }
        if let sticky = dates.sticky {
            let capsule = pane.convert(sticky, from: nil)
            let inside = colour(at: CGPoint(x: capsule.minX + 5, y: capsule.midY))
            let beside = colour(at: CGPoint(x: capsule.minX - 8, y: capsule.midY))
            if !differs(inside, beside) {
                faults.append("the pinned date's capsule is not drawn in the picture")
            }
        }
        return faults
    }

    /// The frames from choosing `room` (as the pointer or the keyboard does) until half a second after it shows, on the
    /// scene's clock, and the faults of the pane's picture at the press.
    static func switchFrames(_ open: OpenWindow, to room: RoomId, from: String, named name: String, origin: OpenOrigin) async -> (frames: [Frame], picture: [String]) {
        var frames: [Frame] = []
        let before = Self.frame(open, underPicture: nil, before: nil)
        frames.append(before)
        let dates = Self.readDatesBefore(open)
        open.session.open(room, origin: origin)
        let picture = open.window.paneCurtainShows ? Self.pictureFaults(open, dates: dates) : []
        let record = {
            let now = Self.frame(open, underPicture: open.window.paneCurtainShows ? from : nil, before: before)
            if frames.last != now {
                frames.append(now)
            }
        }
        record()
        await open.scene.settle {
            record()
            return frames.last?.shown == name && !open.window.paneCurtainShows
        }
        for _ in 0..<10 {
            await open.scene.time.advance(by: .milliseconds(50))
            record()
        }
        return (frames, picture)
    }

    /// What is wrong with a switch's frames: a frame before the swap that differs from the one before the press, a
    /// frame from the swap on that differs from the last, the list selecting another conversation than the pane shows.
    static func faults(of frames: [Frame], from: String, to: String) -> [String] {
        guard let first = frames.first, let last = frames.last else {
            return ["no frame"]
        }
        var found: [String] = []
        let swap = frames.firstIndex { $0.shown == to }
        for frame in frames[..<(swap ?? frames.count)] where frame.rows != first.rows || frame.markers != first.markers || frame.scroller != first.scroller {
            found.append("before the swap: \(frame) differs from before the press: \(first)")
        }
        guard let swap else {
            return found + ["\(to) never showed"]
        }
        for frame in frames[swap...] where frame != last {
            found.append("from the swap on: \(frame) differs from the last frame: \(last)")
        }
        for frame in frames where frame.selected != [frame.shown] && frame.shown != "none" {
            found.append("the list selects \(frame.selected) while the pane shows \(frame.shown)")
        }
        return found
    }

    /// Room 0 opens at its newest with three days, Room 1 at its first unread, Room 2, read in the middle of its history,
    /// where it was read: every switch among them, both ways, by pointer and by key, is whole in the frames above.
    @Test func everySwitchIsWholeFromThePressToTheEnd() async throws {
        // Arrange
        let room0 = try RoomId("!room0:fabric.test")
        let room2 = try RoomId("!room2:fabric.test")
        let history = (0..<60).map { index in
            SceneMessage.text("$m2-h\(index):fabric.test", in: room2, body: "older message \(index) of the long conversation",
                              at: 1_700_000_100_000 - 86_400_000 + Int64(index) * 60_000)
        }
        let open = try await OpenWindow.launch(
            rooms: 3, messages: 20, unreadIn: [1], extra: ConversationSwitchDatesCompositionTests.earlierDays(in: room0) + history)
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[2])
        let scroll = open.window.timeline.scrollView
        scroll.contentView.scroll(to: NSPoint(x: 0, y: (scroll.documentView?.frame.height ?? 0) / 2))
        scroll.reflectScrolledClipView(scroll.contentView)
        open.window.window?.contentView?.layoutSubtreeIfNeeded()
        try await open.showRoomWithRows(open.rooms[0])
        let steps: [(Int, Int, OpenOrigin)] = [(0, 1, .pointer), (1, 2, .keyboard), (2, 0, .pointer), (0, 2, .keyboard), (2, 1, .pointer), (1, 0, .keyboard)]

        // Act
        var faults: [String] = []
        for (from, to, origin) in steps {
            let result = await Self.switchFrames(open, to: open.rooms[to], from: "Room \(from)", named: "Room \(to)", origin: origin)
            faults += Self.faults(of: result.frames, from: "Room \(from)", to: "Room \(to)").map { "Room \(from) to Room \(to): \($0)" }
            faults += result.picture.map { "Room \(from) to Room \(to), the picture: \($0)" }
        }
        await open.close()

        // Assert
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }
    /// V3N-3: a conversation not opened before, shorter than the list, whose older history is a gap the list fills itself:
    /// switched to while that history is still on its way, it shows in one frame whole, with its intro at the top, never
    /// "Loading messages…" first and the intro a moment later. The server answers the history 80 ms after it is asked,
    /// under the picture's bound.
    @Test func aConversationNotOpenedBeforeShowsItsIntroInItsFirstFrame() async throws {
        // Arrange
        let room1 = try RoomId("!room1:fabric.test")
        let messagesPath = "/_matrix/client/v3/rooms/!room1:fabric.test/messages"
        let live = (0..<3).map { index in
            SceneMessage.text("$m1-\(index):fabric.test", in: room1, body: "live message \(index)", at: 1_700_000_200_000 + Int64(index) * 60_000)
        }
        let older = (0..<3).map { offset in
            #"{"event_id":"$m1-older\#(offset):fabric.test","room_id":"!room1:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":\#(1_700_000_100_000 - Int64(offset) * 60_000),"content":{"msgtype":"m.text","body":"older \#(offset)"}}"#
        }
        let page = #"{"start":"p0","chunk":[\#(older.joined(separator: ","))]}"#
        let room0 = (0..<3).map { index in
            SceneMessage.text("$m0-\(index):fabric.test", in: try! RoomId("!room0:fabric.test"), body: "message \(index)", at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
        let open = try await OpenWindow.launch(rooms: 2, extra: room0) { scene, account in
            try await scene.sync(live, in: account.key, history: .gapAbove("p0"))
            scene.transport.answer(.get, "/_matrix/client/v3/sync", status: 200, body: #"{"next_batch":"s-cold"}"#)
        }
        await open.waitUntilOwned()
        try await open.showRoomWithRows(open.rooms[0])
        var frames = [Self.frame(open, underPicture: nil, before: nil)]
        let before = frames[0]
        /// Reads the window and keeps the frame when it differs from the last.
        func record() {
            let now = Self.frame(open, underPicture: open.window.paneCurtainShows ? "Room 0" : nil, before: before)
            if frames.last != now { frames.append(now) }
        }

        // Act
        open.session.open(room1, origin: .pointer)
        record()
        await open.scene.transport.waitForRequests(1, .get, prefix: messagesPath)
        record()
        for _ in 0..<5 {
            await open.scene.time.advance(by: .milliseconds(16))
            record()
        }
        open.scene.transport.answerOnce(.get, messagesPath, status: 200, body: page)
        await open.scene.settle {
            record()
            return !open.window.paneCurtainShows && open.window.timeline.displayed.contains { $0.id == .item(.event(try! EventId("$m1-older0:fabric.test"))) }
        }
        for _ in 0..<10 {
            await open.scene.time.advance(by: .milliseconds(50))
            record()
        }
        let faults = Self.faults(of: frames, from: "Room 0", to: "Room 1")
        await open.close()

        // Assert
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }
}
