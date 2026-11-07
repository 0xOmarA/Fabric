import FabricAPI
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricNet
import FabricStore
import FabricSync
import FabricTestDoubles
import FabricTestServer
import FabricTestTime
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Synchronization
import Testing

/// `RigTime`'s own checks (docs/TESTING.md 2 "Processes"; PN 4.4; BB CR-W13-97, CR-W13-107): the members' clocks and
/// the server's move as one timeline, waking sleepers in one deadline order with every clock at the woken instant; one
/// member's advance settles the whole rig; a member launched later starts at the machine's elapsed time; two simulated
/// hours of an owning member's long polls are exactly one answered poll per 30 s; a rest holds every exchange of each
/// member at the server, and a request held between a member's coordinator and the server fails the rest
/// (CR-W13-168); a request on a member's wire after a settle with no stimulus fails the rig at once; work after a settle
/// is found at the next stimulus, settle or teardown; and every stimulus the rig sees ends the watch.
@Suite(.scratchDirectory)
struct RigTimeTests {
    /// Sleepers of two members and of the server wake earliest deadline first across all three, a tie going to the
    /// server before the members (the other way under `.reverse`), and when each resumes every clock of the rig reads
    /// its deadline; the advance ends with every clock at its end and the self-check clean.
    @Test(arguments: [
        RigOrderCase(order: .registration, journal: ["app+5", "server+10", "agent+10", "agent+25", "app+40"]),
        RigOrderCase(order: .reverse, journal: ["app+5", "agent+10", "server+10", "agent+25", "app+40"]),
    ])
    func sleepersWakeInDeadlineOrderAcrossMembersAndTheServer(_ scenario: RigOrderCase) async throws {
        try await HostRig.with(named: "rig-time-order") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let agent = try await rig.launch(.agent)
            let clocks = RigClocks(server: rig.serverTime, app: app.time, agent: agent.time)
            let journal = RigWakeJournal()
            let plans = [
                RigSleeperPlan(name: "agent+25", source: agent.time, after: .seconds(25)),
                RigSleeperPlan(name: "app+40", source: app.time, after: .seconds(40)),
                RigSleeperPlan(name: "agent+10", source: agent.time, after: .seconds(10)),
                RigSleeperPlan(name: "server+10", source: rig.serverTime, after: .seconds(10)),
                RigSleeperPlan(name: "app+5", source: app.time, after: .seconds(5)),
            ]
            for plan in plans {
                let deadline = ManualClock.Instant(offset: plan.source.continuous.now.offset + plan.after)
                plan.source.activity.root(plan.name) {
                    try? await plan.source.continuous.sleep(until: deadline, tolerance: nil)
                    journal.append(RigWake(name: plan.name, clocks: clocks.elapsed))
                }
            }
            try await rig.time.settle()

            // Act
            try await rig.time.advance(by: .seconds(50), order: scenario.order)

            // Assert
            #expect(journal.wakes.map(\.name) == scenario.journal)
            #expect(journal.wakes.map(\.clocks) == ["5s", "10s", "10s", "25s", "40s"].map { "server=\($0) app=\($0) agent=\($0)" })
            #expect(clocks.elapsed == "server=50s app=50s agent=50s")
            #expect(app.time.suspending.now.offset == agent.time.suspending.now.offset)
            #expect(rig.time.machineElapsed == .seconds(50))
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// An agent owning an account, against a server that answers every endpoint an idle agent calls as a server does
    /// (`IdleServer`), idles for two simulated hours: the server answers exactly 240 long polls empty at their 30 s
    /// timeout, never more than one at a time, and no member deadline fires first (none is answered any other way); no
    /// request of the whole run was withdrawn, the one long poll is the only request parked, and the self-check stays
    /// clean.
    @Test func twoIdleHoursAgainstAnAnsweringServerAreExactlyOneLongPollPerThirtySeconds() async throws {
        try await HostRig.with(named: "rig-time-idle") { rig in
            // Arrange
            IdleServer.answer(rig.server)
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("alice", through: agent)
            _ = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            let before = rig.server.exchanges(matching: .sync).count
            let parkedBefore = rig.server.parked.map(\.request.path)

            // Act
            try await rig.time.advance(by: .seconds(7_200))

            // Assert
            let polls = rig.server.exchanges(matching: .sync).dropFirst(before)
            let timedOut = rig.server.exchanges(matching: .sync).filter { $0.disposition == .answered(status: 200, by: .longPollTimeout) }
            #expect(parkedBefore == ["/_matrix/client/v3/sync"])
            #expect(polls.count == 240)
            #expect(timedOut.count == 240)
            #expect(rig.server.peakInFlight(matching: .sync) == 1)
            #expect(rig.server.exchanges.filter { $0.disposition == .withdrawn }.isEmpty)
            #expect(rig.server.parked.map(\.request.path) == ["/_matrix/client/v3/sync"])
            #expect(rig.wire.counts.unrouted == 0)
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// A settled rig holds every exchange each member has on the wire at the server (CR-W13-168): an owning member's
    /// requests on the wire are exactly the server's parked requests, its long poll among them.
    @Test func aSettledRigHoldsEveryExchangeOfItsMemberAtTheServer() async throws {
        try await HostRig.with(named: "rig-time-matched") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("bob", through: agent)
            _ = try await agent.waitForOwning(account.key)

            // Act
            try await rig.time.settle()
            let exchanges = agent.exchanges
            let parked = rig.server.parked

            // Assert
            #expect(exchanges == RigExchanges(member: "agent-1", onTheWire: parked.count, heldByServer: parked.count))
            #expect(parked.map(\.request.path).contains("/_matrix/client/v3/sync"))
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// A member whose next `/sync` is held by a gate the rig does not track, between its coordinator and the server (a
    /// hop no activity counts), looks settled, since a request on the wire is an outside wait; the rest rule fails the
    /// advance there, naming the member with exactly one exchange on the wire more than the server holds of it
    /// (CR-W13-168). Once the gate sends the request on, the rig settles.
    @Test func aRequestHeldBetweenAMembersCoordinatorAndTheServerFailsTheRigsRest() async throws {
        let gate = UntrackedRequestGate()
        try await HostRig.with(named: "rig-time-hand-off") { rig in
            // Arrange
            let agent = try await rig.launch(.agent, [], through: { gate.transport(over: $0) })
            let account = try await rig.signIn("bob", through: agent)
            _ = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            gate.close(holding: "/_matrix/client/v3/sync")

            // Act
            var refusal: RigFailure?
            do {
                try await rig.time.advance(by: .seconds(30))
            } catch let failure as RigFailure {
                refusal = failure
            }
            let parked = rig.server.parked.count
            let held = gate.heldCount
            let released = gate.open()
            try await rig.time.settle()

            // Assert
            #expect(refusal == .exchangesUnmatched([RigExchanges(member: "agent-1", onTheWire: parked + 1, heldByServer: parked)]))
            #expect(held == 1)
            #expect(released == 1)
            #expect(agent.exchanges.match == .matched)
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// A request that reaches a member's wire after a settle from work no stimulus started (the test's own call, which
    /// it does not declare) is found by the self-check at that instant: the next settle fails with it, and so does the
    /// rig's teardown.
    @Test func aRequestOnAMembersWireAfterASettleWithNoStimulusFailsTheRigAtOnce() async throws {
        let breach = RigSettleViolation(participant: "agent-1", breach: .request("GET \(StrayRequest.path)"))
        await #expect(throws: RigFailure.activityAfterSettle([breach])) {
            try await HostRig.with(named: "rig-time-stray") { rig in
                // Arrange
                let agent = try await rig.launch(.agent)
                let account = try await rig.signIn("bob", through: agent)
                _ = try await agent.waitForOwning(account.key)
                try await rig.time.settle()
                let cleanBefore = rig.time.violations.isEmpty

                // Act
                let stray = try StrayRequest.send(on: rig.wire, as: agent.name)
                let found = rig.time.violations
                var refusal: RigFailure?
                do {
                    try await rig.time.settle()
                } catch let failure as RigFailure {
                    refusal = failure
                }
                stray.withdraw()

                // Assert
                #expect(cleanBefore)
                #expect(found == [breach])
                #expect(refusal == .activityAfterSettle([breach]))
                #expect(stray.completions == ["cancelled"])
            }
        }
    }

    /// The rig's next deadline is the earliest across the server and every member, a tie going to the server; an
    /// advance by exactly that distance wakes both tied sleepers, and the rig's sleeper count falls by exactly two.
    @Test func nextDeadlineIsTheEarliestAcrossTheRigAndATieGoesToTheServer() async throws {
        try await HostRig.with(named: "rig-time-next") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let journal = RigWakeJournal()
            for (name, source) in [("agent", agent.time), ("server", rig.serverTime)] {
                let deadline = ManualClock.Instant(offset: source.continuous.now.offset + .milliseconds(1))
                source.activity.root("rig.next.\(name)") {
                    try? await source.continuous.sleep(until: deadline, tolerance: nil)
                    journal.append(RigWake(name: name, clocks: ""))
                }
            }
            try await rig.time.settle()
            let sleepersBefore = rig.time.sleeperCount
            let serverAt = rig.serverTime.continuous.now.offset + .milliseconds(1)

            // Act
            let next = try #require(rig.time.nextDeadline)
            try await rig.time.advance(by: next.deadline.after)

            // Assert
            #expect(next == RigDeadline(participant: RigTime.serverName, deadline: ManualDeadline(on: .continuous, at: serverAt, after: .milliseconds(1))))
            #expect(journal.wakes.map(\.name) == ["server", "agent"])
            #expect(rig.time.sleeperCount == sleepersBefore - 2)
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// The machine asleep moves the members' continuous clocks and leaves their suspending clocks where they were,
    /// while the server, another machine, runs on: the server's and the app's continuous sleepers wake (the server's
    /// first, at the same instant), the app's suspending one does not. Awake time for the app alone then moves only its clocks: its suspending sleeper wakes
    /// and neither the server's clock nor the agent's moves.
    @Test func machineSleepMovesOnlyTheMembersContinuousClocksAndOneMembersAdvanceMovesOnlyItsOwn() async throws {
        try await HostRig.with(named: "rig-time-sleep") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let agent = try await rig.launch(.agent)
            let journal = RigWakeJournal()
            let starts = RigStarts(server: rig.serverTime, app: app.time, agent: agent.time)
            let plans = [
                RigClockSleeper(name: "app.suspending", clock: app.time.suspending, source: app.time),
                RigClockSleeper(name: "app.continuous", clock: app.time.continuous, source: app.time),
                RigClockSleeper(name: "server.continuous", clock: rig.serverTime.continuous, source: rig.serverTime),
            ]
            for plan in plans {
                let deadline = ManualClock.Instant(offset: plan.clock.now.offset + .seconds(10))
                plan.source.activity.root(plan.name) {
                    try? await plan.clock.sleep(until: deadline, tolerance: nil)
                    journal.append(RigWake(name: plan.name, clocks: starts.moved))
                }
            }
            try await rig.time.settle()

            // Act
            try await rig.time.sleepMachine(for: .seconds(30))
            let asleep = journal.wakes
            try await rig.time.advance(member: app, by: .seconds(10))

            // Assert
            #expect(asleep.map(\.name) == ["server.continuous", "app.continuous"])
            #expect(journal.wakes.map(\.name) == ["server.continuous", "app.continuous", "app.suspending"])
            #expect(journal.wakes.last?.clocks == "server=30s/30s app=40s/10s agent=30s/0s")
            #expect(starts.moved == "server=30s/30s app=40s/10s agent=30s/0s")
            #expect(rig.time.machineElapsed == .seconds(30))
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// A paused member's clocks move with the rig's but its timers do not fire: the running member's sleeper wakes at
    /// its deadline, the paused one's only once it resumes, reading the clock the rig moved on to, as a stopped
    /// process's timer fires once it is continued.
    @Test func aPausedMembersTimerFiresOnlyOnceItResumes() async throws {
        try await HostRig.with(named: "rig-time-pause") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let agent = try await rig.launch(.agent)
            let journal = RigWakeJournal()
            for member in [app, agent] {
                let deadline = ManualClock.Instant(offset: member.time.continuous.now.offset + .seconds(10))
                let start = member.time.continuous.now.offset
                member.time.activity.root("\(member.name).timer") {
                    try? await member.time.continuous.sleep(until: deadline, tolerance: nil)
                    journal.append(RigWake(name: member.name, clocks: "\((member.time.continuous.now.offset - start).components.seconds)s"))
                }
            }
            try await rig.time.settle()
            try agent.pause()

            // Act
            try await rig.time.advance(by: .seconds(25))
            let whilePaused = journal.wakes
            try await agent.resume()
            try await rig.time.settle()

            // Assert
            #expect(whilePaused == [RigWake(name: app.name, clocks: "10s")])
            #expect(journal.wakes == [RigWake(name: app.name, clocks: "10s"), RigWake(name: agent.name, clocks: "25s")])
            #expect(agent.time.continuous.now.offset == app.time.continuous.now.offset)
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// Work after a settle and before any stimulus (a write in a member's crash world, a write under the rig root from
    /// outside every crash scope, a task of a member's activity or of the server's that ran) is found at the next
    /// settle, which fails with it, and so does the teardown.
    @Test(arguments: StrayWork.allCases)
    func strayWorkAfterASettleFailsTheNextSettle(_ work: StrayWork) async throws {
        let expected = work.violation(member: "agent-1")
        await #expect(throws: RigFailure.activityAfterSettle([expected])) {
            try await HostRig.with(named: "rig-time-stray") { rig in
                // Arrange
                let agent = try await rig.launch(.agent)
                try await rig.time.settle()

                // Act
                await work.run(in: rig, member: agent)
                var refusal: RigFailure?
                do {
                    try await rig.time.settle()
                } catch let failure as RigFailure {
                    refusal = failure
                }

                // Assert
                #expect(refusal == .activityAfterSettle([expected]))
                #expect(rig.time.violations == [expected])
            }
        }
    }

    /// Work after the last settle with nothing after it (no stimulus, settle or advance) is found by the rig's teardown
    /// on its own: the body returns with no violation recorded, and `HostRig.with` fails with that work.
    @Test(arguments: StrayWork.allCases)
    func strayWorkAfterTheLastSettleFailsTheTeardown(_ work: StrayWork) async throws {
        let expected = work.violation(member: "agent-1")
        await #expect(throws: RigFailure.activityAfterSettle([expected])) {
            try await HostRig.with(named: "rig-time-teardown") { rig in
                // Arrange
                let agent = try await rig.launch(.agent)
                try await rig.time.settle()

                // Act
                await work.run(in: rig, member: agent)

                // Assert
                #expect(rig.time.violations.isEmpty)
            }
        }
    }

    /// The same work after a stimulus the test declares (`stimulus()`, for a call the rig does not see) is no
    /// violation: the next settle returns and the rig ends clean.
    @Test(arguments: StrayWork.allCases)
    func workAfterADeclaredStimulusIsNoViolation(_ work: StrayWork) async throws {
        try await HostRig.with(named: "rig-time-declared") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            try await rig.time.settle()

            // Act
            rig.time.stimulus()
            await work.run(in: rig, member: agent)
            try await rig.time.settle()

            // Assert
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// Every stimulus the rig sees without a declaration (a launch, a member's control line, its quit, its `SIGTERM`, its
    /// severing, a signal the test injects, and the server's: the test's answer, failure, standing answer or update, a
    /// peer's request) ends the self-check's watch: work after it is no violation, the next settle returns and the rig
    /// ends clean.
    @Test(arguments: RigStimulus.allCases)
    func workAfterAStimulusTheRigSeesIsNoViolation(_ stimulus: RigStimulus) async throws {
        try await HostRig.with(named: "rig-time-seen") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("dana", through: agent)
            _ = try await agent.waitForOwning(account.key)
            try await rig.time.settle()
            let parkedPolls = rig.server.parked.filter { RequestPattern.sync.matches($0.request) }.count

            // Act
            try await stimulus.give(in: rig, to: agent)
            await StrayWork.task.run(in: rig, member: agent)
            try await rig.time.settle()

            // Assert
            #expect(parkedPolls == 1)
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// Work after a settle and before a stimulus the rig sees is found at that stimulus, before it acts: the violation
    /// is recorded once the stimulus was given, with no settle in between, and the rig's teardown fails with it.
    @Test(arguments: RigStimulus.allCases)
    func workBeforeAStimulusIsFoundAtIt(_ stimulus: RigStimulus) async throws {
        let expected = StrayWork.task.violation(member: "agent-1")
        await #expect(throws: RigFailure.activityAfterSettle([expected])) {
            try await HostRig.with(named: "rig-time-before") { rig in
                // Arrange
                let agent = try await rig.launch(.agent)
                let account = try await rig.signIn("erin", through: agent)
                _ = try await agent.waitForOwning(account.key)
                try await rig.time.settle()
                await StrayWork.task.run(in: rig, member: agent)
                let before = rig.time.violations

                // Act
                try await stimulus.give(in: rig, to: agent)

                // Assert
                #expect(before.isEmpty)
                #expect(rig.time.violations == [expected])
            }
        }
    }

    /// A request that reaches a member's wire after a server stimulus (the test's standing answer or update, a peer's
    /// request) follows from the stimulus, so it is no violation, and the rig settles and ends clean.
    @Test(arguments: [RigStimulus.standingAnswer, .serverUpdate, .peerRequest])
    func aRequestOnAMembersWireAfterAServerStimulusIsNoViolation(_ stimulus: RigStimulus) async throws {
        try await HostRig.with(named: "rig-time-after-server") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let account = try await rig.signIn("frank", through: agent)
            _ = try await agent.waitForOwning(account.key)
            try await rig.time.settle()

            // Act
            try await stimulus.give(in: rig, to: agent)
            let stray = try StrayRequest.send(on: rig.wire, as: agent.name)
            stray.withdraw()
            try await rig.time.settle()

            // Assert
            #expect(stray.completions == ["cancelled"])
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// Awake time for one member settles the whole rig after its wake: the member's timer hands work to the other
    /// member and to the server, and both have run when the advance returns, each wake and the advance's end being a
    /// settle of the whole rig.
    @Test func oneMembersAdvanceSettlesTheWorkItsWakeHandsTheRestOfTheRig() async throws {
        try await HostRig.with(named: "rig-time-member") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            let agent = try await rig.launch(.agent)
            let journal = RigWakeJournal()
            let deadline = ManualClock.Instant(offset: app.time.continuous.now.offset + .seconds(10))
            let server = rig.serverTime
            app.time.activity.root("app.timer") {
                try? await app.time.continuous.sleep(until: deadline, tolerance: nil)
                journal.append(RigWake(name: "app", clocks: ""))
                agent.time.activity.root("agent.handed") {
                    journal.append(RigWake(name: "agent", clocks: ""))
                }
                server.activity.root("server.handed") {
                    journal.append(RigWake(name: "server", clocks: ""))
                }
            }
            try await rig.time.settle()
            let settlesBefore = rig.time.settleCount

            // Act
            try await rig.time.advance(member: app, by: .seconds(10))

            // Assert
            #expect(journal.wakes.map(\.name).sorted() == ["agent", "app", "server"])
            #expect(rig.time.settleCount >= settlesBefore + 2)
            #expect(rig.time.violations.isEmpty)
        }
    }

    /// A member launched after the rig's machine ran and slept starts its clocks at the machine's elapsed time
    /// (`--clock-epoch`), its fraction of a second included, so its receipts and those of a member launched at the start
    /// read one machine clock; the first member's epoch is the machine's start.
    @Test func aMemberLaunchedLaterStartsItsClocksAtTheRigMachinesElapsedTime() async throws {
        try await HostRig.with(named: "rig-time-epoch") { rig in
            // Arrange
            let app = try await rig.launch(.app)
            try await rig.time.advance(by: .milliseconds(30_250))
            try await rig.time.sleepMachine(for: .seconds(15))

            // Act
            let agent = try await rig.launch(.agent)

            // Assert
            let appClock = try #require(MachineReading(app))
            let agentClock = try #require(MachineReading(agent))
            #expect(rig.time.machineElapsed == .milliseconds(45_250))
            #expect(appClock.epochNanoseconds == 0)
            #expect(agentClock.epochNanoseconds == 45_250_000_000)
            #expect(appClock.machineNanoseconds == agentClock.machineNanoseconds)
        }
    }

    /// A member severed while paused still holds the wakeups its clocks became due for; brought to its end, it gets
    /// them, so its timer's task resumes and ends and its run returns with no task left.
    @Test func aMemberSeveredWhilePausedGetsItsHeldWakeupsAsItIsBroughtToItsEnd() async throws {
        try await HostRig.with(named: "rig-time-severed") { rig in
            // Arrange
            let agent = try await rig.launch(.agent)
            let journal = RigWakeJournal()
            let deadline = ManualClock.Instant(offset: agent.time.continuous.now.offset + .seconds(10))
            agent.time.activity.root("agent.timer") {
                try? await agent.time.continuous.sleep(until: deadline, tolerance: nil)
                journal.append(RigWake(name: "agent", clocks: ""))
            }
            try await rig.time.settle()
            try agent.pause()
            try await rig.time.advance(by: .seconds(25))
            let whilePaused = journal.wakes

            // Act
            try await agent.abandon()

            // Assert
            #expect(whilePaused.isEmpty)
            #expect(journal.wakes.map(\.name) == ["agent"])
            #expect(agent.hasRunEnded)
            #expect(agent.time.sleeperCount == 0)
            #expect(agent.time.activity.snapshot?.live == 0)
        }
    }
}

/// A stimulus a test gives a rig that the rig sees without a declaration.
enum RigStimulus: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// The app launched while the member owns its account, so the member yields it to the app.
    case launch
    /// A control line to the member (`status`).
    case controlLine
    /// The member asked to quit, given until its run ended.
    case quit
    /// The rig's `SIGTERM` to the member, given until its run ended.
    case signalTerminate
    /// The member severed, as a process that died: its tasks run on in its dead world.
    case sever
    /// A signal the test injects to the member (`accountsChanged`).
    case injectedSignal
    /// The test answers the member's parked long poll empty.
    case testAnswer
    /// The test fails the member's parked long poll (`connectionLost`).
    case testFail
    /// The test gives the server a standing answer (for an endpoint no request names).
    case standingAnswer
    /// The test runs an update of the server's parked requests.
    case serverUpdate
    /// A peer's request: an in-process peer's sync.
    case peerRequest

    /// Gives it in `rig` to `member`.
    func give(in rig: HostRig, to member: RigHost) async throws {
        switch self {
        case .launch:
            _ = try await rig.launch(.app)
        case .controlLine:
            try await member.command("status")
        case .quit:
            try await member.quit()
        case .signalTerminate:
            member.signalTerminate()
            _ = await member.runEnd()
        case .sever:
            member.sever()
        case .injectedSignal:
            rig.signals.inject(.accountsChanged, to: member.identity.pid)
        case .testAnswer:
            guard let since = rig.server.parked.first(where: { RequestPattern.sync.matches($0.request) })?.request.queryValue("since") else {
                throw RigStimulusFailure.noLongPollParked
            }
            rig.server.answer(.sync, with: .ok(["next_batch": .string(since)]))
        case .testFail:
            rig.server.fail(.sync, with: .connectionLost)
        case .standingAnswer:
            rig.server.answerAlways(RequestPattern(.get, "/_matrix/client/v3/rig-time/unused"), with: .response(.ok([:])))
        case .serverUpdate:
            rig.server.update { _ in }
        case .peerRequest:
            let peer = try InProcessPeer(connection: rig.server, account: try rig.model.registerUser("peer"))
            _ = try await peer.sync()
        }
    }

    /// The case, as the test list shows it.
    var testDescription: String {
        rawValue
    }
}

/// Why a `RigStimulus` could not be given.
enum RigStimulusFailure: Error, Equatable {
    /// The test's answer needs the member's long poll parked at the server, and none is.
    case noLongPollParked
}

/// A member's machine clock as its receipts read it: the epoch it was launched with and the epoch plus its continuous
/// clock's offset.
private struct MachineReading: Sendable {
    /// `--clock-epoch`, in nanoseconds since boot.
    let epochNanoseconds: Int64
    /// The machine clock now, in nanoseconds since boot.
    let machineNanoseconds: Int64

    /// The reading of `member`; absent for a member on the system clocks.
    init?(_ member: RigHost) {
        guard case .manual(let time, let epoch) = member.member.environment.time else {
            return nil
        }
        let offset = time.continuous.now.offset.components
        epochNanoseconds = epoch.nanosecondsSinceBoot
        machineNanoseconds = epoch.nanosecondsSinceBoot + offset.seconds * 1_000_000_000 + offset.attoseconds / 1_000_000_000
    }
}

/// One wake order and the sleepers' names in the order they woke.
struct RigOrderCase: Sendable, CustomTestStringConvertible {
    /// The order of same-deadline sleepers.
    let order: WakeOrder
    /// The sleepers' names in wake order.
    let journal: [String]

    /// The order, as the test list shows it.
    var testDescription: String {
        "\(order)"
    }
}

/// Work done with no stimulus, standing for what a wait the rig does not track sets off.
enum StrayWork: String, Sendable, CaseIterable, CustomTestStringConvertible {
    /// A write in the member's crash world (every commit passes a store boundary): a boundary no production path reaches.
    case write
    /// A write to a file under the rig root from a task outside every crash scope, which the member's world, live and
    /// owning that file, records as a fault.
    case outOfScopeWrite
    /// A tracked task of the member's activity that runs and ends.
    case task
    /// A tracked task of the server's activity that runs and ends.
    case serverTask

    /// What the self-check finds, `member` being the member's name.
    func violation(member: String) -> RigSettleViolation {
        switch self {
        case .write: RigSettleViolation(participant: member, breach: .crashPoints(["rig.strayWrite#1"]))
        case .outOfScopeWrite: RigSettleViolation(participant: member, breach: .outOfScopeWrites(1))
        case .task: RigSettleViolation(participant: member, breach: .tasksRan([]))
        case .serverTask: RigSettleViolation(participant: RigTime.serverName, breach: .tasksRan([]))
        }
    }

    /// Does it in `rig`, `member` being the member it concerns, and returns once it is done.
    func run(in rig: HostRig, member: RigHost) async {
        switch self {
        case .write:
            let file = rig.root.appending(path: "stray.sqlite")
            await CrashPoints.withScope(member.scope) {
                _ = CrashPoint("rig.strayWrite", writing: file).reach()
            }
        case .outOfScopeWrite:
            _ = CrashPoint("rig.strayUnscopedWrite", writing: rig.root.appending(path: "stray-unscoped.sqlite")).reach()
        case .task:
            member.time.activity.root("rig.stray") {}
            await member.time.activity.quiescent()
        case .serverTask:
            rig.serverTime.activity.root("rig.stray.server") {}
            await rig.serverTime.activity.quiescent()
        }
    }

    /// The case, as the test list shows it.
    var testDescription: String {
        rawValue
    }
}

/// A sleeper on one clock of a source.
private struct RigClockSleeper: Sendable {
    /// Its task's label.
    let name: String
    /// The clock it sleeps on.
    let clock: ManualClock
    /// The source whose activity counts it.
    let source: ManualTimeSource
}

/// Both clocks of the server and of two members, read as the time each moved since the test began.
private struct RigStarts: Sendable {
    /// The sources, server first.
    let sources: [ManualTimeSource]
    /// Where each clock started: continuous, suspending.
    let starts: [Duration]

    /// The three sources, read from where they are now.
    init(server: ManualTimeSource, app: ManualTimeSource, agent: ManualTimeSource) {
        sources = [server, app, agent]
        starts = sources.flatMap { [$0.continuous.now.offset, $0.suspending.now.offset] }
    }

    /// `server=30s/30s app=40s/10s agent=30s/0s`: how far each clock moved, continuous then suspending.
    var moved: String {
        let names = ["server", "app", "agent"]
        return sources.enumerated().map { index, source in
            let continuous = (source.continuous.now.offset - starts[2 * index]).components.seconds
            let suspending = (source.suspending.now.offset - starts[2 * index + 1]).components.seconds
            return "\(names[index])=\(continuous)s/\(suspending)s"
        }.joined(separator: " ")
    }
}

/// One fixture sleeper's wake: its name and every clock's reading then.
private struct RigWake: Sendable, Equatable {
    /// The sleeper's name.
    let name: String
    /// `server=5s app=5s agent=5s`.
    let clocks: String
}

/// The wakes of a test's fixture sleepers, in the order they happened.
private final class RigWakeJournal: Sendable {
    /// The wakes.
    private let state = Mutex([RigWake]())

    /// An empty journal.
    init() {}

    /// Records `wake`.
    func append(_ wake: RigWake) {
        state.withLock { $0.append(wake) }
    }

    /// The wakes so far.
    var wakes: [RigWake] {
        state.withLock { $0 }
    }
}

/// A fixture sleeper: its name, the clocks it sleeps on and how far from now.
private struct RigSleeperPlan: Sendable {
    /// Its task's label.
    let name: String
    /// The source whose continuous clock it sleeps on.
    let source: ManualTimeSource
    /// How far from that clock's position it wakes.
    let after: Duration
}

/// The continuous clocks of the server and of two members, read as the time each moved since the test began.
private struct RigClocks: Sendable {
    /// The server's clocks.
    let server: ManualTimeSource
    /// The app member's clocks.
    let app: ManualTimeSource
    /// The agent member's clocks.
    let agent: ManualTimeSource
    /// Where each started.
    let starts: [Duration]

    /// The three sources, read from where they are now.
    init(server: ManualTimeSource, app: ManualTimeSource, agent: ManualTimeSource) {
        self.server = server
        self.app = app
        self.agent = agent
        starts = [server, app, agent].map(\.continuous.now.offset)
    }

    /// `server=5s app=5s agent=5s`: how far each moved.
    var elapsed: String {
        let moved = zip([server, app, agent], starts).map { "\(($0.continuous.now.offset - $1).components.seconds)s" }
        return "server=\(moved[0]) app=\(moved[1]) agent=\(moved[2])"
    }
}

/// A request the test puts on a member's wire itself, outside the member's coordinator: work no stimulus started, as
/// the rig's self-check sees it (the request is checked and counted as the member's). It parks at the server, which
/// has no route for its path, until `withdraw()`; its own in-process wire is not the member's, so the rest rule does not
/// count it.
private final class StrayRequest: Sendable {
    /// The path the server has no route for.
    static let path = "/_matrix/client/v3/rig-time/stray"

    /// What became of it.
    private let observer: StrayObserver
    /// Withdraws it from the server.
    private let handle: any TransportHandle

    /// A request sent with `handle`, reporting to `observer`.
    private init(observer: StrayObserver, handle: any TransportHandle) {
        self.observer = observer
        self.handle = handle
    }

    /// Sends a `GET` of `path` on `wire` as `member`'s.
    static func send(on wire: RigWire, as member: String) throws -> StrayRequest {
        let url = try #require(URL(string: "\(HostRig.homeserver)\(path)"))
        let request = TransportRequest(
            method: .get, url: url, headers: [], authorization: .none, body: .none, session: .api, backstop: .none, destination: .memory)
        let observer = StrayObserver()
        let handle = wire.start(request, observer: observer, from: member, through: MemoryTransport(servers: wire.servers))
        return StrayRequest(observer: observer, handle: handle)
    }

    /// Withdraws it from the server, which ends it cancelled.
    func withdraw() {
        handle.cancel()
    }

    /// How it ended so far: `cancelled`, `response` or `failed`.
    var completions: [String] {
        observer.completions
    }
}

/// Records how a `StrayRequest` ended.
private final class StrayObserver: TransportObserver {
    /// The ends, in order (one at most).
    private let ends = Mutex<[String]>([])

    /// Nothing ended yet.
    init() {}

    /// The ends so far.
    var completions: [String] {
        ends.withLock { $0 }
    }

    /// Nothing to record.
    func transportReceivedHead() {}

    /// Nothing to record.
    func transportReceived(byteCount: Int) {}

    /// Nothing to record.
    func transportSent(totalBytes: Int64) {}

    /// Records the end by its kind.
    func transportFinished(_ completion: TransportCompletion) {
        let name: String =
            switch completion {
            case .response: "response"
            case .failed: "failed"
            case .cancelled: "cancelled"
            }
        ends.withLock { $0.append(name) }
    }
}

/// A gate between one member and the rig's wire that no activity tracks: while closed it holds the member's requests,
/// and `open()` sends them on from the caller, standing for a hop (a callback, a detached task) that hands a request
/// over later without the member's activity counting it.
private final class UntrackedRequestGate: Sendable {
    /// Which requests it holds, and what it holds.
    private let state = Mutex(GateState())

    /// An open gate.
    init() {}

    /// The member's transport through the gate, over its wire to the rig.
    func transport(over wire: RigMemberWire) -> any HTTPTransport {
        GatedTransport(gate: self, wire: wire)
    }

    /// Holds every later request for `path` until `open()`; others pass.
    func close(holding path: String) {
        state.withLock { $0.holding = path }
    }

    /// The requests held now.
    var heldCount: Int {
        state.withLock { $0.held.count }
    }

    /// Opens the gate and sends every held request on to the rig's wire from the calling task; returns how many.
    func open() -> Int {
        let held = state.withLock { state -> [HeldRequest] in
            state.holding = nil
            defer { state.held = [] }
            return state.held
        }
        for request in held {
            request.handle.started(request.wire.start(request.request, observer: request.observer))
        }
        return held.count
    }

    /// Hands `request` to `wire` now, or holds it when the gate holds its path.
    fileprivate func start(_ request: TransportRequest, observer: any TransportObserver, wire: RigMemberWire) -> any TransportHandle {
        let handle = GatedHandle()
        let holding = state.withLock { state -> Bool in
            guard let path = state.holding, request.url.path(percentEncoded: true) == path else {
                return false
            }
            state.held.append(HeldRequest(request: request, observer: observer, wire: wire, handle: handle))
            return true
        }
        if !holding {
            handle.started(wire.start(request, observer: observer))
        }
        return handle
    }
}

/// What a gate holds.
private struct GateState {
    /// The path of the requests it holds; absent while it is open.
    var holding: String?
    /// The requests held, oldest first.
    var held: [HeldRequest] = []
}

/// A request a gate holds, with where it goes on to.
private struct HeldRequest: Sendable {
    /// The request.
    let request: TransportRequest
    /// Its observer.
    let observer: any TransportObserver
    /// The member's wire to the rig.
    let wire: RigMemberWire
    /// The handle its sender holds.
    let handle: GatedHandle
}

/// A member's transport through an `UntrackedRequestGate`.
private struct GatedTransport: HTTPTransport {
    /// The gate.
    let gate: UntrackedRequestGate
    /// The member's wire to the rig.
    let wire: RigMemberWire

    /// Hands `request` to the gate.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle {
        gate.start(request, observer: observer, wire: wire)
    }

    /// Nothing is pooled.
    func flushConnections() async {}
}

/// The handle of a gated request: cancels the wire's handle once the request went on, or cancels it on its way.
private final class GatedHandle: TransportHandle {
    /// The wire's handle, once the request went on, and whether its sender cancelled first.
    private let state = Mutex(GatedHandleState())

    /// A handle of a request not yet sent on.
    init() {}

    /// The request went on with `handle`; a cancellation that came first cancels it now.
    func started(_ handle: any TransportHandle) {
        let cancelled = state.withLock { state -> Bool in
            state.inner = handle
            return state.cancelled
        }
        if cancelled {
            handle.cancel()
        }
    }

    /// Cancels the request on the wire, or once it goes on.
    func cancel() {
        let inner = state.withLock { state -> (any TransportHandle)? in
            state.cancelled = true
            return state.inner
        }
        inner?.cancel()
    }
}

/// A gated handle's state.
private struct GatedHandleState {
    /// The wire's handle, once the request went on.
    var inner: (any TransportHandle)?
    /// Whether the sender cancelled.
    var cancelled = false
}
