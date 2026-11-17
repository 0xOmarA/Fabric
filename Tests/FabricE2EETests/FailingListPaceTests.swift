import FabricCore
import FabricE2EE
import FabricStore
import Foundation
import Testing

/// When a device list whose server failed is asked for again (`FailingListPace`, the audit's A-2): at once for a list
/// already failing when a lease starts, then after a pause that doubles with each failure from 1 minute up to an hour;
/// a list that answers leaves, and one marked dirty by anything else is not asked twice.
struct FailingListPaceTests {
    /// The first look of the lease.
    static let start = ClockReading(sinceOrigin: .seconds(1_000))
    /// Carol, whose server fails.
    static let carol = try! UserId("@carol:down.example")

    /// Carol's list after `failures` failures.
    static func carol(_ failures: Int64) throws -> FailingList {
        FailingList(nid: try UserNid(7), user: Self.carol, failures: failures)
    }

    /// The pause is 1 minute after one failure, doubling to 32 minutes, then an hour at most.
    @Test func thePauseDoublesFromAMinuteToAnHour() {
        // Arrange
        let failures: [Int64] = [0, 1, 2, 3, 4, 5, 6, 7, 8, 50]

        // Act
        let pauses = failures.map { FailingListPace.pause(after: $0) }

        // Assert
        #expect(pauses == [60, 60, 120, 240, 480, 960, 1_920, 3_600, 3_600, 3_600].map { Duration.seconds($0) })
    }

    /// A list newly failing mid-lease is asked after its pause and not before; failing again after that ask, it waits the
    /// next, longer pause; once it answers it leaves and nothing more is due.
    @Test func aListFailingMidLeaseIsAskedAfterEachGrowingPauseUntilItAnswers() throws {
        // Arrange
        var pace = FailingListPace()
        pace.observe([], at: Self.start)
        let failed = Self.start.advanced(by: .seconds(5))
        pace.observe([try Self.carol(1)], at: failed)

        // Act
        let early = pace.take(at: failed.advanced(by: .seconds(59)))
        let first = pace.take(at: failed.advanced(by: .seconds(60)))
        let again = failed.advanced(by: .seconds(70))
        pace.observe([try Self.carol(2)], at: again)
        let wake = pace.nextLook(at: again)
        let second = pace.take(at: again.advanced(by: .seconds(120)))
        pace.observe([], at: again.advanced(by: .seconds(130)))
        let afterAnswer = (pace.take(at: again.advanced(by: .seconds(10_000))), pace.nextLook(at: again.advanced(by: .seconds(10_000))))

        // Assert
        #expect(early.isEmpty)
        #expect(first == [try Self.carol(1)])
        #expect(wake == again.advanced(by: .seconds(120)))
        #expect(second == [try Self.carol(2)])
        #expect(afterAnswer.0.isEmpty)
        #expect(afterAnswer.1 == nil)
    }

    /// A list already failing when the lease starts is asked at once, whatever its count; an ask out (taken, not seen
    /// failing again with a higher count) is not repeated.
    @Test func aListFailingAtTheLeasesStartIsAskedAtOnceAndOnce() throws {
        // Arrange
        var pace = FailingListPace()
        pace.observe([try Self.carol(9)], at: Self.start)

        // Act
        let atStart = pace.take(at: Self.start)
        pace.observe([try Self.carol(9)], at: Self.start.advanced(by: .seconds(1)))
        let stillOut = (pace.take(at: Self.start.advanced(by: .seconds(7_200))), pace.nextLook(at: Self.start.advanced(by: .seconds(7_200))))

        // Assert
        #expect(atStart == [try Self.carol(9)])
        #expect(stillOut.0.isEmpty)
        #expect(stillOut.1 == nil)
    }
}
