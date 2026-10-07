import AppKit
import FabricCore
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// The timeline's wall-clock and footprint budgets of ES 1.10 measured in process, in release (`scripts/test.sh
/// bench`): ES-B2 warm room switch, ES-B3 cold room switch in a room of 100,000 events, ES-B4 main-thread work while
/// scrolling 10,000 messages, ES-B13 footprint with 1,000 rooms and 100,000 cached events.
///
/// Weaker oracle than the bundled app's scenarios (`app.*`, run by the gui suite, ES-S4): the window is never on
/// screen, so frames are the scheduler's hand-driven refreshes rather than the display link's, and drawing goes to
/// the layer backing store; the work measured is the same code on the main actor.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(30)))
struct TimelineBudgetTests {
    /// The `quantile` of `samples` (nearest rank).
    static func percentile(_ quantile: Double, of samples: [Duration]) -> Duration {
        let sorted = samples.sorted()
        guard !sorted.isEmpty else {
            return .zero
        }
        let rank = Int((Double(sorted.count) * quantile).rounded(.up)) - 1
        return sorted[min(max(rank, 0), sorted.count - 1)]
    }

    /// `count` messages of varied shapes in `room`, numbered from `start`.
    static func messages(_ count: Int, in room: RoomId, from start: Int = 0) -> [ListsMessage] {
        (start..<(start + count)).map { index in
            let content: String =
                switch index % 5 {
                case 0: #"{"msgtype":"m.text","body":"short \#(index)"}"#
                case 1: #"{"msgtype":"m.text","body":"\#(String(repeating: "a longer message that wraps over several lines ", count: 4))\#(index)"}"#
                case 2: #"{"msgtype":"m.text","body":"**bold** \#(index)","format":"org.matrix.custom.html","formatted_body":"<b>bold</b> <i>\#(index)</i> <code>x</code>"}"#
                case 3: #"{"msgtype":"m.notice","body":"notice \#(index) https://example.org"}"#
                default: #"{"msgtype":"m.image","body":"photo \#(index)","url":"mxc://example.org/p\#(index)","info":{"w":4000,"h":3000}}"#
                }
            let sender = index % 3 == 0 ? ListsStore.me : ListsStore.alice
            return ListsMessage("$b\(index)", in: room, from: sender, type: "m.room.message", content: content, at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
    }

    /// Fills `room` with `count` messages in commits of 1,000.
    static func fill(_ room: RoomId, with count: Int, in store: ListsStore) async throws {
        for start in stride(from: 0, to: count, by: 1_000) {
            try await store.sync(messages(min(1_000, count - start), in: room, from: start))
        }
    }

    /// ES-B2 `app.roomSwitchWarm`: switching among five recently shown rooms puts the room's rows on the table at the
    /// first frame, p95 under 16 ms from the switch.
    @Test func warmRoomSwitchShowsTheFirstFrameWithinBudget() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = try (0..<5).map { try RoomId("!warm\($0):example.org") }
        for room in rooms {
            try await store.join(room, name: "Warm", members: [ListsStore.alice])
            try await store.sync(Self.messages(150, in: room).map { ListsMessage($0.id + room.rawValue, in: room, from: $0.sender, type: $0.type, content: $0.content, at: $0.timestamp) })
        }
        let window = TimelineWindow(store: store)
        let warm = WarmTimelines()
        for room in rooms {
            window.timeline.show(window.model(of: room, warm: warm), history: window.pagination)
            await window.run { !window.timeline.displayed.isEmpty && window.scheduler.state == .paused }
        }
        let clock = ContinuousClock()
        var samples: [Duration] = []

        // Act
        for index in 0..<50 {
            let room = rooms[index % rooms.count]
            let start = clock.now
            window.timeline.show(window.model(of: room, warm: warm), history: window.pagination)
            await window.frames.run { !window.timeline.displayed.isEmpty }
            samples.append(clock.now - start)
            await window.run { window.scheduler.state == .paused }
        }

        // Assert
        #expect(Self.percentile(0.95, of: samples) < .milliseconds(16), "\(samples.sorted().suffix(5))")
        window.close()
        await store.release()
    }

    /// ES-B3 `app.roomSwitchCold`: opening a room of 100,000 events with empty caches shows its rows after one read
    /// and the off-main layout of the first screen, p95 under 60 ms.
    @Test func coldRoomSwitchInAHundredThousandEventRoomWithinBudget() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!cold:example.org")
        try await store.join(room, name: "Cold", members: [ListsStore.alice])
        try await Self.fill(room, with: 100_000, in: store)
        let clock = ContinuousClock()
        var samples: [Duration] = []

        // Act
        for _ in 0..<12 {
            let window = TimelineWindow(store: store)
            let start = clock.now
            window.timeline.show(window.model(of: room), history: window.pagination)
            await window.frames.run { !window.timeline.displayed.isEmpty }
            samples.append(clock.now - start)
            window.close()
        }

        // Assert
        #expect(Self.percentile(0.95, of: samples) < .milliseconds(60), "\(samples.sorted().suffix(5))")
        await store.release()
    }

    /// ES-B4 `app.scroll10k`: scrolling the 400-row window of a room of 10,000 mixed messages from the live edge to the
    /// top at 16 pt per frame keeps the main-thread work of each frame (scroll, layout, drawing) at p99 under 4 ms and
    /// never above 16.7 ms.
    @Test func scrollingTenThousandMessagesStaysWithinTheFrameBudget() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!scroll:example.org")
        try await store.join(room, name: "Scroll", members: [ListsStore.alice])
        try await Self.fill(room, with: 10_000, in: store)
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        while model.windowRows != .maximum {
            let rows = window.timeline.displayed.count
            model.loadOlder()
            await window.run { window.timeline.displayed.count > rows && window.scheduler.state == .paused }
        }
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        let clock = ContinuousClock()
        var samples: [Duration] = []

        // Act
        var y = max(window.timeline.table.bounds.height - clip.bounds.height, 0)
        while y > clip.bounds.height * 2 {
            y -= 16
            let start = clock.now
            clip.scroll(to: NSPoint(x: 0, y: y))
            window.timeline.view.layoutSubtreeIfNeeded()
            window.timeline.table.displayIfNeeded()
            samples.append(clock.now - start)
            await Task.yield()
        }

        // Assert
        #expect(samples.count > 500)
        #expect(Self.percentile(0.99, of: samples) < .milliseconds(4), "\(samples.sorted().suffix(5))")
        #expect((samples.max() ?? .zero) < .microseconds(16_700))
        window.close()
        await store.release()
    }

    /// ES-B13 `app.memory`: with 1,000 joined rooms holding 100,000 cached events, the room list and one room open and
    /// idle, the process's physical footprint stays under 200 MB.
    @Test func idleWithAThousandRoomsStaysWithinTheFootprintBudget() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = try (0..<1_000).map { try RoomId("!mem\($0):example.org") }
        try await store.joinAll(rooms.enumerated().map { ListsRoom(room: $1, name: "Room \($0)", members: [ListsStore.alice]) })
        for chunk in stride(from: 0, to: rooms.count, by: 10) {
            try await store.sync(
                rooms[chunk..<(chunk + 10)].flatMap { room in
                    Self.messages(100, in: room).map { ListsMessage($0.id + room.rawValue, in: room, from: $0.sender, type: $0.type, content: $0.content, at: $0.timestamp) }
                })
        }
        let list = RoomListWindow(store: store)
        await list.run { list.shownRooms.count == RoomListModel.pageRows && list.scheduler.state == .paused }
        let window = TimelineWindow(store: store)
        _ = await window.show(rooms[0])
        await window.run { window.scheduler.state == .paused }

        // Act
        let footprint = try ListsFootprint().physicalFootprint()

        // Assert
        #expect(footprint < 200 * 1_024 * 1_024, "\(footprint / 1_048_576) MB")
        window.close()
        list.close()
        await store.release()
    }
}
