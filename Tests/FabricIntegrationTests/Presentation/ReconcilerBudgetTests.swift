import FabricCore
import FabricNotify
import FabricTestDoubles
import FabricTestScratchTesting
import Testing

/// The poster's budgets (PN 1.15; PLAN W8.1 "presenter operation p95 6 ms"): a pass that adds 20 notifications
/// and records them in its one commit stays within 6 ms at p95, and a pass over 500 delivered notifications with
/// nothing to do within 20 ms. Measured with the in-memory recording presenter, so the OS calls are not counted.
///
/// Wall-clock budgets, so they run in the bench suite (`scripts/test.sh bench`, release, alone); the counts behind
/// them (one add per row, one record commit per pass) are asserted in `ReconcilerOrderTests`.
@Suite(.serialized, .scratchDirectory, .scenarioAudit)
struct ReconcilerBudgetTests {
    /// The other member.
    static let bob = try! UserId("@bob:example.org")
    /// A direct room.
    static let room = try! RoomId("!dm:example.org")
    /// Passes measured per budget.
    static let samples = 40

    /// The 95th percentile of `durations`.
    static func p95(_ durations: [Duration]) -> Duration {
        let sorted = durations.sorted()
        return sorted[min(sorted.count - 1, (sorted.count * 95) / 100)]
    }

    /// Each of 40 passes adds the 20 messages decided before it and records them, within 6 ms at p95.
    @Test func reconcilerPassWithTwentyAddsStaysWithinSixMilliseconds() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.reconciler.prepare()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        let clock = ContinuousClock()
        var durations: [Duration] = []
        var added = 0

        // Act
        for round in 0..<Self.samples {
            try await fixture.sync(Self.room, (0..<20).map { .text("$r\(round)m\($0)", from: Self.bob, "message \($0)") })
            let started = clock.now
            let outcome = try await fixture.reconciler.pass()
            durations.append(clock.now - started)
            added += outcome.added.count
        }

        // Assert
        #expect(added == 20 * Self.samples)
        #expect(Self.p95(durations) < .milliseconds(6), "\(Self.p95(durations))")
        await fixture.release()
    }

    /// With 500 notifications delivered, a pass that has nothing to add, remove or record stays within 20 ms at p95.
    @Test func reconcilerPassOverFiveHundredDeliveredStaysWithinTwentyMilliseconds() async throws {
        // Arrange
        let fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        for batch in 0..<10 {
            try await fixture.sync(Self.room, (0..<50).map { .text("$b\(batch)m\($0)", from: Self.bob, "message \($0)") })
        }
        while try await fixture.reconciler.pass().next == .immediately {}
        let clock = ContinuousClock()
        var durations: [Duration] = []
        var touched = 0

        // Act
        for _ in 0..<Self.samples {
            let started = clock.now
            let outcome = try await fixture.reconciler.pass()
            durations.append(clock.now - started)
            touched += outcome.added.count + (outcome.plan?.removals.count ?? 0) + outcome.recorded
        }

        // Assert
        #expect(try fixture.center.state().delivered.count == 500)
        #expect(touched == 0)
        #expect(Self.p95(durations) < .milliseconds(20), "\(Self.p95(durations))")
        await fixture.release()
    }

    /// Twenty new owners, one after another, of a store with 10,000 notifications delivered and none pending each
    /// prepare within 2 ms at p95 (0.08 ms measured): preparing reads the pending rows alone (PN 1.3.5), which a new
    /// owner does before it owns (backbone 9.1 handover). Reading every live row, as a pass does, took 5.6 ms.
    @Test func preparingOverTenThousandDeliveredNotificationsStaysWithinTwoMilliseconds() async throws {
        // Arrange
        var fixture = try await PosterFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.bob])
        for batch in 0..<200 {
            try await fixture.sync(Self.room, (0..<50).map { .text("$p\(batch)m\($0)", from: Self.bob, "message \($0)") })
        }
        while try await fixture.reconciler.pass().next == .immediately {}
        let clock = ContinuousClock()
        var durations: [Duration] = []

        // Act
        for _ in 0..<20 {
            fixture = try await fixture.reopened()
            let started = clock.now
            try await fixture.reconciler.prepare()
            durations.append(clock.now - started)
        }

        // Assert
        #expect(try fixture.center.state().delivered.count == 10_000)
        #expect(Self.p95(durations) < .milliseconds(2), "\(Self.p95(durations))")
        await fixture.release()
    }
}
