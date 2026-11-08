@testable import FabricCallMedia
import FabricCore
import Testing

/// The deadlines of the call media tick loops: an on-time tick keeps the plain next point, and a late one skips every
/// point it missed for the first point of the grid after the clock's reading.
@Suite struct TickGridTests {
    /// The 2 s grid of the quality sampler.
    private static let grid = TickGrid(interval: .seconds(2))

    /// A reading `seconds` after the clock's origin.
    private static func reading(_ seconds: Duration) -> ClockReading {
        ClockReading(sinceOrigin: seconds)
    }

    /// A tick made on time, or late by less than the interval, is followed by the next point of the grid.
    @Test func tickLateByLessThanTheIntervalKeepsTheNextPoint() {
        // Arrange
        let due = Self.reading(.seconds(4))

        // Act
        let onTime = Self.grid.deadline(after: due, now: due)
        let slightlyLate = Self.grid.deadline(after: due, now: Self.reading(.milliseconds(5_999)))

        // Assert
        #expect(onTime == Self.reading(.seconds(6)))
        #expect(slightlyLate == Self.reading(.seconds(6)))
    }

    /// A tick made an hour late (a machine sleep) is followed by the first grid point after the clock's reading, not by
    /// the 1,800 points it missed.
    @Test func tickAnHourLateSkipsToTheFirstPointAfterNow() {
        // Arrange
        let due = Self.reading(.seconds(2))
        let now = Self.reading(.seconds(3_603))

        // Act
        let next = Self.grid.deadline(after: due, now: now)

        // Assert
        #expect(next == Self.reading(.seconds(3_604)))
    }

    /// A clock that reads exactly a grid point the late tick missed has already passed that point: the next deadline is
    /// the one after it, so the late tick is not followed by a second one at once.
    @Test func tickLateOntoAGridPointWaitsForTheFollowingPoint() {
        // Arrange
        let due = Self.reading(.seconds(2))
        let now = Self.reading(.seconds(10))

        // Act
        let next = Self.grid.deadline(after: due, now: now)

        // Assert
        #expect(next == Self.reading(.seconds(12)))
    }
}
