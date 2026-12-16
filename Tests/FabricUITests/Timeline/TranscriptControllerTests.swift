import AppKit
import FabricCore
import FabricJSON
import FabricPresentation
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Foundation
import Observation
import Synchronization
import Testing

@testable import FabricSync

/// The transcript controller's own states (DESIGN C45, C62): the jump pill counts messages that arrive below a list
/// scrolled away from the live end, hides at the live end and with another room, and never counts a page of history
/// loaded forward; day dividers follow the current day.
@MainActor
@Suite(.scratchDirectory)
struct TranscriptControllerTests {
    /// Scrolled to the top of a room, three messages from Alice arriving show the pill with 3; scrolling back to the
    /// live end hides it; scrolled away again, one more arriving shows 1, and opening another room hides it and forgets
    /// the count.
    @Test func jumpPillsFollowTheScrollState() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!pill:example.org")
        let other = try RoomId("!quiet:example.org")
        try await store.join(room, name: "Pill", members: [ListsStore.alice])
        try await store.join(other, name: "Quiet", members: [ListsStore.alice])
        try await TimelineWorkTests.fill(room, with: 120, in: store)
        try await store.sync(TimelineWorkTests.messages(3, in: other))
        let window = TimelineWindow(store: store)
        _ = await window.show(room)
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView

        // Act
        clip.scroll(to: .zero)
        window.layout()
        try await Self.arrive(["$a1", "$a2", "$a3"], in: room, store: store, window: window)
        let whileAway = window.timeline.jumpPillCount
        clip.scroll(to: NSPoint(x: 0, y: max(window.timeline.table.bounds.height - clip.bounds.height, 0)))
        window.layout()
        let atTheLiveEnd = window.timeline.jumpPillCount
        clip.scroll(to: .zero)
        window.layout()
        try await Self.arrive(["$a4"], in: room, store: store, window: window)
        let awayAgain = window.timeline.jumpPillCount
        _ = await window.show(other)
        let inTheOtherRoom = window.timeline.jumpPillCount

        // Assert
        #expect(whileAway == 3)
        #expect(atTheLiveEnd == nil)
        #expect(awayAgain == 1)
        #expect(inTheOtherRoom == nil)
        window.close()
        await store.release()
    }

    /// A window moved back into older history (600 messages: grown to 400 rows at the live end, then moved before
    /// them), scrolled to its middle, that loads forward to the live end appends the newer hundred rows, Alice's among
    /// them, and the pill stays hidden: they are history loaded forward, not messages that arrived.
    @Test func forwardPagesOfHistoryAreNotCountedAsArrivals() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!forward:example.org")
        try await store.join(room, name: "Forward", members: [ListsStore.alice])
        try await TimelineWorkTests.fill(room, with: 600, in: store)
        let window = TimelineWindow(store: store)
        let model = await window.show(room)
        for rows in [200, 300, 400] {
            model.loadOlder()
            await window.run { TimelineWorkTests.messages(in: window.timeline.displayed.map(\.id)) == rows }
        }
        let newest = TimelineRowID.item(.event(try EventId("$w599-forward")))
        model.loadOlder()
        await window.run { !window.timeline.displayed.contains { $0.id == newest } }
        let clip = try #require(window.timeline.view.subviews.compactMap { $0 as? NSScrollView }.first).contentView
        clip.scroll(to: NSPoint(x: 0, y: (window.timeline.table.bounds.height / 2).rounded()))
        window.layout()
        let startedAtTheLiveEnd = model.reachesLiveEnd

        // Act
        model.loadNewer()
        await window.run { window.timeline.displayed.contains { $0.id == newest } }

        // Assert
        #expect(!startedAtTheLiveEnd)
        #expect(model.reachesLiveEnd)
        #expect(window.timeline.jumpPillCount == nil)
        window.close()
        await store.release()
    }

    /// Rows put on the table while the list had almost no room (a thread card opening) get their text once the list,
    /// read from its top and so not pinned to its newest row, grows with no scroll: the growth prepares the newly visible
    /// rows' text, so none shows an empty body.
    @Test func rowsShownBeforeTheListGrewGetTheirTextWhenItGrows() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!grow:example.org")
        try await store.join(room, name: "Grow", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(12, in: room))
        let census = ResourceCensus(activity: .tracked())
        let window = TimelineWindow(store: store, census: census)
        window.window.setContentSize(NSSize(width: TimelineWindow.size.width, height: 1))
        window.layout()
        _ = await window.show(room)
        window.timeline.table.scroll(.zero)
        await census.activity.quiescent()

        // Act
        window.window.setContentSize(TimelineWindow.size)
        window.layout()
        await census.activity.quiescent()

        // Assert
        let textRows = window.rowViews().values.filter { $0.item.map { TimelineRowMetrics.kind(of: $0) == .message } ?? false }
        #expect(textRows.count > 3)
        #expect(textRows.allSatisfy { $0.textView.text != nil })
        window.close()
        await store.release()
    }

    /// A day divider that says "Today" says "Yesterday" once the day reader moves to the next day: the move asks for a
    /// frame by itself, and the frame redraws the divider.
    @Test func dayDividersFollowTheCurrentDay() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!days:example.org")
        try await store.join(room, name: "Days", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(3, in: room))
        let day = SteppedDay(.known(try DayStamp(year: 2023, month: 11, day: 14)))
        let window = TimelineWindow(store: store, today: day)
        let model = await window.show(room)
        await window.run { model.intro?.state != .unknown }
        await window.run { !window.frames.running }
        let before = Self.dividerWords(in: window)

        // Act
        day.current = .known(try DayStamp(year: 2023, month: 11, day: 15))
        let asked = window.frames.running
        window.frames.refresh()
        window.layout()
        let after = Self.dividerWords(in: window)

        // Assert
        #expect(before == ["Today"])
        #expect(asked)
        #expect(after == ["Yesterday"])
        window.close()
        await store.release()
    }

    /// A message on its way, shown a day after the room's last message, draws on the table after that message under its
    /// own day's divider, with nothing under it (DESIGN 3.12.2).
    @Test func echoOfALaterDayShowsUnderItsDivider() async throws {
        // Arrange
        let store = try await ListsStore.make()
        let room = try RoomId("!echo:example.org")
        try await store.join(room, name: "Echo", members: [ListsStore.alice])
        try await store.sync(TimelineWorkTests.messages(3, in: room))
        let echoes = ListsOneEcho(room: room)
        let window = TimelineWindow(store: store)
        let model = window.model(of: room, echoes: echoes, clock: ListsFixedClock(instant: ServerInstant(milliseconds: 1_700_000_100_000 + 86_400_000)))

        // Act
        window.timeline.show(model, history: window.pagination)
        await window.run { window.timeline.displayed.contains { $0.id == .item(.outgoing(echoes.transaction)) } }
        let tail = window.timeline.displayed.suffix(2).map(\.id)
        let echoView = window.rowViews().first { $0.value.item?.id == .item(.outgoing(echoes.transaction)) }?.value

        // Assert
        #expect(window.timeline.table.numberOfRows == window.timeline.displayed.count)
        #expect(tail == [.daySeparator(try DayStamp(year: 2023, month: 11, day: 15), before: .outgoing(echoes.transaction)), .item(.outgoing(echoes.transaction))])
        #expect(echoView != nil)
        #expect(echoView?.drawnLines.contains { $0.style == .status } == false)
        window.close()
        await store.release()
    }

    /// Syncs a message from Alice for each of `ids` into `room` and runs frames until the last is on the table.
    static func arrive(_ ids: [String], in room: RoomId, store: ListsStore, window: TimelineWindow) async throws {
        try await store.sync(
            ids.enumerated().map { index, id in ListsMessage(id, in: room, from: ListsStore.alice, body: "new \(id)", at: 1_700_001_000_000 + Int64(index) * 1_000) })
        let last = try EventId(ids[ids.count - 1])
        await window.run { window.timeline.displayed.contains { $0.id == .item(.event(last)) } }
    }

    /// The words of the day dividers drawn in `window`, top to bottom.
    static func dividerWords(in window: TimelineWindow) -> [String] {
        window.rowViews().sorted { $0.key < $1.key }.compactMap { _, view in
            guard case .daySeparator? = view.item?.content else {
                return nil
            }
            return view.drawnLines.first { $0.style == .separator }?.text
        }
    }
}

/// A day reader the test moves to the next day; observable, as the composition's reader of the system's day is, so a
/// change asks the timeline for a frame.
final class SteppedDay: TranscriptDayReading, Observable {
    /// Observation bookkeeping: a read of `current` registers it, a change tells its observers.
    private let registrar = ObservationRegistrar()
    /// The day it reads, behind a lock, since the timeline may read it from any thread.
    private let day: Mutex<TranscriptToday>

    /// A reader of `day`.
    init(_ day: TranscriptToday) {
        self.day = Mutex(day)
    }

    /// The day it reads; the test sets it to move to another day.
    var current: TranscriptToday {
        get {
            registrar.access(self, keyPath: \.current)
            return day.withLock { $0 }
        }
        set {
            registrar.withMutation(of: self, keyPath: \.current) {
                day.withLock { $0 = newValue }
            }
        }
    }

    /// The day.
    func today() -> TranscriptToday {
        current
    }
}

/// An outgoing repository stand-in holding one queued text message in its room.
struct ListsOneEcho: EchoSource {
    /// The room.
    let room: RoomId
    /// The message's transaction.
    let transaction = try! TransactionId("lists-echo")

    /// The message, in its room only.
    func echoes(in room: RoomId) async throws(StoreFailure) -> [OutgoingItem] {
        guard room == self.room else {
            return []
        }
        let send = SendRoomEventCommand(room: room, transaction: transaction, eventType: try! EventType("m.room.message"), content: ["msgtype": "m.text", "body": "later"])
        return [OutgoingItem(submitted: send, source: .submitted)]
    }
}

/// An echo clock that always reads one instant.
struct ListsFixedClock: EchoClock {
    /// The instant.
    let instant: ServerInstant

    /// The instant.
    nonisolated func now() -> ServerInstant {
        instant
    }

    /// A fixed clock never reaches a later instant: the sleep ends at once.
    func sleep(until instant: ServerInstant) async throws {
        throw CancellationError()
    }
}
