import FabricCore
import FabricPresentation
import FabricTestTime
import Testing

/// The window's "Opening your account…" line follows the opening wait through the notice hold with one-second numbers: it
/// appears only once the account has waited a full second to be opened, and once shown stays at least a second, so the
/// few milliseconds between a sign-in and this process opening the account never draw it for a frame.
struct OpeningWaitHoldTests {
    /// Whether the line is drawn at each 10 ms step of the first 4 s, for an opening wait that starts at 0 and ends
    /// after `wait`, with the hold read at both edges and asked again at each instant it names, as the window does.
    static func drawn(forAWaitOf wait: Duration) -> [(at: Duration, shown: Bool)] {
        var hold = OpeningWaitHold.openingWait()
        let start = ManualTimeSource().timeSource.continuousNow
        var due = hold.read(true, at: start)
        var waiting = true
        var drawn: [(at: Duration, shown: Bool)] = []
        for step in 0...400 {
            let at = Duration.milliseconds(10 * step)
            let now = start + at
            if waiting && at >= wait {
                waiting = false
                due = hold.read(false, at: now)
            }
            if let wake = due, wake <= now {
                due = hold.decide(at: now)
            }
            drawn.append((at, hold.shown))
        }
        return drawn
    }

    /// A wait of 0.3 s draws nothing at any instant.
    @Test func aWaitOfLessThanASecondDrawsNothing() {
        // Arrange
        let wait = Duration.milliseconds(300)

        // Act
        let drawn = Self.drawn(forAWaitOf: wait)
        let shownAt = drawn.filter { $0.shown }.map { $0.at }

        // Assert
        #expect(shownAt.isEmpty, "\(shownAt)")
    }

    /// A wait of 1.5 s draws the line from 1.0 s, not before, and keeps it until at least 2.0 s; it is gone again by
    /// 3 s.
    @Test func aWaitOfOneAndAHalfSecondsShowsFromOneSecondUntilAtLeastTwo() {
        // Arrange
        let wait = Duration.milliseconds(1_500)

        // Act
        let drawn = Self.drawn(forAWaitOf: wait)
        let shownAt = drawn.filter { $0.shown }.map { $0.at }
        let settle = OpeningWaitHold.openingSettle
        let minimumShown = OpeningWaitHold.openingMinimumShown
        let throughTwo = drawn.filter { $0.at >= .seconds(1) && $0.at <= .seconds(2) }.allSatisfy { $0.shown }
        let outside = drawn.filter { $0.at < .seconds(1) || $0.at >= .seconds(3) }.allSatisfy { !$0.shown }

        // Assert
        #expect(settle == .seconds(1))
        #expect(minimumShown == .seconds(1))
        #expect(shownAt.first == .seconds(1))
        #expect(throughTwo)
        #expect(outside)
    }
}
