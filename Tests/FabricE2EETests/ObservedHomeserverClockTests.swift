import FabricCore
import FabricE2EE
import FabricTestTime
import Synchronization
import Testing

/// EI's homeserver clock (backbone 3.7, E9): the newest `Date` advanced by the time since, and the Mac's clock standing
/// in once the server answered without a readable `Date` and never gave one.
struct ObservedHomeserverClockTests {
    /// The Mac's clock of these tests: a day after the memory homeserver's start, so a stand-in reading is told apart
    /// from a server one.
    static let macStart = MacClock.reference.advanced(by: .seconds(86_400))
    /// A server `Date`.
    static let serverDate = MacClock.reference

    /// Before any answer the time is unknown; an undated answer makes the Mac's clock stand in, moving with the
    /// continuous clock; the first readable `Date` replaces it.
    @Test func macClockStandsInAfterAnUndatedAnswerUntilADateArrives() async {
        // Arrange
        let time = ManualTimeSource(macStart: Self.macStart)
        let clock = ObservedHomeserverClock(time: time.timeSource)
        let before = clock.reading()

        // Act
        clock.observeUndated()
        let standing = clock.reading()
        await time.advance(by: .seconds(5))
        let later = clock.reading()
        clock.observe(Self.serverDate)
        let replaced = clock.reading()

        // Assert
        #expect(before == .unknown)
        #expect(standing == .macStandIn(Self.macStart))
        #expect(later == .macStandIn(Self.macStart.advanced(by: .seconds(5))))
        #expect(clock.now() == .known(Self.serverDate))
        #expect(replaced == .server(Self.serverDate))
    }

    /// An undated answer after a `Date` was seen changes nothing: the server's clock goes on.
    @Test func undatedAnswerAfterADateKeepsTheServersClock() async {
        // Arrange
        let time = ManualTimeSource(macStart: Self.macStart)
        let clock = ObservedHomeserverClock(time: time.timeSource)
        clock.observe(Self.serverDate)

        // Act
        clock.observeUndated()
        await time.advance(by: .seconds(2))

        // Assert
        #expect(clock.reading() == .server(Self.serverDate.advanced(by: .seconds(2))))
    }

    /// The stand-in never goes back when the Mac's clock is set back.
    @Test func standInNeverGoesBack() {
        // Arrange
        let mac = MacReadings(Self.macStart)
        let time = ManualTimeSource()
        let source = TimeSource(continuous: time.continuous, suspending: time.suspending, activity: time.activity, mac: mac.clock)
        let clock = ObservedHomeserverClock(time: source)
        clock.observeUndated()
        let first = clock.reading()

        // Act
        mac.set(Self.macStart.advanced(by: .seconds(-3_600)))
        let afterSetBack = clock.reading()

        // Assert
        #expect(first == .macStandIn(Self.macStart))
        #expect(afterSetBack == .macStandIn(Self.macStart))
    }

    /// Once the Mac's clock stands in, setting it back an hour or forward a day moves nothing: the stand-in goes on with
    /// the continuous clock from where the Mac's clock stood at the first undated answer. (It used to stop while the Mac's
    /// clock was behind, so no token came due for as long as the clock had been set back, and to jump with it forward.)
    @Test func standInMovesWithTheContinuousClockWhateverTheMacsClockIsSetTo() async {
        // Arrange
        let mac = MacReadings(Self.macStart)
        let time = ManualTimeSource()
        let source = TimeSource(continuous: time.continuous, suspending: time.suspending, activity: time.activity, mac: mac.clock)
        let clock = ObservedHomeserverClock(time: source)
        clock.observeUndated()

        // Act
        mac.set(Self.macStart.advanced(by: .seconds(-3_600)))
        await time.advance(by: .seconds(5))
        let afterSetBack = clock.reading()
        mac.set(Self.macStart.advanced(by: .seconds(86_400)))
        await time.advance(by: .seconds(5))
        let afterSetForward = clock.reading()

        // Assert
        #expect(afterSetBack == .macStandIn(Self.macStart.advanced(by: .seconds(5))))
        #expect(afterSetForward == .macStandIn(Self.macStart.advanced(by: .seconds(10))))
    }

    /// A clock made without a Mac clock never stands in.
    @Test func clockWithoutAMacClockStaysUnknown() {
        // Arrange
        let clock = ObservedHomeserverClock(continuous: ManualTimeSource().continuous)

        // Act
        clock.observeUndated()

        // Assert
        #expect(clock.reading() == .unknown)
        #expect(clock.now() == .unknown(.notYetLoaded))
    }
}

/// A Mac clock the test sets by hand.
final class MacReadings: Sendable {
    /// The reading.
    private let reading: Mutex<ServerInstant>

    /// A clock reading `start`.
    init(_ start: ServerInstant) {
        reading = Mutex(start)
    }

    /// Sets the reading.
    func set(_ instant: ServerInstant) {
        reading.withLock { $0 = instant }
    }

    /// The clock.
    var clock: MacClock {
        MacClock { self.reading.withLock { $0 } }
    }
}
