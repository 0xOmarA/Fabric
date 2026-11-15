import FabricCore
import FabricE2EE
import FabricProtocol
import Foundation
import Testing

/// The retry pace of the on-demand backup fetch (EI 1.27 "On-demand fetch", `BackupFetchPace`): a fetch that found no
/// key is asked again at 1, 5 and 30 minute steps, at the lease's start, and at once when the backup's keys change,
/// never twice inside a step and never more than 20 sessions a minute across the account.
struct BackupFetchPaceTests {
    /// The lease's start on the continuous clock.
    static let start = ClockReading(sinceOrigin: .seconds(1_000))

    /// A session first seen waiting while the lease runs (its decryption just asked) is asked again exactly one step
    /// later, then after 5 and 30 more minutes, and then not again in the lease. Without the retry nothing is ever due.
    @Test func aSessionTheBackupHeldNoKeyForIsAskedAgainAtEachStep() throws {
        // Arrange
        var pace = BackupFetchPace()
        pace.observe([], mark: nil, at: Self.start)
        let waiting = try Self.waiting(1)
        let missed = Self.start.advanced(by: .seconds(3))
        pace.observe(waiting, mark: nil, at: missed)

        // Act
        let times = Self.asks(of: &pace, waiting: waiting, from: missed, until: missed.advanced(by: .seconds(4 * 3_600)))

        // Assert
        #expect(times == [60, 360, 2_160].map { missed.advanced(by: .seconds($0)) })
    }

    /// A session already waiting when the lease starts (a launch) is asked at the start, then at the same steps.
    @Test func aSessionWaitingAtTheLeasesStartIsAskedAtOnceThenAtEachStep() throws {
        // Arrange
        var pace = BackupFetchPace()
        let waiting = try Self.waiting(1)
        pace.observe(waiting, mark: nil, at: Self.start)

        // Act
        let times = Self.asks(of: &pace, waiting: waiting, from: Self.start, until: Self.start.advanced(by: .seconds(4 * 3_600)))

        // Assert
        #expect(times == [0, 60, 360, 2_160].map { Self.start.advanced(by: .seconds($0)) })
    }

    /// Between two steps nothing is asked, however often the timer looks (every commit makes it look): looking every
    /// second through the first step asks nothing until the step ends, and once.
    @Test func nothingIsAskedTwiceInsideAStep() throws {
        // Arrange
        var pace = BackupFetchPace()
        pace.observe([], mark: nil, at: Self.start)
        let waiting = try Self.waiting(3)
        pace.observe(waiting, mark: nil, at: Self.start)
        var asked: [Int: Int] = [:]

        // Act
        for second in 0...419 {
            let now = Self.start.advanced(by: .seconds(second))
            pace.observe(waiting, mark: nil, at: now)
            asked[second] = pace.take(at: now).count
        }

        // Assert
        #expect(asked.filter { $0.value > 0 } == [60: 3, 360: 3])
    }

    /// 100 sessions waiting at the lease's start: 20 are asked at once, the next 20 when the first ask leaves the
    /// 60-second window and not before, and so on; the timer is told to look when the window frees, and the most urgent
    /// message's session goes first.
    @Test func manySessionsWaitingAreAskedAtMostTwentyAMinute() throws {
        // Arrange
        var pace = BackupFetchPace()
        var waiting = try Self.waiting(99, priority: 4)
        let focused = WaitingFetch(session: try Self.session(500), room: try RoomId("!focused:example.org"), priority: 1)
        waiting.append(focused)
        pace.observe(waiting, mark: nil, at: Self.start)

        // Act
        let first = pace.take(at: Self.start)
        let look = pace.nextLook(at: Self.start)
        let early = pace.take(at: Self.start.advanced(by: .seconds(59)))
        var perMinute: [Int] = []
        for minute in 1...5 {
            perMinute.append(pace.take(at: Self.start.advanced(by: .seconds(60 * minute))).count)
        }

        // Assert
        #expect(first.count == 20)
        #expect(first.first == focused)
        #expect(look == Self.start.advanced(by: .seconds(60)))
        #expect(early.isEmpty)
        #expect(perMinute == [20, 20, 20, 20, 20])
    }

    /// A version read whose etag or count differs from the last one of the same version makes every waiting session due
    /// at once, a session past its last step too; a read that says the same, or names another version, asks nothing.
    @Test func aChangedBackupAsksEveryWaitingSessionAtOnce() throws {
        // Arrange
        let version = try BackupVersion("3")
        let first = BackupKeysMark(version: version, etag: "1", count: 10)
        var pace = BackupFetchPace()
        let waiting = try Self.waiting(2)
        pace.observe(waiting, mark: first, at: Self.start)
        _ = Self.asks(of: &pace, waiting: waiting, mark: first, from: Self.start, until: Self.start.advanced(by: .seconds(3_600)))
        let later = Self.start.advanced(by: .seconds(3_700))

        // Act
        pace.observe(waiting, mark: first, at: later)
        let unchanged = pace.take(at: later)
        pace.observe(waiting, mark: BackupKeysMark(version: version, etag: "2", count: 11), at: later)
        let changed = pace.take(at: later)
        let after = later.advanced(by: .seconds(1))
        pace.observe(waiting, mark: BackupKeysMark(version: try BackupVersion("4"), etag: "9", count: 12), at: after)
        let otherVersion = pace.take(at: after)

        // Assert
        #expect(unchanged.isEmpty)
        #expect(otherVersion.isEmpty)
        #expect(Set(changed.map(\.session)) == Set(waiting.map(\.session)))
    }

    /// A session that stops waiting (decrypted, or its copy refused) leaves the pace and is never asked.
    @Test func aSessionNoLongerWaitingIsNotAsked() throws {
        // Arrange
        var pace = BackupFetchPace()
        pace.observe([], mark: nil, at: Self.start)
        let waiting = try Self.waiting(1)
        pace.observe(waiting, mark: nil, at: Self.start)

        // Act
        pace.observe([], mark: nil, at: Self.start.advanced(by: .seconds(30)))
        let asked = pace.take(at: Self.start.advanced(by: .seconds(60)))

        // Assert
        #expect(asked.isEmpty)
        #expect(pace.nextLook(at: Self.start.advanced(by: .seconds(60))) == nil)
    }

    /// Looks every second from `from` through `until`, observing `waiting` each time, and returns the instants of asks.
    static func asks(
        of pace: inout BackupFetchPace, waiting: [WaitingFetch], mark: BackupKeysMark? = nil, from: ClockReading, until: ClockReading
    ) -> [ClockReading] {
        var times: [ClockReading] = []
        var now = from
        while now <= until {
            pace.observe(waiting, mark: mark, at: now)
            if !pace.take(at: now).isEmpty {
                times.append(now)
            }
            now = now.advanced(by: .seconds(1))
        }
        return times
    }

    /// `count` waiting sessions of one room at `priority`.
    static func waiting(_ count: Int, priority: Int64 = 1) throws -> [WaitingFetch] {
        let room = try RoomId("!room:example.org")
        return try (0..<count).map { WaitingFetch(session: try session($0), room: room, priority: priority) }
    }

    /// A session ID for `index`.
    static func session(_ index: Int) throws -> MegolmSessionId {
        try MegolmSessionId(Data("session \(index)".utf8).base64EncodedString().replacingOccurrences(of: "=", with: ""))
    }
}
