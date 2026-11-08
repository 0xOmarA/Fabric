import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRuntime
import FabricSync
import FabricTestTime
import FabricUI
import Foundation
import Observation
import Synchronization
import Testing

/// The running app's echo clock (DESIGN C40, C45, 3.12.2): it reads the Mac's wall clock at every `now()`, so echo
/// stamps and the transcript's day follow the clock when it moves apart from the process's continuous clock (NTP
/// correction, the user setting the clock), and the day reader names the right day at the system's day change.
@MainActor
struct WallEchoClockTests {
    /// The wall clock moves five minutes while the continuous clock does not: the echo clock reads the new wall time,
    /// and a wait for 2 s past it runs 2 s on the continuous clock.
    @Test func echoClockReadsTheWallClockEachTime() async throws {
        // Arrange
        let wall = SettableWall(ServerInstant(milliseconds: 1_794_139_200_000))
        let continuous = StillInstantClock()
        let clock = WallEchoClock(clock: continuous, wall: wall)

        // Act
        let before = clock.now()
        wall.set(ServerInstant(milliseconds: 1_794_139_500_000))
        let after = clock.now()
        try await clock.sleep(until: ServerInstant(milliseconds: 1_794_139_502_000))

        // Assert
        #expect(before == ServerInstant(milliseconds: 1_794_139_200_000))
        #expect(after == ServerInstant(milliseconds: 1_794_139_500_000))
        #expect(continuous.deadlines == [continuous.start.advanced(by: .seconds(2))])
    }

    /// The Mac's clock passes midnight (November 8, 23:59:30 to November 9, 00:00:30 UTC) while the continuous clock has
    /// counted less (it lags after days of uptime): at the system's day change the day reader names the new day; when the
    /// user sets the clock back, the clock change brings the old day back and tells observers, so the dividers' "Today"
    /// moves with it.
    @Test func dayReaderFollowsTheWallClockAtDayAndClockChanges() throws {
        // Arrange
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
        let wall = SettableWall(ServerInstant(milliseconds: 1_794_182_370_000))
        let center = NotificationCenter()
        let reader = ClockTranscriptDay(clock: WallEchoClock(clock: StillInstantClock(), wall: wall), calendar: calendar, center: center, delivery: .duringPost)
        let evening = reader.today()
        let told = Mutex(false)

        // Act
        wall.set(ServerInstant(milliseconds: 1_794_182_430_000))
        center.post(name: .NSCalendarDayChanged, object: nil)
        let nextDay = withObservationTracking {
            reader.today()
        } onChange: {
            told.withLock { $0 = true }
        }
        wall.set(ServerInstant(milliseconds: 1_794_182_370_000))
        center.post(name: .NSSystemClockDidChange, object: nil)
        let toldAtTheClockChange = told.withLock { $0 }
        let setBack = reader.today()

        // Assert
        #expect(evening == .known(try DayStamp(year: 2026, month: 11, day: 8)))
        #expect(nextDay == .known(try DayStamp(year: 2026, month: 11, day: 9)))
        #expect(toldAtTheClockChange)
        #expect(setBack == .known(try DayStamp(year: 2026, month: 11, day: 8)))
    }
}

/// A wall clock a test sets.
private final class SettableWall: EchoClock {
    /// The instant it reads.
    private let instant: Mutex<ServerInstant>

    /// A clock reading `instant`.
    init(_ instant: ServerInstant) {
        self.instant = Mutex(instant)
    }

    /// Reads `instant` from now on.
    func set(_ instant: ServerInstant) {
        self.instant.withLock { $0 = instant }
    }

    /// The instant.
    func now() -> ServerInstant {
        instant.withLock { $0 }
    }

    /// Never used: the clock under test sleeps on its continuous clock.
    func sleep(until instant: ServerInstant) async throws {
        throw CancellationError()
    }
}

/// A continuous clock that never moves and records the deadlines it was asked to sleep until, returning at once.
private final class StillInstantClock: InstantClock {
    /// The instant it reads: a manual clock's, never the real one.
    let start = ManualTimeSource().timeSource.continuousNow
    /// The deadlines asked for.
    private let asked = Mutex<[ContinuousClock.Instant]>([])

    /// The deadlines asked for, in order.
    var deadlines: [ContinuousClock.Instant] {
        asked.withLock { $0 }
    }

    /// The fixed instant.
    func now() -> ContinuousClock.Instant {
        start
    }

    /// Records `deadline` and returns.
    func sleep(until deadline: ContinuousClock.Instant) async throws {
        asked.withLock { $0.append(deadline) }
    }
}
