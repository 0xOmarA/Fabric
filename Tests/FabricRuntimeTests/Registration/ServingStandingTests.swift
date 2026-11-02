import FabricCore
import FabricNotify
import FabricRuntime
import FabricTestTime
import Synchronization
import Testing

/// AA-T13: `ServingStanding`'s table and plans (agent access 2.3, 2.4, CR-W12-59), the one component both serving
/// processes run: every standing maps to its plan, demand narrows an on-demand episode's scope, an ended demand lingers
/// 120 s of the injected clock, an unreadable standing changes nothing, and a plan is reported only when it changed.
struct ServingStandingTests {
    /// Every row of the plan table, with and without demand.
    @Test func everyStandingMapsToItsPlan() throws {
        // Arrange
        let alice = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let outcomes: [WantedOutcome] = [
            .wanted, .serving(.noAccounts), .serving(.onDemand), .dormant(.notTheRegisteredCopy), .dormant(.userTurnedOff), .dormant(.noAccounts),
        ]

        // Act
        let idle = outcomes.map { ServingStanding.plan(for: $0, owning: []) }
        let demanded = outcomes.map { ServingStanding.plan(for: $0, owning: [alice]) }

        // Assert
        #expect(
            idle == [
                .own(.everyOwnable), .idle(.noAccounts), .idle(.noDemand), .idle(.notTheRegisteredCopy), .stop(.userTurnedOff), .stop(.noAccounts),
            ])
        #expect(
            demanded == [
                .own(.everyOwnable), .idle(.noAccounts), .own(OwnershipPlan(scope: .only([alice]), posting: .silent)), .idle(.notTheRegisteredCopy),
                .stop(.userTurnedOff), .stop(.noAccounts),
            ])
    }

    /// Demand joins and leaves the owned set: a joining account is owned at once, a leaving one stays owned until 120 s
    /// of the clock passed and then leaves, and the episode idles once nothing is owned.
    @Test func endedDemandLingersOneHundredTwentySecondsOfTheClock() async throws {
        // Arrange
        let alice = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let bob = try AccountKey("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        let clock = FabricTestTime.ManualClock()
        let standing = ServingStanding(source: FixedStanding(.read(.serving(.onDemand))), clock: clock)
        let first = await standing.apply(.reread)
        let joined = await standing.apply(.demand([alice, bob]))
        let left = await standing.apply(.demand([alice]))
        await clock.advance(by: .seconds(119))
        let early = await standing.apply(.lingerElapsed)
        let deadline = await standing.releaseDeadline

        // Act
        await clock.advance(by: .seconds(1))
        let released = await standing.apply(.lingerElapsed)
        let ended = await standing.apply(.demand([]))
        await clock.advance(by: .seconds(120))
        let idle = await standing.apply(.lingerElapsed)

        // Assert
        #expect(first == .changed(.idle(.noDemand)))
        #expect(joined == .changed(.own(OwnershipPlan(scope: .only([alice, bob]), posting: .silent))))
        #expect(left == .unchanged)
        #expect(early == .unchanged)
        #expect(deadline == .at(ClockReading(sinceOrigin: .seconds(120))))
        #expect(released == .changed(.own(OwnershipPlan(scope: .only([alice]), posting: .silent))))
        #expect(ended == .unchanged)
        #expect(idle == .changed(.idle(.noDemand)))
        #expect(await standing.releaseDeadline == ReleaseDeadline.none)
    }

    /// A demand that returns within the linger cancels the release; a re-read reporting the same standing reports
    /// nothing; an unreadable read keeps the plan; a switch to delivery on owns every account as usual.
    @Test func unreadableAndUnchangedReadsReportNothing() async throws {
        // Arrange
        let alice = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let clock = FabricTestTime.ManualClock()
        let source = FixedStanding(.read(.serving(.onDemand)))
        let standing = ServingStanding(source: source, clock: clock)
        _ = await standing.apply(.reread)
        _ = await standing.apply(.demand([alice]))
        _ = await standing.apply(.demand([]))
        let back = await standing.apply(.demand([alice]))
        let deadline = await standing.releaseDeadline

        // Act
        let same = await standing.apply(.reread)
        source.answer(.unreadable)
        let unreadable = await standing.apply(.reread)
        source.answer(.read(.wanted))
        let wanted = await standing.apply(.reread)

        // Assert
        #expect(back == .unchanged)
        #expect(deadline == ReleaseDeadline.none)
        #expect(same == .unchanged)
        #expect(unreadable == .unchanged)
        #expect(wanted == .changed(.own(.everyOwnable)))
    }

    /// Before the first readable read there is no plan, whatever demand says.
    @Test func noPlanBeforeTheFirstReadableRead() async throws {
        // Arrange
        let alice = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        let standing = ServingStanding(source: FixedStanding(.unreadable), clock: FabricTestTime.ManualClock())

        // Act
        let demand = await standing.apply(.demand([alice]))
        let reread = await standing.apply(.reread)

        // Assert
        #expect(demand == .unchanged)
        #expect(reread == .unchanged)
    }
}

/// A standing source answering one settable reading.
private final class FixedStanding: AgentStandingSource {
    /// The reading.
    private let reading: Mutex<StandingRead>

    /// A source answering `reading`.
    init(_ reading: StandingRead) {
        self.reading = Mutex(reading)
    }

    /// Answers `reading` from now on.
    func answer(_ next: StandingRead) {
        reading.withLock { $0 = next }
    }

    /// The reading.
    func read() async -> StandingRead {
        reading.withLock { $0 }
    }
}
