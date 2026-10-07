import FabricCore
import FabricE2EE
import FabricPresentation
import FabricRuntime
import Synchronization
import Testing

@testable import FabricUI

/// A waiter whose waits end when the test releases them, recording how long each was asked to wait.
final class ManualBannerWaiter: BannerWaiting, Sendable {
    /// Opened by the test to end every wait.
    private let gate = Gate()
    /// The durations asked for, in order.
    private let requested = Mutex<[Duration]>([])

    /// The durations asked for so far.
    var waits: [Duration] {
        requested.withLock { $0 }
    }

    /// Records the duration and waits for the test.
    func wait(for duration: Duration) async throws {
        requested.withLock { $0.append(duration) }
        await gate.wait()
    }

    /// Ends every wait.
    func release() async {
        await gate.open()
    }
}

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

    /// Waits until the model has started `count` waits.
    private static func waitUntil(_ waiter: ManualBannerWaiter, started count: Int) async {
        while waiter.waits.count < count {
            await Task.yield()
        }
    }

    /// When several things are wrong, the session outranks the delivery problem.
    @Test func sessionProblemOutranksDeliveryProblem() {
        // Arrange
        let model = HealthBannerModel(waiter: ManualBannerWaiter())

        // Act
        model.update(Self.facts(session: .softLoggedOut, delivery: .degraded(.loginItemNeedsApproval)))

        // Assert
        #expect(model.state == .banner(.session(.softLoggedOut)))
    }

    /// Recovery removes the banner.
    @Test func recoveryRemovesTheBanner() {
        // Arrange
        let model = HealthBannerModel(waiter: ManualBannerWaiter())
        model.update(Self.facts(delivery: .degraded(.syncStalled)))

        // Act
        model.update(Self.facts(delivery: .healthy))

        // Assert
        #expect(model.state == .none)
    }

    /// A path lost for less than the grace period shows nothing until the grace period ends.
    @Test(.timeLimit(.minutes(1))) func offlineBannerAppearsWhenTheGracePeriodEnds() async {
        // Arrange
        let waiter = ManualBannerWaiter()
        let model = HealthBannerModel(waiter: waiter)
        let now = ContinuousClock.now

        // Act
        model.update(Self.facts(connectivity: .offline(since: now - .seconds(1)), now: now))
        let before = model.state
        await Self.waitUntil(waiter, started: 1)
        await waiter.release()
        let after = await awaitState(of: model) { $0 != .none }

        // Assert
        #expect(before == .none)
        #expect(waiter.waits == [.seconds(2)])
        #expect(after == .banner(.offline))
    }

    /// A path lost for longer than the grace period shows the banner at once, with no wait.
    @Test func longOfflineShowsTheBannerAtOnce() {
        // Arrange
        let waiter = ManualBannerWaiter()
        let model = HealthBannerModel(waiter: waiter)
        let now = ContinuousClock.now

        // Act
        model.update(Self.facts(connectivity: .offline(since: now - .seconds(10)), now: now))

        // Assert
        #expect(model.state == .banner(.offline))
        #expect(waiter.waits.isEmpty)
    }

    /// Facts that arrive during the grace period replace the wait: the old wait ending changes nothing.
    @Test(.timeLimit(.minutes(1))) func newerFactsCancelThePendingOfflineSelection() async {
        // Arrange
        let waiter = ManualBannerWaiter()
        let model = HealthBannerModel(waiter: waiter)
        let now = ContinuousClock.now
        model.update(Self.facts(connectivity: .offline(since: now - .seconds(1)), now: now))
        await Self.waitUntil(waiter, started: 1)
        model.update(Self.facts(connectivity: .online, now: now))

        // Act
        await waiter.release()
        while model.discardedResults < 1 {
            await Task.yield()
        }

        // Assert
        #expect(model.state == .none)
    }
}
