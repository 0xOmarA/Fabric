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

/// Opens by pointer and keyboard, including conversations with unread messages and history gaps. The chosen
/// destination responds immediately and the first screen of local messages lands at a stable offset.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ConversationSwitchEveryFrameCompositionTests {
    /// One frame of the window: the conversation the list draws selected, the one the pane shows, where each shown row
    /// and each date lies (window points), and the transcript's scroller.
    struct Frame: Equatable, CustomStringConvertible {
        let selected: [String]
        let header: String
        let shown: String
        let rows: [String]
        let markers: [String]
        let scroller: String

        var description: String { "selected \(selected), shows \(shown), \(rows.count) rows, markers \(markers), scroller \(scroller)" }
    }

    /// What the sidebar, header and transcript draw now.
    static func frame(_ open: OpenWindow) -> Frame {
        let window = open.window
        window.window?.contentView?.layoutSubtreeIfNeeded()
        var selected: [String] = []
        open.session.list.table.enumerateAvailableRowViews { view, _ in
            if let row = view as? RoomListRowView, row.showsSelection, let item = row.item {
                selected.append(open.rooms.firstIndex(of: item.id).map { "Room \($0)" } ?? item.id.rawValue)
            }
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
        return Frame(selected: selected.sorted(), header: window.header.accessibilityValue() as? String ?? "",
                     shown: rooms.isEmpty ? "none" : rooms.sorted().joined(separator: "+"), rows: rows,
                     markers: markers.sorted(), scroller: scrollerState)
    }

    /// A drawn pill: its words, its frame in the window, its opacity and whether a layer animation runs on it.
    static func marker(_ layout: DatePillLayout, in view: DatePillView) -> String {
        let frame = view.convert(layout.frame, to: nil)
        let animating = !(view.layer?.animationKeys() ?? []).isEmpty
        return "\(layout.label) \(Int(frame.minX.rounded())),\(Int(frame.minY.rounded())) \(view.alphaValue)\(animating ? " animating" : "")"
    }

    /// Records the initial selection and the next half-second of frames after the first message appears.
    static func switchFrames(_ open: OpenWindow, to room: RoomId, named name: String, origin: OpenOrigin) async -> [Frame] {
        var frames = [frame(open)]
        open.session.open(room, origin: origin)
        #expect(!open.window.paneCurtainShows)
        let record = {
            let now = frame(open)
            if frames.last != now { frames.append(now) }
        }
        record()
        await open.scene.settle {
            record()
            return frames.last?.shown == name
        }
        for _ in 0..<10 {
            await open.scene.time.advance(by: .milliseconds(50))
            record()
        }
        return frames
    }

    static func faults(of frames: [Frame], to destination: String, allowHistoryUpdates: Bool = false) -> [String] {
        var found: [String] = []
        guard let firstMessage = frames.dropFirst().firstIndex(where: { $0.shown == destination }), let last = frames.last else {
            return ["\(destination) never showed"]
        }
        for frame in frames.dropFirst() {
            if frame.header != destination || frame.selected != [destination] {
                found.append("the destination did not respond immediately: \(frame)")
            }
            if frame.shown != "none" && frame.shown != destination {
                found.append("messages under the wrong header: \(frame)")
            }
        }
        if !allowHistoryUpdates {
            for frame in frames[firstMessage...] where frame != last {
                found.append("the first screen moved: \(frame) differs from \(last)")
            }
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
            let frames = await Self.switchFrames(open, to: open.rooms[to], named: "Room \(to)", origin: origin)
            faults += Self.faults(of: frames, to: "Room \(to)").map { "Room \(from) to Room \(to): \($0)" }
        }
        await open.close()

        // Assert
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }
    /// A history gap may take a network round trip. The available messages draw while the request is held, and the
    /// rest of the transcript arrives after the server answers.
    @Test func aConversationShowsLocalMessagesBeforeTheHistoryRequestCompletes() async throws {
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
        var frames = [Self.frame(open)]
        func record() {
            let now = Self.frame(open)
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
        #expect(frames.contains { $0.shown == "Room 1" })
        #expect(!open.window.timeline.drawsLoading)
        #expect(!open.window.paneCurtainShows)
        open.scene.transport.answerOnce(.get, messagesPath, status: 200, body: page)
        await open.scene.settle {
            record()
            return !open.window.paneCurtainShows && open.window.timeline.displayed.contains { $0.id == .item(.event(try! EventId("$m1-older0:fabric.test"))) }
        }
        for _ in 0..<10 {
            await open.scene.time.advance(by: .milliseconds(50))
            record()
        }
        let faults = Self.faults(of: frames, to: "Room 1", allowHistoryUpdates: true)
        await open.close()

        // Assert
        #expect(faults.isEmpty, "\(faults.joined(separator: "\n"))")
    }
}
