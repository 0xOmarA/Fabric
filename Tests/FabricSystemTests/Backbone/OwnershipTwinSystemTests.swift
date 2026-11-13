import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Ownership between the roles, each scenario run twice and compared (backbone 3.3, 3.4, 3.5; BB-A2; PN 1.3.3, PN-S34;
/// C11): once on `HostRig`, with the roles as members of the test process, and once on `ProcessRig`, with the roles as
/// `FabricHost` processes against tuwunel (`TwinRig`). Each case asserts the scenario's guarantees on both runs and that
/// both observed the same, so it is the proof that the in-process rig's stand-ins behave as the operating system does:
///
/// | Case | Stand-ins it proves (`HostRig` / real) |
/// |---|---|
/// | `stoppedOwnerKeepsItsAccountAndIsNeverSignalledInProcessAsInProcesses` | `RigHost.pause()`, `resume()` / `SIGSTOP`, `SIGCONT`; `RigHolderProbe` / the process table (a stopped holder); signals held for a stopped host; stand-in pids / real pids in the lease's holder record |
/// | `messageWhileTheOwnerIsStoppedIsAppliedOnlyOnceItIsContinuedInProcessAsInProcesses` | `RigHost.pause()` / `SIGSTOP` with news for the stopped owner: the server answers its long poll, and neither a stopped process nor a paused member (its clocks' wakeups held) applies the answer before it is continued |
/// | `ignoredYieldsEndAtTheEscalationInProcessAsInProcesses` | `RigHolderProbe` / the process table (a running headless holder); `RigHost.signalTerminate()` / `SIGTERM` and the agent's exit |
/// | `quitAndYieldCycleMovesTheAccountInProcessAsInProcesses` | `RigHost.quit()` / the end of standard input; the yield request over `RigSignalBus` / the relayed signal; the standby on `app.lock` |
///
/// Every case also runs on `MemoryHomeserver`'s model against tuwunel. The lock files are not stood in for: both rigs
/// take `app.lock`, `agent.lock` and `owner.lock` through the production `RoleLock` and `FileLeaseAcquirer` on the same
/// files of one root, and `flock` locks belong to the open file, so two members of one process exclude each other as two
/// processes do (`HostRigTests.secondMemberOfARoleIsRefusedItsRoleLockUntilTheFirstQuits` in process,
/// `LifecycleSystemTests.secondAppCopyIsRefusedAndTheAccountKeepsOneLongPollAtATime` across processes).
@Suite(.scratchDirectory)
struct OwnershipTwinSystemTests {
    /// BB-A2's stop clause and PN-S34's stopped holder, short: the agent owns and is stopped (`SIGSTOP`, the rig's
    /// pause); an app launched on the root asks it to yield (the request waits for the stopped agent) and waits for
    /// `owner.lock`. Through 2 minutes of awake time and 2 hours of machine sleep, each settled: the app's escalation
    /// probes the holder once per 10 s of its awake time (12, then none while the machine sleeps), finds it stopped every
    /// time and never signals it; the app never owns and the store is not written (its commit counter and ownership row,
    /// the agent's generation and pid, stay as they were). Once the agent is resumed it yields as asked, keeps running,
    /// and the app owns with exactly the next generation, which the store's ownership row then names with the app's pid,
    /// after a later commit. The two hours of awake time between those steps, 720 probes more, are
    /// `OwnershipSystemTests.stoppedOwnerKeepsOwnershipAcrossTwoAwakeHoursOnTheRig`, in process alone: the same
    /// mechanism, 720 more ticks of the app's escalation, which on processes cost 7 s of every run.
    @Test func stoppedOwnerKeepsItsAccountAndIsNeverSignalledInProcessAsInProcesses() async throws {
        // Arrange
        let scenario = StoppedOwnerScenario(steps: [.awake(.seconds(120)), .asleep(.seconds(7_200))])

        // Act
        let inProcess = try await HostRig.with(named: "twin-stopped-owner") { rig in
            IdleServer.answer(rig.server)
            return try await scenario.run(on: InProcessTwin(rig: rig))
        }
        let processes = try await ProcessRig.with { rig in
            try await scenario.run(on: ProcessTwin(rig: rig))
        }

        // Assert
        for outcome in [inProcess, processes] {
            #expect(outcome.beforeGenerationOffset == 0, "\(outcome.kind)")
            #expect(outcome.holderBefore == .agent, "\(outcome.kind)")
            #expect(outcome.unchangedWhileStopped == [true, true], "\(outcome.kind)")
            #expect(outcome.probes == ProbeTally(perStep: [12, 0], answers: ["unconfirmed"]), "\(outcome.kind)")
            #expect(!outcome.ownedWhileStopped, "\(outcome.kind)")
            #expect(outcome.nextOffset == 1, "\(outcome.kind)")
            #expect(outcome.agentYields == ["requested"], "\(outcome.kind)")
            #expect(outcome.agentEnd == nil, "\(outcome.kind)")
            #expect(outcome.afterGenerationIsNext, "\(outcome.kind)")
            #expect(outcome.holderAfter == .app, "\(outcome.kind)")
            #expect(outcome.commitAdvanced, "\(outcome.kind)")
        }
        #expect(inProcess.observed == processes.observed)
    }

    /// BB-A2's stop clause with news for the stopped owner: the agent owns and is stopped; an app launched on the root
    /// waits for `owner.lock`; bob then posts into the account's room. The server answers the stopped agent's parked long
    /// poll, but a stopped process reads nothing: the store is not written while it is stopped (its commit counter and
    /// ownership row stay as they were) and holds no placement of bob's message. Once the agent is continued it yields
    /// as asked, the app owns with the next generation, and the store holds bob's message exactly once.
    @Test func messageWhileTheOwnerIsStoppedIsAppliedOnlyOnceItIsContinuedInProcessAsInProcesses() async throws {
        // Arrange
        let scenario = MessageWhileStoppedScenario()

        // Act
        let inProcess = try await HostRig.with(named: "twin-message-while-stopped") { rig in
            IdleServer.answer(rig.server)
            return try await scenario.run(on: InProcessTwin(rig: rig))
        }
        let processes = try await ProcessRig.with { rig in
            try await scenario.run(on: ProcessTwin(rig: rig))
        }

        // Assert
        for outcome in [inProcess, processes] {
            #expect(outcome.unchangedWhileStopped, "\(outcome.kind)")
            #expect(outcome.placedWhileStopped == 0, "\(outcome.kind)")
            #expect(outcome.nextOffset == 1, "\(outcome.kind)")
            #expect(outcome.agentYields == ["requested"], "\(outcome.kind)")
            #expect(outcome.placedAfter == 1, "\(outcome.kind)")
        }
        #expect(inProcess.observed == processes.observed)
    }

    /// PN-S34's running holder: the agent owns but does not yield when asked (`--ignore-yields`). 8 s of the app's awake
    /// time after its launch the app has probed nothing and owns nothing; at 10 s it probes the holder once, finds the
    /// headless role and sends it `SIGTERM`, the agent's stop path yields (`terminating`) and quits cleanly, and the app
    /// owns with the next generation.
    @Test func ignoredYieldsEndAtTheEscalationInProcessAsInProcesses() async throws {
        // Arrange
        let scenario = IgnoredYieldsScenario()

        // Act
        let inProcess = try await HostRig.with(named: "twin-ignored-yields") { rig in
            IdleServer.answer(rig.server)
            return try await scenario.run(on: InProcessTwin(rig: rig))
        }
        let processes = try await ProcessRig.with { rig in
            try await scenario.run(on: ProcessTwin(rig: rig))
        }

        // Assert
        for outcome in [inProcess, processes] {
            #expect(outcome.probesShortOfTheEscalation == ProbeTally(perStep: [0], answers: []), "\(outcome.kind)")
            #expect(!outcome.ownedShortOfTheEscalation, "\(outcome.kind)")
            #expect(outcome.probesAtTheEscalation == ["headlessRole"], "\(outcome.kind)")
            #expect(outcome.nextOffset == 1, "\(outcome.kind)")
            #expect(outcome.agentYields == ["terminating"], "\(outcome.kind)")
            #expect(outcome.agentEnd == .quitCleanly, "\(outcome.kind)")
        }
        #expect(inProcess.observed == processes.observed)
    }

    /// The handover cycle, once, with quit and yield steps only (no kill): the agent owns; an app launches and the agent
    /// yields to it; the app quits and the agent, standing by on `app.lock`, owns again; a second app does the same.
    /// Each step is awaited by its `owning` event and settled, and bob posts a message after each. The generations run
    /// up by exactly one per step, every yield of the agent is the one asked for, and the agent's store holds every
    /// message exactly once at the end.
    @Test func quitAndYieldCycleMovesTheAccountInProcessAsInProcesses() async throws {
        // Arrange
        let scenario = QuitAndYieldCycleScenario()

        // Act
        let inProcess = try await HostRig.with(named: "twin-cycle") { rig in
            IdleServer.answer(rig.server)
            return try await scenario.run(on: InProcessTwin(rig: rig))
        }
        let processes = try await ProcessRig.with { rig in
            try await scenario.run(on: ProcessTwin(rig: rig))
        }

        // Assert
        for outcome in [inProcess, processes] {
            #expect(outcome.generationOffsets == [0, 1, 2, 3, 4], "\(outcome.kind)")
            #expect(outcome.agentGenerationOffsets == [0, 2, 4], "\(outcome.kind)")
            #expect(outcome.agentYields == ["requested", "requested"], "\(outcome.kind)")
            #expect(outcome.storedEveryPostedEvent, "\(outcome.kind)")
            #expect(outcome.placements == [1, 1, 1, 1, 1], "\(outcome.kind)")
        }
        #expect(inProcess.observed == processes.observed)
    }
}

/// Which host a lease's holder record names.
enum TwinHolder: Sendable, Equatable {
    /// The agent.
    case agent
    /// The app.
    case app
    /// Neither: the recorded pid.
    case other(Int64)

    /// The holder `pid` names, given the agent's and the app's.
    init(pid: Int64, agent: Int32, app: Int32) {
        switch pid {
        case Int64(agent): self = .agent
        case Int64(app): self = .app
        default: self = .other(pid)
        }
    }
}

/// The steps of the stopped-owner scenario: its twin and its in-process run of the full two hours.
struct StoppedOwnerScenario: Sendable {
    /// The moves of the clocks while the agent is stopped, each settled.
    let steps: [TwinClockStep]

    /// Runs the scenario on `rig`.
    func run<Rig: TwinRig>(on rig: Rig) async throws -> StoppedOwnerOutcome {
        let agent = try await rig.launch(.agent, arguments: [])
        let alice = try await rig.user("alice")
        let account = try await rig.signIn(alice, through: agent)
        let first = try await agent.waitForOwning(account)
        try await rig.settle()
        try await rig.stop(agent, owning: account)
        let app = try await rig.launch(.app, arguments: [])
        try await rig.settle()
        let agentPid = rig.pid(of: agent)
        let appPid = rig.pid(of: app)
        let before = try await StoreHolding.read(account, through: app)
        var readings: [StoreHolding] = []
        var perStep: [Int] = []
        for step in steps {
            let probed = app.probes(of: agentPid).count
            try await step.take(on: rig)
            perStep.append(app.probes(of: agentPid).count - probed)
            readings.append(try await StoreHolding.read(account, through: app))
        }
        let answers = Set(app.probes(of: agentPid))
        let ownedWhileStopped = app.ownership(of: account).contains { $0.state == "owning" }
        try await rig.resume(agent)
        let next = try await app.waitForOwning(account, after: first)
        try await agent.waitForLeaseEnd(account, generation: first)
        try await rig.settle()
        let after = try await StoreHolding.read(account, through: app)
        return StoppedOwnerOutcome(
            kind: rig.kind,
            observed: StoppedOwnerObservation(
                beforeGenerationOffset: before.generation - first, holderBefore: TwinHolder(pid: before.holderPid, agent: agentPid, app: appPid),
                unchangedWhileStopped: readings.map { $0 == before }, probes: ProbeTally(perStep: perStep, answers: answers),
                ownedWhileStopped: ownedWhileStopped, nextOffset: next - first, agentYields: agent.yieldReasons(of: account),
                agentEnd: rig.end(of: agent), afterGenerationIsNext: after.generation == next,
                holderAfter: TwinHolder(pid: after.holderPid, agent: agentPid, app: appPid), commitAdvanced: after.commitSeq > before.commitSeq))
    }
}

/// What the stopped-owner twin observed, in terms both rigs share.
struct StoppedOwnerObservation: Sendable, Equatable {
    /// The store's generation before the clocks moved, less the agent's.
    let beforeGenerationOffset: Int64
    /// Whom the store's ownership row named before the clocks moved.
    let holderBefore: TwinHolder
    /// Whether the store's commit counter and ownership row stood as before after each step.
    let unchangedWhileStopped: [Bool]
    /// The app's probes of the agent per step, and their answers.
    let probes: ProbeTally
    /// Whether the app owned while the agent was stopped.
    let ownedWhileStopped: Bool
    /// The app's generation, less the agent's.
    let nextOffset: Int64
    /// The reasons of the agent's yields.
    let agentYields: [String]
    /// How the agent ended, `nil` while it runs.
    let agentEnd: TwinEnd?
    /// Whether the store's ownership row names the app's generation at the end.
    let afterGenerationIsNext: Bool
    /// Whom the store's ownership row names at the end.
    let holderAfter: TwinHolder
    /// Whether the store committed since the reading before the clocks moved.
    let commitAdvanced: Bool
}

/// The stopped-owner twin's observation on one rig.
@dynamicMemberLookup
struct StoppedOwnerOutcome: Sendable {
    /// The rig.
    let kind: TwinKind
    /// What it observed.
    let observed: StoppedOwnerObservation

    /// A field of the observation.
    subscript<Value>(dynamicMember path: KeyPath<StoppedOwnerObservation, Value>) -> Value {
        observed[keyPath: path]
    }
}

/// The steps of the message-while-stopped twin.
struct MessageWhileStoppedScenario: Sendable {
    /// Runs the scenario on `rig`.
    func run<Rig: TwinRig>(on rig: Rig) async throws -> MessageWhileStoppedOutcome {
        let bob = try await rig.user("bob")
        let alice = try await rig.user("alice")
        let room = try await rig.room(createdBy: bob, joining: [alice])
        let agent = try await rig.launch(.agent, arguments: [])
        let account = try await rig.signIn(alice, through: agent)
        let first = try await agent.waitForOwning(account)
        try await rig.settle()
        try await rig.stop(agent, owning: account)
        let app = try await rig.launch(.app, arguments: [])
        try await rig.settle()
        let before = try await StoreHolding.read(account, through: app)
        let message = try await rig.post("while the owner is stopped", to: room, as: bob)
        let whileStopped = try await StoreHolding.read(account, through: app)
        let placedWhileStopped = try await Self.placements(of: message, account: account, through: app)
        try await rig.resume(agent)
        let next = try await app.waitForOwning(account, after: first)
        try await agent.waitForLeaseEnd(account, generation: first)
        try await rig.settle()
        let placedAfter = try await Self.placements(of: message, account: account, through: app)
        return MessageWhileStoppedOutcome(
            kind: rig.kind,
            observed: MessageWhileStoppedObservation(
                unchangedWhileStopped: whileStopped == before, placedWhileStopped: placedWhileStopped, nextOffset: next - first,
                agentYields: agent.yieldReasons(of: account), placedAfter: placedAfter))
    }

    /// How many times `account`'s store placed `event`, read through `host`; 0 when it holds no row of it.
    private static func placements(of event: EventId, account: AccountKey, through host: some HostEndpoint) async throws -> Int64 {
        try await host.eventStates([event], account: account).first { $0.event == event.rawValue }?.placements ?? 0
    }
}

/// What the message-while-stopped twin observed, in terms both rigs share.
struct MessageWhileStoppedObservation: Sendable, Equatable {
    /// Whether the store's commit counter and ownership row stood as before bob's post while the agent was stopped.
    let unchangedWhileStopped: Bool
    /// How many times the store placed bob's message while the agent was stopped.
    let placedWhileStopped: Int64
    /// The app's generation, less the agent's.
    let nextOffset: Int64
    /// The reasons of the agent's yields.
    let agentYields: [String]
    /// How many times the store placed bob's message at the end.
    let placedAfter: Int64
}

/// The message-while-stopped twin's observation on one rig.
@dynamicMemberLookup
struct MessageWhileStoppedOutcome: Sendable {
    /// The rig.
    let kind: TwinKind
    /// What it observed.
    let observed: MessageWhileStoppedObservation

    /// A field of the observation.
    subscript<Value>(dynamicMember path: KeyPath<MessageWhileStoppedObservation, Value>) -> Value {
        observed[keyPath: path]
    }
}

/// The steps of the ignored-yields twin.
struct IgnoredYieldsScenario: Sendable {
    /// Runs the scenario on `rig`.
    func run<Rig: TwinRig>(on rig: Rig) async throws -> IgnoredYieldsOutcome {
        let agent = try await rig.launch(.agent, arguments: ["--ignore-yields", "true"])
        let user = try await rig.user("escalation")
        let account = try await rig.signIn(user, through: agent)
        let first = try await agent.waitForOwning(account)
        try await rig.settle()
        let agentPid = rig.pid(of: agent)
        let app = try await rig.launch(.app, arguments: [])
        try await rig.settle()
        try await rig.advance(by: .seconds(8))
        let shortOf = app.probes(of: agentPid)
        let ownedShortOf = app.ownership(of: account).contains { $0.state == "owning" }
        try await rig.advanceAcrossHandover(by: .seconds(2), to: app)
        // Read before waiting: without the probe that confirms the headless role no SIGTERM ends the agent's lease,
        // and nothing would end the wait for the app's owning event.
        let atTheEscalation = app.probes(of: agentPid)
        guard atTheEscalation == ["headlessRole"] else {
            throw HarnessFailure.malformed(what: "\(rig.kind)'s app probes of the agent at the escalation", reason: "\(atTheEscalation)")
        }
        let next = try await app.waitForOwning(account, after: first)
        let end = await rig.awaitEnd(of: agent)
        try await rig.settle()
        return IgnoredYieldsOutcome(
            kind: rig.kind,
            observed: IgnoredYieldsObservation(
                probesShortOfTheEscalation: ProbeTally(perStep: [shortOf.count], answers: Set(shortOf)), ownedShortOfTheEscalation: ownedShortOf,
                probesAtTheEscalation: atTheEscalation, nextOffset: next - first, agentYields: agent.yieldReasons(of: account), agentEnd: end))
    }
}

/// What the ignored-yields twin observed, in terms both rigs share.
struct IgnoredYieldsObservation: Sendable, Equatable {
    /// The app's probes of the agent in the 8 s after its launch.
    let probesShortOfTheEscalation: ProbeTally
    /// Whether the app owned in those 8 s.
    let ownedShortOfTheEscalation: Bool
    /// The app's probes of the agent once 10 s had passed.
    let probesAtTheEscalation: [String]
    /// The app's generation, less the agent's.
    let nextOffset: Int64
    /// The reasons of the agent's yields.
    let agentYields: [String]
    /// How the agent ended.
    let agentEnd: TwinEnd
}

/// The ignored-yields twin's observation on one rig.
@dynamicMemberLookup
struct IgnoredYieldsOutcome: Sendable {
    /// The rig.
    let kind: TwinKind
    /// What it observed.
    let observed: IgnoredYieldsObservation

    /// A field of the observation.
    subscript<Value>(dynamicMember path: KeyPath<IgnoredYieldsObservation, Value>) -> Value {
        observed[keyPath: path]
    }
}

/// The steps of the quit-and-yield cycle twin.
struct QuitAndYieldCycleScenario: Sendable {
    /// Runs the scenario on `rig`.
    func run<Rig: TwinRig>(on rig: Rig) async throws -> QuitAndYieldCycleOutcome {
        let bob = try await rig.user("bob")
        let alice = try await rig.user("alice")
        let room = try await rig.room(createdBy: bob, joining: [alice])
        let agent = try await rig.launch(.agent, arguments: [])
        let account = try await rig.signIn(alice, through: agent)
        var generations = [try await agent.waitForOwning(account)]
        try await rig.settle()
        var posted = [try await rig.deliver("cycle 0", to: room, as: bob, owner: agent)]
        for round in 1...2 {
            let app = try await rig.launchTakingOver(.app)
            generations.append(try await app.waitForOwning(account, after: generations.last))
            try await rig.settle()
            posted.append(try await rig.deliver("cycle \(2 * round - 1)", to: room, as: bob, owner: app))
            try await rig.quit(app)
            generations.append(try await agent.waitForOwning(account, after: generations.last))
            try await rig.settle()
            posted.append(try await rig.deliver("cycle \(2 * round)", to: room, as: bob, owner: agent))
        }
        let stored = try await agent.eventStates(posted, account: account)
        let first = generations[0]
        return QuitAndYieldCycleOutcome(
            kind: rig.kind,
            observed: QuitAndYieldCycleObservation(
                generationOffsets: generations.map { $0 - first },
                agentGenerationOffsets: agent.ownership(of: account).compactMap(\.generation).map { $0 - first },
                agentYields: agent.yieldReasons(of: account), storedEveryPostedEvent: stored.map(\.event) == posted.map(\.rawValue),
                placements: stored.map(\.placements)))
    }
}

/// What the quit-and-yield cycle twin observed, in terms both rigs share.
struct QuitAndYieldCycleObservation: Sendable, Equatable {
    /// Every `owning` generation in order, less the first.
    let generationOffsets: [Int64]
    /// The generations of the agent's ownership events, less the first.
    let agentGenerationOffsets: [Int64]
    /// The reasons of the agent's yields.
    let agentYields: [String]
    /// Whether the agent's store holds every posted event, in posting order.
    let storedEveryPostedEvent: Bool
    /// How many times the store placed each posted event.
    let placements: [Int64]
}

/// The quit-and-yield cycle twin's observation on one rig.
@dynamicMemberLookup
struct QuitAndYieldCycleOutcome: Sendable {
    /// The rig.
    let kind: TwinKind
    /// What it observed.
    let observed: QuitAndYieldCycleObservation

    /// A field of the observation.
    subscript<Value>(dynamicMember path: KeyPath<QuitAndYieldCycleObservation, Value>) -> Value {
        observed[keyPath: path]
    }
}

/// One move of a twin's clocks, settled.
enum TwinClockStep: Sendable {
    /// Awake time of every host.
    case awake(Duration)
    /// Machine sleep: only the continuous clocks.
    case asleep(Duration)

    /// Moves the clocks of `rig` and settles.
    func take(on rig: some TwinRig) async throws {
        switch self {
        case .awake(let duration): try await rig.advance(by: duration)
        case .asleep(let duration): try await rig.sleepMachine(for: duration)
        }
        try await rig.settle()
    }
}

/// The app's `holderProbe` events about one process over the steps of a scenario.
struct ProbeTally: Sendable, Equatable {
    /// How many probes each step of the clocks brought.
    let perStep: [Int]
    /// The answers they gave.
    let answers: Set<String>
}

extension HostEndpoint {
    /// The answers of the host's `holderProbe` events about process `pid`, oldest first.
    func probes(of pid: Int32) -> [String] {
        events(named: "holderProbe").filter { (try? $0.data.decode(Int64.self, at: "pid")) == Int64(pid) }
            .compactMap { try? $0.data.decode(String.self, at: "answer") }
    }
}
