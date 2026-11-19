import FabricCore
import FabricRuntime
import FabricSearch
import Testing

/// The history fetch's order and pace (`docs/research/search-coverage.md` 2.2, 2.5): what the person is likeliest to
/// search first, and how fast on each power source.
struct HistoryFetchOrderTests {
    /// Now: 1,000 days after the epoch, in milliseconds.
    static let now = ServerInstant(milliseconds: 1_000 * 86_400_000)

    /// A room covered back `days` days before now, opened `opened` milliseconds after the epoch (nil: never).
    static func room(_ name: String, coveredDaysAgo days: Int64?, opened: Int64? = nil) throws -> HistoryFetchCandidate {
        let searched: SearchedHistory =
            days.map { .back(to: ServerInstant(milliseconds: now.milliseconds - $0 * 86_400_000)) } ?? .nothing
        return HistoryFetchCandidate(room: try RoomId("!\(name):example.org"), searched: searched, opened: opened.map { ServerInstant(milliseconds: $0) })
    }

    /// Every room is covered back 30 days before any goes further: a room already covered 40 days back waits behind one
    /// covered 2 days back, however much more recently it was opened. Fails if use outranked the age band.
    @Test func everyRoomReachesThirtyDaysBeforeAnyGoesFurther() throws {
        // Arrange
        let deep = try Self.room("deep", coveredDaysAgo: 40, opened: 9_000)
        let shallow = try Self.room("shallow", coveredDaysAgo: 2, opened: 1_000)

        // Act
        let next = HistoryFetchOrder.next([deep, shallow], now: Self.now, asked: []) { _ in true }

        // Assert
        #expect(next == shallow.room)
    }

    /// Within a band, the room opened most recently goes first, and a room never opened goes last. Fails if the order
    /// ignored use or put never-opened rooms first.
    @Test func withinABandTheRoomOpenedMostRecentlyGoesFirst() throws {
        // Arrange
        let never = try Self.room("never", coveredDaysAgo: 1)
        let old = try Self.room("old", coveredDaysAgo: 1, opened: 1_000)
        let recent = try Self.room("recent", coveredDaysAgo: 1, opened: 2_000)

        // Act
        let order = Self.drain([never, old, recent])

        // Assert
        #expect(order == [recent.room, old.room, never.room])
    }

    /// Beyond the last band, the room covered least far back goes first, so a huge, much-used room takes turns with the
    /// others instead of running to its start. Fails if use decided there too (the huge room would starve the rest).
    @Test func aHugeRoomDoesNotStarveTheRestBeyondTheLastBand() throws {
        // Arrange
        let huge = try Self.room("huge", coveredDaysAgo: 900, opened: 9_000)
        let quiet = try Self.room("quiet", coveredDaysAgo: 800, opened: nil)

        // Act
        let next = HistoryFetchOrder.next([huge, quiet], now: Self.now, asked: []) { _ in true }

        // Assert
        #expect(next == quiet.room)
    }

    /// A room the person asked for ("Download Older Messages") goes before every band, and a room the fetch may not
    /// page now (backing off) is skipped. Fails if the ask were ignored or a backing-off room chosen.
    @Test func anAskedRoomGoesFirstAndABackingOffRoomIsSkipped() throws {
        // Arrange
        let asked = try Self.room("asked", coveredDaysAgo: 900)
        let fresh = try Self.room("fresh", coveredDaysAgo: 1, opened: 5_000)
        let failing = try Self.room("failing", coveredDaysAgo: 1, opened: 9_000)

        // Act
        let first = HistoryFetchOrder.next([asked, fresh, failing], now: Self.now, asked: [asked.room]) { $0 != failing.room }
        let second = HistoryFetchOrder.next([fresh, failing], now: Self.now, asked: [asked.room]) { $0 != failing.room }

        // Assert
        #expect(first == asked.room)
        #expect(second == fresh.room)
    }

    /// The pace of each power reading: four page starts a second on mains, two on battery or an unknown source, paused in
    /// Low Power Mode and below half a battery. Fails if any of them were confused.
    @Test func theFetchsPaceFollowsPower() {
        // Arrange
        let readings = [
            PowerReading(source: .mains, lowPowerMode: false), PowerReading(source: .battery(.atLeastHalf), lowPowerMode: false),
            PowerReading(source: .battery(.unknown), lowPowerMode: false), PowerReading(source: .battery(.belowHalf), lowPowerMode: false),
            PowerReading(source: .mains, lowPowerMode: true), PowerReading(source: .unknown, lowPowerMode: false),
        ]

        // Act
        let paces = readings.map(HistoryFetchPace.of)

        // Assert
        #expect(paces == [.every(.milliseconds(250)), .every(.milliseconds(500)), .every(.milliseconds(500)), .paused(.lowBattery), .paused(.lowPowerMode), .every(.milliseconds(500))])
    }

    /// The order of every room when each is paged once and then left out.
    static func drain(_ candidates: [HistoryFetchCandidate]) -> [RoomId] {
        var left = candidates
        var order: [RoomId] = []
        while let next = HistoryFetchOrder.next(left, now: now, asked: [], eligible: { _ in true }) {
            order.append(next)
            left.removeAll { $0.room == next }
        }
        return order
    }
}
