import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// UNSTABLE-4: a wait for an account's owner (`OwnerAccess.runtime`) ends when the process quits, instead of at its 10 s
/// bound: a form whose read reached the owner as the quit released the account kept a task alive past the quit's rest
/// on an idle clock. With the clock never moved, a wait begun before the quit returns once the quit comes, and an ask
/// after the quit answers at once; without the fix the first never returns and the runner's stall report ends the test.
@Suite(.serialized, .scratchDirectory)
struct OwnerAccessQuitTests {
    /// Both asks answer nil with no time passing.
    @Test func theQuitEndsAWaitForTheOwner() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(time: time.timeSource)
        let account = try await unit.signIn()
        let coordinator = try OwnershipCoordinator(environment: unit.environment, conditions: ProcessConditions(), crashLoop: .notTracked)
        let access = OwnerAccess(
            account: account.key, coordinator: coordinator, attention: unit.environment.attention, time: time.timeSource, feed: ChangeFeed())
        let waiting = time.activity.root("test.ownerWait") { await access.runtime() == nil }
        await time.settle()
        let startedAt = time.timeSource.continuousNow

        // Act
        await coordinator.yieldAll(.terminating)
        let endedWithTheQuit = await waiting.value
        let askedAfter = await access.runtime()
        let passed = startedAt.duration(to: time.timeSource.continuousNow)

        // Assert
        #expect(endedWithTheQuit)
        #expect(askedAfter == nil)
        #expect(passed == .zero)
    }
}
