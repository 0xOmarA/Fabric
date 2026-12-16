import AppKit
import FabricCore
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTextLayout
import Testing

@testable import FabricUI

/// The timeline's room switches, scroll and caches by the work they cause, never by time (ES 1.8.5, ES-B2, B3, B4,
/// B13; docs/TESTING.md rule 4): reads through a counting reader, Core Text work through the text layout's
/// `LayoutWorkMeter`, row views through the controller's statistics. The milliseconds of the deleted
/// `TimelineBudgetTests` stay release-report figures (`app.roomSwitchWarm`, `app.roomSwitchCold`, `app.scroll10k`).
@MainActor
@Suite(.scratchDirectory)
struct TimelineWorkTests {
    /// `count` text messages in `room`, short and long in turn, numbered from `start`.
    static func messages(_ count: Int, in room: RoomId, from start: Int = 0) -> [ListsMessage] {
        (start..<(start + count)).map { index in
            let body = index % 3 == 0 ? "short \(index)" : "\(String(repeating: "a longer message that wraps over several lines ", count: index % 3 * 2)) \(index)"
            return ListsMessage("$w\(index)-\(room.rawValue.dropFirst().prefix { $0 != ":" })", in: room, from: index % 2 == 0 ? ListsStore.me : ListsStore.alice, body: body,
                at: 1_700_000_100_000 + Int64(index) * 1_000)
        }
    }

    /// The message rows among `rows`.
    static func messages(in rows: [TimelineRowID]) -> Int {
        rows.filter { if case .item(.event) = $0 { true } else { false } }.count
    }

    /// Fills `room` with `count` messages in commits of 500.
    static func fill(_ room: RoomId, with count: Int, in store: ListsStore) async throws {
        for start in stride(from: 0, to: count, by: 500) {
            try await store.sync(messages(min(500, count - start), in: room, from: start))
        }
    }

    /// ES-B2: two rooms shown once each are warm; switching back to the first with every read held shows its rows at the
    /// first refresh, from its warm window and the cached heights and lines, with no read finished and no Core Text work.
    @Test func warmRoomSwitchShowsItsRowsAtTheFirstRefreshWithNoReadAndNoLayout() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = try (0..<2).map { try RoomId("!warm\($0):example.org") }
        for room in rooms {
            try await store.join(room, name: "Warm", members: [ListsStore.alice])
            try await Self.fill(room, with: 40, in: store)
        }
        let reader = GatedReader(store.readers)
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, reader: reader, meter: work)
        let warm = WarmTimelines()
        var firstShown: [[TimelineRowID]] = []
        for room in rooms {
            window.timeline.show(window.model(of: room, warm: warm), history: window.pagination)
            await window.run { !window.timeline.displayed.isEmpty && window.scheduler.state == .paused }
            await window.timeline.tasks.untilRunning(atMost: 0)
            firstShown.append(window.timeline.displayed.map(\.id))
        }
        let before = work.snapshot
        reader.close()

        // Act
        window.timeline.show(window.model(of: rooms[0], warm: warm), history: window.pagination)
        await window.frames.untilRunning()
        window.frames.refresh()
        let shown = window.timeline.displayed.map(\.id)
        let spent = work.snapshot.since(before)
        reader.open()

        // Assert
        #expect(TimelineWorkTests.messages(in: shown) == 40)
        #expect(shown == firstShown[0])
        #expect(shown != firstShown[1])
        #expect(spent.count(of: .typesetting) == 0)
        #expect(spent.count(of: .rowMeasured) == 0)
        #expect(spent.count(of: .rowPrepared) == 0)
        #expect(reader.readsOnMainThread == 0)
        window.close()
        await store.release()
    }

    /// ES-B3: opening a room with empty caches makes two reads before its rows show (its window and its room's
    /// capabilities; the intro starts once the rows are on screen) and lays out only that window, the same work for a room of 120 messages and one of 1,200: each of the window's 100 messages
    /// measured once off the main actor, the first screen's rows typeset once, no row measured on the main actor and no
    /// read on the main thread.
    @Test func coldRoomSwitchMakesTheSameTwoReadsAndLayoutWorkWhateverTheRoomsSize() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let small = try RoomId("!small:example.org")
        let large = try RoomId("!large:example.org")
        try await store.join(small, name: "Small", members: [ListsStore.alice])
        try await store.join(large, name: "Large", members: [ListsStore.alice])
        try await Self.fill(small, with: 120, in: store)
        try await Self.fill(large, with: 1_200, in: store)

        // Act
        let smallRun = await ColdSwitch.open(small, in: store)
        let largeRun = await ColdSwitch.open(large, in: store)

        // Assert
        #expect(smallRun.messages == TimelineRows.page.value)
        #expect(largeRun == smallRun)
        #expect(smallRun.readsBeforeRows == 2)
        #expect(smallRun.measured == smallRun.messages)
        #expect(smallRun.prepared > 0)
        #expect(smallRun.prepared < smallRun.messages)
        #expect(smallRun.typesettings == smallRun.measured + smallRun.prepared)
        #expect(smallRun.measuredOnMainActor == 0)
        #expect(smallRun.readsOnMainThread == 0)
        await store.release()
    }

    /// ES-B4: a window of two pages of a room of 250 messages, scrolled from the live edge to two screens below its top
    /// in 288 pt steps, measures no row again, reads nothing, and typesets each row at most once; no step configures or
    /// typesets more rows than lie within a screen of the viewport, and the window keeps its two pages throughout.
    @Test func scrollingATwoPageWindowMeasuresNothingAgainAndTypesetsEachRowAtMostOnce() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!scroll:example.org")
        try await store.join(room, name: "Scroll", members: [ListsStore.alice])
        try await Self.fill(room, with: 250, in: store)
        let reader = GatedReader(store.readers)
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, reader: reader, meter: work)
        let model = await window.show(room)
        let firstPage = window.timeline.displayed.count
        model.loadOlder()
        await window.run { window.timeline.displayed.count > firstPage && window.scheduler.state == .paused }
        await window.timeline.tasks.untilRunning(atMost: 0)
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        let twoPages = 2 * TimelineRows.page.value
        let before = work.snapshot
        let readsBefore = reader.reads
        var steps: [ScrollStep] = []

        // Act
        var y = max(window.timeline.table.bounds.height - clip.bounds.height, 0)
        while y > clip.bounds.height * 2 {
            y -= 288
            let configured = window.timeline.statistics.rowConfigurations
            let stepStart = work.snapshot
            clip.scroll(to: NSPoint(x: 0, y: y))
            window.layout()
            await window.timeline.tasks.untilRunning(atMost: 0)
            let viewport = clip.documentVisibleRect
            steps.append(
                ScrollStep(
                    configured: window.timeline.statistics.rowConfigurations - configured,
                    prepared: work.snapshot.since(stepStart).count(of: .rowPrepared),
                    nearby: window.timeline.table.rows(in: viewport.insetBy(dx: 0, dy: -viewport.height)).length,
                    held: TimelineWorkTests.messages(in: window.timeline.displayed.map(\.id))))
        }
        let spent = work.snapshot.since(before)

        // Assert
        #expect(steps.count > 20)
        #expect(spent.count(of: .rowMeasured) == 0)
        #expect(spent.count(of: .rowMeasuredOnMainActor) == 0)
        #expect(spent.count(of: .rowPrepared) > 0)
        #expect(spent.count(of: .rowPrepared) <= twoPages)
        #expect(spent.count(of: .typesetting) == spent.count(of: .rowPrepared))
        #expect(steps.allSatisfy { $0.configured <= $0.nearby && $0.prepared <= $0.nearby })
        #expect(steps.allSatisfy { $0.held == twoPages })
        #expect(reader.reads == readsBefore)
        #expect(reader.readsOnMainThread == 0)
        window.close()
        await store.release()
    }

    /// Switch through more rooms than any cache retains. The last frame releases the queries waiting on it.
    /// Only the bounded caches may outlive the transcript, never a model or change-feed subscription (ES-B13).
    @Test func twelveRoomsShownInTurnLeaveEveryCacheAtItsRoomCap() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let rooms = try (0..<12).map { try RoomId("!cap\($0):example.org") }
        let messagesPerRoom = 4
        for room in rooms {
            try await store.join(room, name: "Cap", members: [ListsStore.alice])
            try await store.sync(Self.messages(messagesPerRoom, in: room))
        }
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, meter: work)
        let warm = WarmTimelines()
        let models = NSHashTable<TimelineModel>.weakObjects()
        let subscriptions = store.feed.subscriberCount

        // Act
        for room in rooms {
            let model = window.model(of: room, warm: warm)
            models.add(model)
            window.timeline.show(model, history: window.pagination)
            await window.run { !window.timeline.displayed.isEmpty && window.scheduler.state == .paused }
            await window.timeline.tasks.untilRunning(atMost: 0)
        }
        let visible = Self.messages(in: window.timeline.displayed.map(\.id))
        let spent = work.snapshot
        window.close()
        window.frames.refresh()

        // Assert
        #expect(visible == messagesPerRoom)
        #expect(spent.count(of: .rowMeasured) == rooms.count * messagesPerRoom)
        #expect(spent.count(of: .rowPrepared) == rooms.count * messagesPerRoom)
        #expect(models.allObjects.isEmpty)
        #expect(store.feed.subscriberCount == subscriptions)
        #expect(window.heights.roomCount == HeightCache.rooms)
        #expect(window.heights.entryCount == HeightCache.rooms * messagesPerRoom)
        #expect(window.prepared.roomCount == PreparedTextCache.rooms)
        #expect(window.prepared.bytes > 0)
        #expect(window.prepared.bytes <= PreparedTextCache.byteBudget)
        #expect(warm.roomCount == WarmTimelines.rooms)
        #expect(warm.itemCount <= WarmTimelines.rooms * TimelineRows.maximum.value)
        await store.release()
    }
}

/// What a cold room switch cost: the rows it showed, the reads it made before showing them and its layout work.
struct ColdSwitch: Equatable {
    /// The message rows shown.
    let messages: Int
    /// Reads started before the rows were shown.
    let readsBeforeRows: Int
    /// Rows measured off the main actor.
    let measured: Int
    /// Rows typeset off the main actor.
    let prepared: Int
    /// Core Text typesettings.
    let typesettings: Int
    /// Rows measured on the main actor.
    let measuredOnMainActor: Int
    /// Reads started on the main thread.
    let readsOnMainThread: Int

    /// Opens `room` in a fresh window with empty caches and counts the work until its rows are on the table.
    @MainActor
    static func open(_ room: RoomId, in store: ListsStore) async -> ColdSwitch {
        let reader = GatedReader(store.readers)
        let work = LayoutWorkCounts()
        let window = TimelineWindow(store: store, reader: reader, meter: work)
        window.timeline.show(window.model(of: room), history: window.pagination)
        await window.frames.run { !window.timeline.displayed.isEmpty }
        let run = ColdSwitch(
            messages: TimelineWorkTests.messages(in: window.timeline.displayed.map(\.id)), readsBeforeRows: reader.reads, measured: work.count(of: .rowMeasured),
            prepared: work.count(of: .rowPrepared), typesettings: work.count(of: .typesetting), measuredOnMainActor: work.count(of: .rowMeasuredOnMainActor),
            readsOnMainThread: reader.readsOnMainThread)
        await window.timeline.tasks.untilRunning(atMost: 0)
        window.close()
        return run
    }
}

/// One scroll step's work.
struct ScrollStep {
    /// Row views configured.
    let configured: Int
    /// Rows typeset.
    let prepared: Int
    /// Rows within a screen of the viewport after the step.
    let nearby: Int
    /// Message rows the window held.
    let held: Int
}
