import FabricCore
import FabricRuntime
import FabricSearch
import Testing

/// The history sync's order and pace (owner 2026-11-22; `docs/research/search-coverage.md` 2.5): the recent messages
/// of every conversation first, then older pages newest first, and how fast on each power source.
struct HistoryFetchOrderTests {
    /// Now: 1,000 days after the epoch, in milliseconds.
    static let now = ServerInstant(milliseconds: 1_000 * 86_400_000)

    /// A room covered back `days` days before now, opened `opened` milliseconds after the epoch (nil: never); `fetched`
    /// false means only what sign-in brought is stored ("not downloaded").
    static func room(
        _ name: String, coveredDaysAgo days: Int64?, opened: Int64? = nil, fetched: Bool = true, direct: Bool = false, latest: Int64? = nil
    ) throws -> HistoryFetchCandidate {
        let searched: SearchedHistory =
            days.map { days in
                let instant = ServerInstant(milliseconds: now.milliseconds - days * 86_400_000)
                return fetched ? .back(to: instant) : .notDownloaded(back: instant)
            } ?? .nothing
        return HistoryFetchCandidate(
            room: try RoomId("!\(name):example.org"), searched: searched, opened: opened.map { ServerInstant(milliseconds: $0) }, direct: direct,
            latest: latest.map { ServerInstant(milliseconds: $0) })
    }

    /// Every conversation gets its recent messages before any gets an older page: a room of which only sign-in's messages
    /// are stored goes before one already fetched back only an hour, however much more recently that one was opened.
    /// Fails if the order went by time or use alone (the old age bands paged the opened room first).
    @Test func everyConversationsRecentMessagesComeBeforeAnyOlderPage() throws {
        // Arrange
        let fetched = try Self.room("fetched", coveredDaysAgo: 0, opened: 9_000)
        let fresh = try Self.room("fresh", coveredDaysAgo: 3, fetched: false)

        // Act
        let next = HistoryFetchOrder.next([fetched, fresh], asked: []) { _ in true }

        // Assert
        #expect(next == fresh.room)
    }

    /// Older pages go newest first across conversations: the room whose history reaches back 2 days goes before the one
    /// that reaches back 40, whatever their use, and a huge room fetched far back waits for the rest. Fails if use or a
    /// band outranked time.
    @Test func olderPagesGoNewestFirstAcrossConversations() throws {
        // Arrange
        let deep = try Self.room("deep", coveredDaysAgo: 40, opened: 9_000)
        let shallow = try Self.room("shallow", coveredDaysAgo: 2, opened: 1_000)
        let huge = try Self.room("huge", coveredDaysAgo: 900, opened: 9_500)

        // Act
        let order = Self.drain([huge, deep, shallow])

        // Assert
        #expect(order == [shallow.room, deep.room, huge.room])
    }

    /// Within the recent tier: the room opened most recently first, then direct conversations, then the latest activity,
    /// never-opened rooms after opened ones. Fails if any of these were ignored or swapped.
    @Test func withinTheRecentTierOpenedThenDirectThenActivity() throws {
        // Arrange
        let opened = try Self.room("opened", coveredDaysAgo: 5, opened: 2_000, fetched: false)
        let direct = try Self.room("direct", coveredDaysAgo: 5, fetched: false, direct: true, latest: 10)
        let busy = try Self.room("busy", coveredDaysAgo: 5, fetched: false, latest: 900)
        let quiet = try Self.room("quiet", coveredDaysAgo: 5, fetched: false, latest: 100)

        // Act
        let order = Self.drain([quiet, busy, direct, opened])

        // Assert
        #expect(order == [opened.room, direct.room, busy.room, quiet.room])
    }

    /// A room the person asked for ("Download Older Messages") goes before every band, and a room the fetch may not
    /// page now (backing off) is skipped. Fails if the ask were ignored or a backing-off room chosen.
    @Test func anAskedRoomGoesFirstAndABackingOffRoomIsSkipped() throws {
        // Arrange
        let asked = try Self.room("asked", coveredDaysAgo: 900)
        let fresh = try Self.room("fresh", coveredDaysAgo: 1, opened: 5_000)
        let failing = try Self.room("failing", coveredDaysAgo: 1, opened: 9_000)

        // Act
        let first = HistoryFetchOrder.next([asked, fresh, failing], asked: [asked.room]) { $0 != failing.room }
        let second = HistoryFetchOrder.next([fresh, failing], asked: [asked.room]) { $0 != failing.room }

        // Assert
        #expect(first == asked.room)
        #expect(second == fresh.room)
    }

    /// The pace of each power reading: ten page starts a second on mains, five on battery or an unknown source, paused in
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
        #expect(paces == [.every(.milliseconds(100)), .every(.milliseconds(200)), .every(.milliseconds(200)), .paused(.lowBattery), .paused(.lowPowerMode), .every(.milliseconds(200))])
    }

    /// The order of every room when each is paged once and then left out.
    static func drain(_ candidates: [HistoryFetchCandidate]) -> [RoomId] {
        var left = candidates
        var order: [RoomId] = []
        while let next = HistoryFetchOrder.next(left, asked: [], eligible: { _ in true }) {
            order.append(next)
            left.removeAll { $0.room == next }
        }
        return order
    }
}
