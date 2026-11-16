import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import FabricTestTime
import Testing

@testable import FabricUI

/// `HealthBannerModel`: one banner, most severe first, with the offline grace period.
@MainActor
struct HealthBannerModelTests {
    /// Facts of the scenarios.
    private static func facts(
        session: SessionPresentation = .active, delivery: DeliveryHealth = .healthy, connectivity: ConnectivityFact = .online,
        now: ContinuousClock.Instant = .now
    ) -> BannerFacts {
        BannerFacts(session: session, delivery: delivery, connectivity: connectivity, identity: .verified, now: now)
    }

    /// When several things are wrong, the session outranks the delivery problem.
    @Test func sessionProblemOutranksDeliveryProblem() {
        // Arrange
        let model = HealthBannerModel(time: ManualTimeSource().timeSource)

        // Act
        model.update(Self.facts(session: .softLoggedOut(.serverRequested), delivery: .degraded(.loginItemNeedsApproval)))

        // Assert
        #expect(model.state == .banner(.session(.softLoggedOut(.serverRequested))))
    }

    /// Recovery removes the banner.
    @Test func recoveryRemovesTheBanner() {
        // Arrange
        let model = HealthBannerModel(time: ManualTimeSource().timeSource)
        model.update(Self.facts(delivery: .degraded(.syncStalled)))

        // Act
        model.update(Self.facts(delivery: .healthy))

        // Assert
        #expect(model.state == .none)
    }

    /// A path lost for less than the grace period shows nothing until the grace period ends, and the banner exactly
    /// when it ends.
    @Test func offlineBannerAppearsWhenTheGracePeriodEnds() async {
        // Arrange
        let time = ManualTimeSource()
        let model = HealthBannerModel(time: time.timeSource)
        let now = time.timeSource.continuousNow

        // Act
        model.update(Self.facts(connectivity: .offline(since: now - .seconds(1)), now: now))
        await time.clock(of: .continuous).sleepers(atLeast: 1)
        let wait = time.nextDeadline?.after
        await time.advance(by: .seconds(2) - .milliseconds(1))
        let justBefore = model.state
        await time.advance(by: .milliseconds(1))

        // Assert
        #expect(wait == .seconds(2))
        #expect(justBefore == .none)
        #expect(model.state == .banner(.offline))
        #expect(time.sleeperCount == 0)
    }

    /// A path lost for longer than the grace period shows the banner at once, with no wait.
    @Test func longOfflineShowsTheBannerAtOnce() {
        // Arrange
        let time = ManualTimeSource()
        let model = HealthBannerModel(time: time.timeSource)
        let now = time.timeSource.continuousNow

        // Act
        model.update(Self.facts(connectivity: .offline(since: now - .seconds(10)), now: now))

        // Assert
        #expect(model.state == .banner(.offline))
        #expect(model.runningTasks == 0)
    }

    /// Facts that arrive during the grace period cancel the wait at once: nothing sleeps afterwards, and the end of the
    /// old grace period changes nothing.
    @Test func newerFactsCancelThePendingOfflineSelection() async {
        // Arrange
        let time = ManualTimeSource()
        let model = HealthBannerModel(time: time.timeSource)
        let now = time.timeSource.continuousNow
        model.update(Self.facts(connectivity: .offline(since: now - .seconds(1)), now: now))
        await time.clock(of: .continuous).sleepers(atLeast: 1)

        // Act
        model.update(Self.facts(connectivity: .online, now: now))
        await time.settle()
        let sleepingAfterUpdate = time.sleeperCount
        let runningAfterUpdate = model.runningTasks
        await time.advance(by: .seconds(2))

        // Assert
        #expect(sleepingAfterUpdate == 0)
        #expect(runningAfterUpdate == 0)
        #expect(model.state == .none)
        #expect(model.discardedResults == 0)
    }

    /// A grace period whose wakeup comes late, after newer facts arrived, is discarded: the newer facts' selection
    /// stays.
    @Test func lateGraceWakeAfterNewerFactsIsDiscarded() async {
        // Arrange
        let time = ManualTimeSource()
        let model = HealthBannerModel(time: time.timeSource)
        let now = time.timeSource.continuousNow
        model.update(Self.facts(connectivity: .offline(since: now - .seconds(1)), now: now))
        await time.clock(of: .continuous).sleepers(atLeast: 1)
        time.holdWakeups()
        await time.advance(by: .seconds(2))

        // Act
        model.update(Self.facts(connectivity: .online, now: now + .seconds(2)))
        await time.releaseWakeups()

        // Assert
        #expect(model.state == .none)
        #expect(model.discardedResults == 1)
        #expect(model.runningTasks == 0)
    }
}
