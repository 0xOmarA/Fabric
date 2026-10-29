import FabricAPI
import FabricCore
@testable import FabricNet
import Testing

/// The progress `follow` reports, which test drivers wait on before they move the clock or send the next
/// observation (the integration suite's interface flips lost epochs when an observation landed after the
/// clock moved, attack R1-P11).
struct NetworkFollowProgressTests {
    /// A debounce is settling until its due instant, due from that instant until its timer fires, and idle
    /// once fired.
    @Test func debounceIsSettlingThenDueThenIdleOnceFired() {
        // Arrange
        var debouncer = EpochDebouncer()
        let start = ClockReading(sinceOrigin: .seconds(10))
        _ = debouncer.observe(.pathSatisfied(PrimaryInterface(name: "en0")), now: start)
        let effects = debouncer.observe(.pathSatisfied(PrimaryInterface(name: "utun9")), now: start)
        guard case .schedule(let token, let due) = effects.action else {
            Issue.record("an interface change scheduled no debounce: \(effects.action)")
            return
        }

        // Act
        let beforeDue = debouncer.debounce(now: due.advanced(by: .milliseconds(-1)))
        let atDue = debouncer.debounce(now: due)
        let fired = debouncer.fire(token: token, now: due)
        let afterFiring = debouncer.debounce(now: due)

        // Assert
        #expect(due == start.advanced(by: .seconds(2)))
        #expect([beforeDue, atDue, afterFiring] == [.settling, .due, .idle])
        #expect(fired == .primaryInterfaceChanged)
    }

    /// Returning to the interface the burst started from voids the pending advance, so nothing is left due.
    @Test func returnToBaselineInterfaceLeavesNothingDue() {
        // Arrange
        var debouncer = EpochDebouncer()
        let start = ClockReading(sinceOrigin: .seconds(10))
        _ = debouncer.observe(.pathSatisfied(PrimaryInterface(name: "en0")), now: start)
        _ = debouncer.observe(.pathSatisfied(PrimaryInterface(name: "utun9")), now: start)

        // Act
        let effects = debouncer.observe(.pathSatisfied(PrimaryInterface(name: "en0")), now: start.advanced(by: .seconds(1)))
        let later = debouncer.debounce(now: start.advanced(by: .seconds(5)))

        // Assert
        #expect(effects.action == .cancelSchedule)
        #expect(later == .idle)
    }

    /// Observations waiting in the stream before `follow` runs are not counted; once the loop applied them,
    /// the count says so and the interface change's debounce is settling.
    @Test func observationsCountOnlyOnceTheFollowLoopAppliedThem() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let network = TrackedStream<NetworkObservation>.makeStream()
        let stream = network.stream
        network.continuation.yield(.pathSatisfied(PrimaryInterface(name: "en0")))
        network.continuation.yield(.pathSatisfied(PrimaryInterface(name: "utun9")))
        let beforeFollow = await fixture.coordinator.networkFollowProgress

        // Act
        let loop = fixture.start("test.follow") { await fixture.coordinator.follow(stream) }
        await fixture.settle()
        let applied = await fixture.coordinator.networkFollowProgress
        network.continuation.finish()
        await loop.value

        // Assert
        #expect(beforeFollow == NetworkFollowProgress(observationsApplied: 0, debounce: .idle))
        #expect(applied == NetworkFollowProgress(observationsApplied: 2, debounce: .settling))
    }

    /// An interface change the coordinator applies only after the clock moved settles from when it was applied:
    /// it is still settling where an advance moved past the instant it was sent at plus 2 s, which is why a
    /// driver must wait for the count before it moves the clock.
    @Test func lateAppliedInterfaceChangeSettlesFromWhenItWasApplied() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()
        let network = TrackedStream<NetworkObservation>.makeStream()
        let stream = network.stream
        network.continuation.yield(.pathSatisfied(PrimaryInterface(name: "en0")))
        network.continuation.yield(.pathSatisfied(PrimaryInterface(name: "utun9")))
        await fixture.advance(by: .milliseconds(2_200))

        // Act
        let loop = fixture.start("test.follow") { await fixture.coordinator.follow(stream) }
        await fixture.settle()
        let applied = await fixture.coordinator.networkFollowProgress
        let epoch = await fixture.coordinator.currentEpoch.value
        network.continuation.finish()
        await loop.value

        // Assert
        #expect(applied == NetworkFollowProgress(observationsApplied: 2, debounce: .settling))
        #expect(epoch == 0)
    }

    /// Nine interface flips, each applied before the clock moves 2.2 s, advance nine epochs: no flip reaches a
    /// debounce that is due but has not fired, so none is taken for a return to the baseline.
    @Test func nineSettledInterfaceFlipsAdvanceNineEpochs() async throws {
        // Arrange
        let fixture = try CoordinatorFixture()

        // Act
        let epochs = await following(fixture) { network -> [Int] in
            await network.observe(.pathSatisfied(PrimaryInterface(name: "en0")))
            var epochs: [Int] = []
            for cycle in 0..<9 {
                await network.observe(.pathSatisfied(PrimaryInterface(name: cycle % 2 == 0 ? "utun9" : "en0")))
                await network.advance(by: .milliseconds(2_200))
                epochs.append(await fixture.coordinator.currentEpoch.value)
            }
            return epochs
        }

        // Assert
        #expect(epochs == Array(1...9))
    }
}
