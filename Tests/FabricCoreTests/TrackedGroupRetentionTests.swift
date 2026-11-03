import FabricCore
import Testing

/// The retained count of a tracked activity (backbone 3.7, BB CR-W13-14): a non-discarding group holds every child that
/// ended until a `next()` takes it, and the ledger counts exactly those children, so a loop that adds children and never
/// awaits them is a count that grows with each child instead of a heap reading. Every count is read after
/// `quiescent()` or after the root ended: no test reads or waits on real time.
struct TrackedGroupRetentionTests {
    /// Three children that ended while their parent waited elsewhere are retained, three; the parent's three `next()`
    /// calls take them, and the count is back at zero while the parent still holds the group open.
    @Test func endedChildrenOfAKeepingGroupAreRetainedUntilNextTakesThem() async {
        // Arrange
        let activity = Activity.tracked()
        let taking = WakeSignal()
        let closing = WakeSignal()
        let root = activity.root("parent") {
            await withTrackedTaskGroup(in: activity, of: Int.self) { group in
                for index in 0..<3 {
                    group.addTask("child") { index }
                }
                await taking.wait(since: 0)
                for _ in 0..<3 {
                    _ = await group.next()
                }
                await closing.wait(since: 0)
            }
        }
        await activity.quiescent()
        let untaken = activity.snapshot

        // Act
        taking.notify()
        await activity.quiescent()
        let taken = activity.snapshot
        closing.notify()
        await root.value

        // Assert
        #expect(untaken?.retained == 3)
        #expect(untaken?.live == 1)
        #expect(taken?.retained == 0)
        #expect(taken?.parked == ["parent"])
        #expect(activity.snapshot?.retained == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A keeping group's body that returns without taking its two ended children leaves them to the scope's own drain,
    /// which takes both: once the root ended, nothing is retained.
    @Test func aKeepingGroupsScopeEndTakesTheChildrenItsBodyLeft() async {
        // Arrange
        let activity = Activity.tracked()
        let leaving = WakeSignal()
        let root = activity.root("parent") {
            await withTrackedTaskGroup(in: activity, of: Void.self) { group in
                group.addTask("first") {}
                group.addTask("second") {}
                await leaving.wait(since: 0)
            }
        }
        await activity.quiescent()
        let beforeTheEnd = activity.snapshot

        // Act
        leaving.notify()
        await root.value

        // Assert
        #expect(beforeTheEnd?.retained == 2)
        #expect(activity.snapshot?.retained == 0)
        #expect(activity.snapshot?.live == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A discarding group frees every child that ended: with three children ended and the parent parked inside the
    /// scope, the ledger retains none.
    @Test func aDiscardingGroupRetainsNoChildThatEnded() async {
        // Arrange
        let activity = Activity.tracked()
        let leaving = WakeSignal()
        let root = activity.root("parent") {
            await withTrackedDiscardingTaskGroup(in: activity) { group in
                for _ in 0..<3 {
                    group.addTask("child") {}
                }
                await leaving.wait(since: 0)
            }
        }

        // Act
        await activity.quiescent()
        let parked = activity.snapshot
        leaving.notify()
        await root.value

        // Assert
        #expect(parked?.retained == 0)
        #expect(parked?.parked == ["parent"])
        #expect(parked?.live == 1)
        #expect(activity.snapshot?.retained == 0)
    }
}
