import FabricCore
import FabricTestScratch
import FabricTestScratchTesting
import Testing

/// `CrashPause(listedAs:)` (DC 20.3; docs/TESTING.md "Crash injection"; BB CR-W13-130): a reach parked at a listed pause
/// counts as a task parked at that external wait, so a test can wait for the rest of the paused process to settle
/// around it; a pause made with `init()` keeps the parked task busy. Absence is proven as
/// `ActivityExternalSourceTests` proves it: a waiter cancelled as it starts answers `cancelled` when the state does not
/// hold.
@Suite(.scratchDirectory)
struct CrashPauseListingTests {
    /// A reach parked at a pause listed as `test.cut` leaves its activity settled on that wait and on no narrower set:
    /// the snapshot lists the task under `test.cut`, a waiter accepting `test.cut` is reached and one accepting nothing
    /// external is not; once released, the reach returns `.proceed` and the task ends.
    @Test func listedPauseCountsItsParkedTaskAsParkedAtItsExternalWait() async throws {
        // Arrange
        let scope = CrashScope(world: try TestScratch.newFolder(named: "listed"))
        let pause = CrashPause(listedAs: "test.cut")
        scope.arm(CrashScopeRule(name: "core.listed", match: .every, action: .pause(pause)))
        let activity = Activity.tracked()
        let reaching = activity.root("test.reacher") {
            await CrashPoints.withScope(scope) { CrashPoint("core.listed").reach() }
        }
        _ = await pause.arrival()

        // Act
        let parked = activity.snapshot
        let onTheCut = await ActivityExternalSourceTests.probe(activity, ["test.cut"])
        let onNothing = await ActivityExternalSourceTests.probe(activity, [])
        pause.release()
        let outcome = await reaching.value

        // Assert
        #expect(parked?.busy == 0)
        #expect(parked?.external == ["test.cut"])
        #expect(onTheCut == .reached)
        #expect(onNothing == .cancelled)
        #expect(outcome == .proceed)
        #expect(activity.snapshot?.live == 0)
        #expect(activity.snapshot?.imbalances == 0)
    }

    /// A reach parked at a pause made with `init()` keeps its task busy: its activity settles on no set of external
    /// waits until the release, and the snapshot lists the task as running.
    @Test func unlistedPauseKeepsItsParkedTaskBusy() async throws {
        // Arrange
        let scope = CrashScope(world: try TestScratch.newFolder(named: "unlisted"))
        let pause = CrashPause()
        scope.arm(CrashScopeRule(name: "core.unlisted", match: .every, action: .pause(pause)))
        let activity = Activity.tracked()
        let reaching = activity.root("test.reacher") {
            await CrashPoints.withScope(scope) { CrashPoint("core.unlisted").reach() }
        }
        _ = await pause.arrival()

        // Act
        let parked = activity.snapshot
        let onTheCut = await ActivityExternalSourceTests.probe(activity, ["test.cut"])
        pause.release()
        let outcome = await reaching.value

        // Assert
        #expect(parked?.running == ["test.reacher"])
        #expect(onTheCut == .cancelled)
        #expect(outcome == .proceed)
        #expect(activity.snapshot?.live == 0)
    }
}
