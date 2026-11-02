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
    /// AA-T13 over every input of agent access 2.3's table: the stamp (absent, another copy's, this copy's), background
    /// delivery (on, off, unknown), agent access (on, off, unknown) and the account set, read with the launchd stamp and
    /// in the agent host's stampless form (the host is always the registered copy, `AgentStanding.unstamped`). Each row's
    /// standing is the table's; a standing becomes `stop` only when neither preference wants the agent; and with delivery
    /// not on and agent access on, demand for an account gives `own(.only([account]), .silent)`, and no demand idles.
    @Test func servingStandingPlansHold() throws {
        // Arrange
        let own = BundlePath(stored: "/Applications/Fabric.app")
        let stamps: [StampReading] = [
            .absent, .present(RegistrationStamp(build: BuildStamp(bytes: [1]), path: BundlePath(stored: "/Volumes/Copy/Fabric.app"))),
            .present(RegistrationStamp(build: BuildStamp(bytes: [2]), path: own)),
        ]
        let deliveries: [PreferenceReading] = [.known(.on), .known(.off), .unrecognized(9)]
        let accesses: [AgentAccessReading] = [.known(.on), .known(.off), .unrecognized(9)]
        let presences: [AccountPresence] = [.none, .some]
        let alice = try AccountKey("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        var rows: [StandingRow] = []
        for stamp in stamps {
            for delivery in deliveries {
                for access in accesses {
                    for accounts in presences {
                        rows.append(StandingRow(stamp: stamp, delivery: delivery, access: access, accounts: accounts, own: stamp != .absent && stamp != stamps[1]))
                    }
                }
            }
        }

        // Act
        let stamped = rows.map { AgentStanding.evaluate(delivery: $0.delivery, access: $0.access, accounts: $0.accounts, stamp: $0.stamp, own: own) }
        let stampless = rows.map { AgentStanding.unstamped(delivery: $0.delivery, access: $0.access, accounts: $0.accounts) }
        let idlePlans = stamped.map { ServingStanding.plan(for: $0, owning: []) }
        let demandedPlans = stamped.map { ServingStanding.plan(for: $0, owning: [alice]) }

        // Assert
        for (index, row) in rows.enumerated() {
            #expect(stamped[index] == row.expected, "\(row)")
            #expect(stampless[index] == row.expectedStampless, "\(row)")
            let stops: Bool
            if case .stop = idlePlans[index] {
                stops = true
            } else {
                stops = false
            }
            #expect(stops == (row.own && !row.wantsDelivery && !row.servesAccess), "\(row)")
            if row.own, !row.delivers, row.servesAccess, row.accounts == .some {
                #expect(idlePlans[index] == .idle(.noDemand), "\(row)")
                #expect(demandedPlans[index] == .own(OwnershipPlan(scope: .only([alice]), posting: .silent)), "\(row)")
            }
        }
    }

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

/// One input row of agent access 2.3's standing table, with the table's answer.
private struct StandingRow: Sendable, CustomStringConvertible {
    /// The registration stamp.
    let stamp: StampReading
    /// Background delivery.
    let delivery: PreferenceReading
    /// Agent access.
    let access: AgentAccessReading
    /// The account set.
    let accounts: AccountPresence
    /// Whether the stamp names this copy.
    let own: Bool

    /// Whether delivery is on.
    var delivers: Bool { delivery == .known(.on) }
    /// Whether agent access is on.
    var servesAccess: Bool { access == .known(.on) }
    /// Whether background delivery wants the agent: on, with an account to deliver for.
    var wantsDelivery: Bool { delivers && accounts == .some }

    /// The table's standing for this copy's own path, which the stampless host always reads.
    var expectedStampless: WantedOutcome {
        switch (delivers, servesAccess, accounts) {
        case (true, _, .some): .wanted
        case (_, true, .none): .serving(.noAccounts)
        case (false, true, .some): .serving(.onDemand)
        case (false, false, _): .dormant(.userTurnedOff)
        case (true, false, .none): .dormant(.noAccounts)
        }
    }

    /// The table's standing with the stamp.
    var expected: WantedOutcome {
        own ? expectedStampless : .dormant(.notTheRegisteredCopy)
    }

    /// The row, for a failing expectation.
    var description: String {
        "stamp \(stamp), delivery \(delivery), access \(access), accounts \(accounts)"
    }
}
