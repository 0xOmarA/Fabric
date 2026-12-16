import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import Testing

/// PN-T22 and the rest of PN 1.2.3's registration state machine: the stamp names this copy before `register()`, so the
/// agent launchd starts reads itself as the registered copy; verification accepts only a `running` agent of this build
/// with a fresh instance and a live headless pid; not wanted means unregistered (R3-NOTIFICATIONS-01, R3-INTEGRITY-09).
@Suite(.scratchDirectory)
struct AgentRegistrarTests {
    /// PN-T22: on a first registration, a moved bundle and a second copy, `register()` finds the stamp naming this
    /// copy's path and build, the agent it starts reads itself wanted, and the agent's `running` report is accepted.
    @Test(arguments: RegistrationScenario.allCases)
    func registrationWritesTheStampBeforeRegisterAndAcceptsOnlyARunningAgent(scenario: RegistrationScenario) async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        if case .present(let stamp) = scenario.existingStamp {
            try await rig.preferences.writeStamp(stamp)
        }
        let launchd = rig.launchd(status: scenario.status, agent: .runs)

        // Act
        let state = try await rig.registrar(launchd).reconcile()

        // Assert
        #expect(launchd.calls == scenario.expectedCalls)
        #expect(launchd.stampsAtRegister == [.present(RegistrationRig.own)])
        #expect(launchd.agentStandings == [.read(.wanted)])
        #expect(state == .running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build)))
        #expect(try await rig.preferences.stamp() == .present(RegistrationRig.own))
    }

    /// Verification rejects a dormant agent of any reason and an agent whose pid is gone. After a registration the pass
    /// made, the item is waited for and never removed, then `notRunning(.noLiveAgent)`; an item found registered gets one
    /// more unregister-register pair first. (An agent of this build that this bundle runs and that is alive is never
    /// removed: `aHealthyAgentIsKeptAndAccepted`.)
    @Test(arguments: [
        StandInAgent.staysDormant(.dormantUserTurnedOff), .staysDormant(.dormantNoAccounts), .staysDormant(.dormantNotTheRegisteredCopy),
        .dies,
    ], ItemAtPass.allCases)
    func verificationRejectsADormantAnOldOrADeadAgent(agent: StandInAgent, item: ItemAtPass) async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        try await rig.writeStatus(build: RegistrationRig.build, pid: item.earlierAgentPid, instance: Array(repeating: 3, count: 16), phase: .running)
        if case .foundRegistered = item {
            try await rig.preferences.writeStamp(RegistrationRig.own)
        }
        let launchd = rig.launchd(status: item.status, agent: agent)

        // Act
        let state = try await rig.reconcileThroughBothWindows(rig.registrar(launchd))

        // Assert
        #expect(state == .notRunning(.noLiveAgent))
        #expect(launchd.calls == item.calls)
    }

    /// PN 1.2.3 step 6 counts awake time, and a registration the pass made is never removed: an agent that is never
    /// accepted is looked for during exactly the 30 s wait after `register()`, with no unregister and no second
    /// `register()`, then `notRunning(.noLiveAgent)` with no poll left sleeping. The reconcile is cancelled once the wait
    /// is read, so a registrar that looks longer fails the sleeper count instead of waiting for time nobody advances.
    @Test func aRegistrationIsWaitedForExactlyItsBoundAndNeverRemoved() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let launchd = rig.launchd(status: .notRegistered, agent: .dies)
        let reconciling = await rig.startReconcile(rig.registrar(launchd))

        // Act
        await rig.time.advance(by: RegistrationRig.registrationBound - .milliseconds(1))
        let sleepersBeforeTheBound = rig.time.sleeperCount
        await rig.time.advance(by: .milliseconds(1))
        let sleepersAtTheBound = rig.time.sleeperCount
        reconciling.cancel()
        let state = try await reconciling.value.get()

        // Assert
        #expect(launchd.calls == ["register"])
        #expect(sleepersBeforeTheBound == 1)
        #expect(sleepersAtTheBound == 0)
        #expect(state == .notRunning(.noLiveAgent))
    }

    /// An item found registered with no live agent is looked for during exactly the 10 s bound, then unregistered and
    /// registered once more, and that registration's agent is waited for exactly 30 s before `notRunning(.noLiveAgent)`.
    @Test func anItemFoundRegisteredIsLookedForItsBoundThenRegisteredOnceMore() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        try await rig.preferences.writeStamp(RegistrationRig.own)
        let launchd = rig.launchd(status: .enabled, agent: .dies)
        let reconciling = await rig.startReconcile(rig.registrar(launchd))

        // Act
        await rig.time.advance(by: RegistrationRig.bound - .milliseconds(1))
        let callsBeforeTheBound = launchd.calls
        await rig.time.advance(by: .milliseconds(1))
        let callsAtTheBound = launchd.calls
        await rig.time.advance(by: RegistrationRig.registrationBound - .milliseconds(1))
        let sleepersBeforeTheWait = rig.time.sleeperCount
        await rig.time.advance(by: .milliseconds(1))
        let sleepersAtTheWait = rig.time.sleeperCount
        reconciling.cancel()
        let state = try await reconciling.value.get()

        // Assert
        #expect(callsBeforeTheBound.isEmpty)
        #expect(callsAtTheBound == ["unregister", "register"])
        #expect(sleepersBeforeTheWait == 1)
        #expect(sleepersAtTheWait == 0)
        #expect(state == .notRunning(.noLiveAgent))
    }

    /// An agent whose first report comes after the old 10 s window (launchd started it late, or held it for its 10 s
    /// throttle) is accepted: the pass that registered it keeps waiting, never removes the item, and publishes nothing
    /// that reads as "not running" meanwhile.
    @Test func anAgentReportingAfterTheOldWindowIsWaitedForAndAccepted() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let launchd = rig.launchd(status: .notRegistered, agent: .startsLate)
        let registrar = rig.registrar(launchd)
        let states = await registrar.states()
        let reconciling = await rig.startReconcile(registrar)

        // Act
        await rig.time.advance(by: .seconds(15))
        let callsBeforeTheReport = launchd.calls
        try await rig.writeStatus(build: RegistrationRig.build, pid: LaunchdStandIn.agentPid, instance: Array(repeating: 9, count: 16), phase: .running)
        await rig.time.advance(by: VerificationTiming.production.poll)
        let state = try await reconciling.value.get()
        var published: [RegistrationState] = []
        for await next in states {
            published.append(next)
            if next == state {
                break
            }
        }

        // Assert
        #expect(callsBeforeTheReport == ["register"])
        #expect(launchd.calls == ["register"])
        #expect(state == .running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build)))
        #expect(published == [.registering, .verifying(attempt: .first), state])
    }

    /// An in-place update keeps the bundle path: the new build re-registers over the old stamp, and the agent it starts
    /// reads itself wanted, never dormant; an agent of another copy reading the same stamp idles without unregistering.
    @Test func inPlaceUpdateKeepsTheNewAgentWantedAndAnotherCopyIdles() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        try await rig.preferences.writeStamp(RegistrationStamp(build: RegistrationRig.olderBuild, path: RegistrationRig.path))
        let launchd = rig.launchd(status: .enabled, agent: .runs)

        // Act
        let state = try await rig.registrar(launchd).reconcile()
        let otherCopy = await rig.standing(of: RegistrationRig.otherPath)

        // Assert
        #expect(launchd.calls == ["unregister", "register"])
        #expect(launchd.agentStandings == [.read(.wanted)])
        #expect(state == .running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build)))
        #expect(otherCopy == .read(.dormant(.notTheRegisteredCopy)))
        #expect(AgentStanding.unregisters(.notTheRegisteredCopy) == .idle)
    }

    /// An item that is already this copy's and runs this build is verified without touching the registration: the
    /// next launch verifies again rather than trusting the stamp.
    @Test func registeredCopyIsVerifiedWithoutReRegistering() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        try await rig.preferences.writeStamp(RegistrationRig.own)
        try await rig.writeStatus(build: RegistrationRig.build, pid: LaunchdStandIn.agentPid, instance: Array(repeating: 5, count: 16), phase: .running)
        let launchd = rig.launchd(status: .enabled, agent: .runs)

        // Act
        let state = try await rig.registrar(launchd).reconcile()

        // Assert
        #expect(launchd.calls.isEmpty)
        #expect(state == .running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build)))
    }

    /// A running agent of another build behind a matching stamp is not accepted: the stamp can never stand in for a live
    /// agent of this build.
    @Test func agentOfAnotherBuildBehindAMatchingStampIsNotAccepted() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        try await rig.preferences.writeStamp(RegistrationRig.own)
        try await rig.writeStatus(
            build: RegistrationRig.olderBuild, pid: LaunchdStandIn.agentPid, instance: Array(repeating: 5, count: 16), phase: .running)
        let launchd = rig.launchd(status: .enabled, agent: .staysDormant(.dormantNoAccounts))

        // Act
        let state = try await rig.reconcileThroughBothWindows(rig.registrar(launchd))

        // Assert
        #expect(launchd.calls == ["unregister", "register"])
        #expect(state == .notRunning(.noLiveAgent))
    }

    /// Not wanted (the preference off, or no account) unregisters an existing item and never registers; turning the
    /// preference off posts `agentStatusChanged`, which a dormant agent re-reads.
    @Test func backgroundDeliveryNotWantedUnregistersAndNeverRegisters() async throws {
        // Arrange
        let withoutAccounts = try await RegistrationRig.make()
        let turnedOff = try await RegistrationRig.make()
        try await turnedOff.addAccount()
        let noAccountsLaunchd = withoutAccounts.launchd(status: .enabled, agent: .runs)
        let turnedOffLaunchd = turnedOff.launchd(status: .requiresApproval, agent: .runs)

        // Act
        let noAccountsState = try await withoutAccounts.registrar(noAccountsLaunchd).reconcile()
        let turnedOffState = try await turnedOff.registrar(turnedOffLaunchd).setBackgroundDelivery(.off)

        // Assert
        #expect(noAccountsState == .notWanted(.noAccounts))
        #expect(noAccountsLaunchd.calls == ["unregister"])
        #expect(turnedOffState == .notWanted(.userTurnedOff))
        #expect(turnedOffLaunchd.calls == ["unregister"])
        #expect(turnedOff.signals.posted.filter { $0 == .agentStatusChanged }.count == 1)
        #expect(turnedOff.signals.posted.last == .agentStatusChanged)
        #expect(try await turnedOff.preferences.backgroundDelivery() == .known(.off))
    }

    /// An item the user switched off reads `needsApproval` and registers nothing; a refused `register()` keeps the
    /// OS's code for the banner.
    @Test func approvalAndRefusedRegistrationAreReportedWithoutVerifying() async throws {
        // Arrange
        let approval = try await RegistrationRig.make()
        try await approval.addAccount()
        let refused = try await RegistrationRig.make()
        try await refused.addAccount()
        let approvalLaunchd = approval.launchd(status: .requiresApproval, agent: .runs)
        let refusedLaunchd = refused.launchd(status: .notFound, agent: .refused(code: 22))

        // Act
        let approvalState = try await approval.registrar(approvalLaunchd).reconcile()
        let refusedState = try await refused.registrar(refusedLaunchd).reconcile()

        // Assert
        #expect(approvalState == .needsApproval)
        #expect(approvalLaunchd.calls.isEmpty)
        #expect(refusedState == .notRunning(.registerFailed(code: 22)))
        #expect(refusedLaunchd.calls == ["register"])
        #expect(refusedLaunchd.stampsAtRegister == [.present(RegistrationRig.own)])
    }

    /// The registrar publishes each state it passes through, in order.
    @Test func registrarPublishesEveryStateInOrder() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let registrar = rig.registrar(rig.launchd(status: .notRegistered, agent: .runs))
        let states = await registrar.states()

        // Act
        _ = try await registrar.reconcile()
        var published: [RegistrationState] = []
        for await state in states {
            published.append(state)
            if case .running = state {
                break
            }
        }

        // Assert
        #expect(
            published == [
                .registering, .verifying(attempt: .first), .running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build)),
            ])
    }

    /// Step 4 over another build's item (an update replaced in place, or another copy) publishes `updating`, which the
    /// window shows as "Fabric is updating its background item.", while it waits for this build's agent; over this
    /// build's item at another path it publishes `verifying(.first)` as before. With no agent by the end of the 30 s
    /// wait, `notRunning(.noLiveAgent)`.
    @Test(arguments: [UpdatingCase.updateInPlace, .anotherCopy, .movedBundle])
    func replacingAnotherBuildsItemPublishesUpdatingUntilTheAgentIsLive(_ replacing: UpdatingCase) async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        try await rig.preferences.writeStamp(replacing.stamp)
        let live = rig.registrar(rig.launchd(status: .enabled, agent: .runs))
        let liveStates = await live.states()
        let missingRig = try await RegistrationRig.make()
        try await missingRig.addAccount()
        try await missingRig.preferences.writeStamp(replacing.stamp)
        let missing = missingRig.registrar(missingRig.launchd(status: .enabled, agent: .dies))
        let missingStates = await missing.states()

        // Act
        _ = try await live.reconcile()
        let livePublished = await Self.published(liveStates) { if case .running = $0 { true } else { false } }
        let ended = try await missingRig.reconcileThroughBothWindows(missing)
        let missingPublished = await Self.published(missingStates) { if case .notRunning = $0 { true } else { false } }

        // Assert
        #expect(livePublished == [.registering, replacing.waiting, .running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build))])
        #expect(ended == .notRunning(.noLiveAgent))
        #expect(missingPublished == [.registering, replacing.waiting, .notRunning(.noLiveAgent)])
    }

    /// The states of `stream` up to and including the first that `last` accepts.
    private static func published(_ stream: TrackedStream<RegistrationState>, until last: (RegistrationState) -> Bool) async -> [RegistrationState] {
        var states: [RegistrationState] = []
        for await state in stream {
            states.append(state)
            if last(state) {
                break
            }
        }
        return states
    }

    /// Agent access 2.3: a live agent serving `serving(.noAccounts)` (agent access on, no account) and one serving
    /// `serving(.onDemand)` (an account, delivery off) are each verified at launch from their serving phase, with no
    /// unregister-register pair, and published as `serving` with the reason. The reconcile runs as a tracked task
    /// through both verification windows, so a registrar that rejects a serving agent gives up with
    /// `notRunning(.noLiveAgent)` and fails the assertions instead of polling on a clock nobody advances.
    @Test(arguments: ServingCase.allCases)
    func servingAgentPassesRegistrationVerify(serving: ServingCase) async throws {
        // Arrange
        let rig = try await RegistrationRig.make(agentAccess: .written(.on))
        if serving.hasAccount {
            try await rig.addAccount()
        }
        try await DevicePreferences.open(rig.paths, profile: .host, signals: RecordedSignals()).setBackgroundDelivery(serving.delivery)
        try await rig.preferences.writeStamp(RegistrationRig.own)
        try await rig.writeStatus(build: RegistrationRig.build, pid: LaunchdStandIn.agentPid, instance: Array(repeating: 8, count: 16), phase: serving.phase)
        let launchd = rig.launchd(status: .enabled, agent: .runs)

        // Act
        let state = try await rig.reconcileThroughBothWindows(rig.registrar(launchd))
        let sleepers = rig.time.sleeperCount

        // Assert
        #expect(state == .serving(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build), serving.reason))
        #expect(launchd.calls.isEmpty)
        #expect(sleepers == 0)
    }

    /// With agent access on, turning background delivery off keeps the item registered: the agent launchd starts reads
    /// itself `serving(.onDemand)` and is verified; only both preferences off unregister. Each preference write runs as
    /// a tracked task through both verification windows, so a registrar that rejects the serving agent gives up and
    /// fails the assertions instead of polling on a clock nobody advances.
    @Test func deliveryOffWithAgentAccessOnKeepsTheAgentRegistered() async throws {
        // Arrange
        let rig = try await RegistrationRig.make(agentAccess: .written(.on))
        try await rig.addAccount()
        let launchd = rig.launchd(status: .notRegistered, agent: .runs)
        let registrar = rig.registrar(launchd)

        // Act
        let serving = try await rig.throughBothWindows { () async throws(RegistrarFailure) -> RegistrationState in
            try await registrar.setBackgroundDelivery(.off)
        }
        let neither = try await rig.throughBothWindows { () async throws(RegistrarFailure) -> RegistrationState in
            try await registrar.setAgentAccess(.off)
        }
        let sleepers = rig.time.sleeperCount

        // Assert
        #expect(serving == .serving(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build), .deliveryOff))
        #expect(launchd.agentStandings == [.read(.serving(.onDemand))])
        #expect(neither == .notWanted(.userTurnedOff))
        #expect(launchd.calls == ["register", "unregister"])
        #expect(try await rig.preferences.agentAccess() == .known(.off))
        #expect(sleepers == 0)
    }

    /// Overlapping requests run one at a time (the stamp's own `agentStatusChanged`, the agent's report and an account
    /// change arrive together): two reconciles that arrive while the first pass waits for the agent it started are
    /// answered by one more pass after it, which accepts that agent; nothing is registered twice or removed.
    @Test func overlappingRequestsAreAnsweredByOneMorePassAfterTheFirst() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let launchd = rig.launchd(status: .notRegistered, agent: .launchesSlowly)
        let registrar = rig.registrar(launchd)
        let first = await rig.startReconcile(registrar)
        let second = await rig.startReconcile(registrar)
        let third = await rig.startReconcile(registrar)
        let passesWhileTheFirstWaits = launchd.statusReads
        guard case .reported(let row) = try await rig.agentStore.status() else {
            Issue.record("the agent the first pass started reported nothing")
            return
        }

        // Act
        try await rig.writeStatus(build: RegistrationRig.build, pid: LaunchdStandIn.agentPid, instance: row.instance, phase: .running)
        await rig.time.advance(by: VerificationTiming.production.poll)
        let states = [try await first.value.get(), try await second.value.get(), try await third.value.get()]

        // Assert
        let running = RegistrationState.running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build))
        #expect(passesWhileTheFirstWaits == 1)
        #expect(states == [running, running, running])
        #expect(launchd.statusReads == 2)
        #expect(launchd.calls == ["register"])
    }

    /// A pass cancelled while it waits for its agent (the app quits) ends with `cancelled`, and so does a request
    /// waiting for its turn: a cancelled wait is never read as "no live agent", so nothing is unregistered or loaded
    /// again and no `notRunning` is reported, and the quit waits for no launchd call.
    @Test func aCancelledPassRemovesNothingAndReportsNoMissingAgent() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let launchd = rig.launchd(status: .notRegistered, agent: .launchesSlowly)
        let registrar = rig.registrar(launchd)
        let running = await rig.startReconcile(registrar)
        let waiting = await rig.startReconcile(registrar)
        await rig.time.advance(by: .seconds(1))

        // Act
        waiting.cancel()
        running.cancel()
        let outcomes = [await running.value, await waiting.value]

        // Assert
        #expect(outcomes == [.failure(.cancelled), .failure(.cancelled)])
        #expect(launchd.calls == ["register"])
        #expect(rig.time.sleeperCount == 0)
    }

    /// The overlap at Quit (preview P1, the release build's Quit that never ended): one pass held inside `register()`, as a
    /// launchd slow to load the job holds it, and a second request arriving meanwhile, as the agent's report and the
    /// account's change bring one; then the app quits and both are cancelled. The second never runs a pass of its own and
    /// ends at once with `cancelled`; the held one, once launchd answers, ends with `cancelled` at its first wait and
    /// touches nothing more. launchd sees one `register` and no `unregister`, so termination has nothing left to wait for
    /// and launchd keeps the agent it started.
    @Test func aQuitDuringAHeldRegistrationRegistersOnceAndRemovesNothing() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let launchd = rig.launchd(status: .notRegistered, agent: .launchesSlowly, holdsFirstRegister: true)
        let registrar = rig.registrar(launchd)
        let first = await rig.startReconcile(registrar)
        let second = await rig.startReconcile(registrar)
        let heldWhileTheSecondArrived = launchd.heldRegisters

        // Act
        second.cancel()
        let secondOutcome = await second.value
        first.cancel()
        launchd.releaseRegister()
        let firstOutcome = await first.value
        await rig.time.settle()

        // Assert
        #expect(heldWhileTheSecondArrived == 1)
        #expect(secondOutcome == .failure(.cancelled))
        #expect(firstOutcome == .failure(.cancelled))
        #expect(launchd.calls == ["register"])
        #expect(rig.time.sleeperCount == 0)
    }

    /// A request that arrives already cancelled (a signal the app's loop takes while it quits) with no pass running starts
    /// none: it ends with `cancelled` before it reads the item's status, so the quit costs no launchd call and no state is
    /// published for it.
    @Test func aRequestArrivingCancelledStartsNoPass() async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let launchd = rig.launchd(status: .notRegistered, agent: .runs)
        let registrar = rig.registrar(launchd)
        let gate = WakeSignal()
        let calling = rig.time.activity.root("test.registrar.cancelledCaller") { () async -> Result<RegistrationState, RegistrarFailure> in
            await gate.wait(since: 0)
            do throws(RegistrarFailure) {
                return .success(try await registrar.reconcile())
            } catch {
                return .failure(error)
            }
        }
        await rig.time.settle()

        // Act
        calling.cancel()
        let outcome = await calling.value

        // Assert
        #expect(outcome == .failure(.cancelled))
        #expect(launchd.statusReads == 0)
        #expect(launchd.calls.isEmpty)
    }

    /// Nothing removes a healthy agent: an agent of this build that this bundle runs (its pid confirmed) and that is
    /// alive when the first window ends is kept and looked for again, never unregistered and loaded again (launchd
    /// waits up to 20 s for a removed agent, and the agent's work stops meanwhile). Still launching, it is accepted once
    /// it runs; one that kept the instance seen before `register()`, as an item Service Management already had loaded
    /// does when its status lagged behind, is accepted at once.
    @Test(arguments: HealthyAgent.allCases)
    func aHealthyAgentIsKeptAndAccepted(agent: HealthyAgent) async throws {
        // Arrange
        let rig = try await RegistrationRig.make()
        try await rig.addAccount()
        let old = Array(repeating: UInt8(3), count: 16)
        let launchd: LaunchdStandIn
        switch agent {
        case .stillLaunching:
            launchd = rig.launchd(status: .notRegistered, agent: .launchesSlowly)
        case .loadedWhileTheStatusLagged:
            try await rig.writeStatus(build: RegistrationRig.build, pid: LaunchdStandIn.agentPid, instance: old, phase: .running)
            launchd = rig.launchd(status: .enabled, agent: .reusesTheOldInstance, scripted: [.notRegistered])
        }
        let reconciling = await rig.startReconcile(rig.registrar(launchd))

        // Act
        await rig.time.advance(by: RegistrationRig.bound)
        if case .stillLaunching = agent, case .reported(let row) = try await rig.agentStore.status() {
            try await rig.writeStatus(build: RegistrationRig.build, pid: LaunchdStandIn.agentPid, instance: row.instance, phase: .running)
        }
        await rig.time.advance(by: RegistrationRig.bound)
        let state = try await reconciling.value.get()

        // Assert
        #expect(state == .running(AgentInstance(pid: LaunchdStandIn.agentPid, build: RegistrationRig.build)))
        #expect(launchd.calls == ["register"])
    }

    /// The log line of step 4 names whose background part this copy puts its own in place of: after an older copy
    /// opened from the Desktop took the item, the next launch of this copy says that it takes it back.
    @Test func stepFourNamesWhoseBackgroundPartItReplaces() {
        // Arrange
        let own = RegistrationRig.own
        let stamps: [StampReading] = [
            .absent, .present(RegistrationStamp(build: RegistrationRig.olderBuild, path: RegistrationRig.otherPath)),
            .present(RegistrationStamp(build: RegistrationRig.olderBuild, path: own.path)),
            .present(RegistrationStamp(build: own.build, path: RegistrationRig.otherPath)), .present(own),
        ]

        // Act
        let takeovers = stamps.map { RegistrationTakeover(stamp: $0, own: own) }

        // Assert
        #expect(takeovers == [.unstamped, .anotherCopy, .anotherBuildHere, .thisBuildMoved, .thisCopy])
    }
}

/// Whose item step 4 replaces.
enum UpdatingCase: Sendable, CustomTestStringConvertible {
    /// An older build of this copy, replaced in place.
    case updateInPlace
    /// Another copy of another build.
    case anotherCopy
    /// This build, moved from another path.
    case movedBundle

    /// The stamp the item was registered under.
    var stamp: RegistrationStamp {
        switch self {
        case .updateInPlace: RegistrationStamp(build: RegistrationRig.olderBuild, path: RegistrationRig.own.path)
        case .anotherCopy: RegistrationStamp(build: RegistrationRig.olderBuild, path: RegistrationRig.otherPath)
        case .movedBundle: RegistrationStamp(build: RegistrationRig.build, path: RegistrationRig.otherPath)
        }
    }

    /// The state published while this build's agent is waited for.
    var waiting: RegistrationState {
        switch self {
        case .updateInPlace, .anotherCopy: .updating
        case .movedBundle: .verifying(attempt: .first)
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        switch self {
        case .updateInPlace: "update in place"
        case .anotherCopy: "another copy"
        case .movedBundle: "moved bundle"
        }
    }
}

/// The three ways PN-T22 reaches a registration.
enum RegistrationScenario: CaseIterable, Sendable, CustomTestStringConvertible {
    /// No item and no stamp yet.
    case firstRegistration
    /// The item exists; the stamp names this build at another path (the bundle was moved).
    case movedBundle
    /// The item exists; the stamp names another copy of another build.
    case secondCopy

    /// The item's status before the reconcile.
    var status: AgentRegistrationStatus {
        switch self {
        case .firstRegistration: .notRegistered
        case .movedBundle, .secondCopy: .enabled
        }
    }

    /// The stamp before the reconcile.
    var existingStamp: StampReading {
        switch self {
        case .firstRegistration: .absent
        case .movedBundle: .present(RegistrationStamp(build: RegistrationRig.build, path: BundlePath(stored: "/Users/someone/Desktop/Fabric.app")))
        case .secondCopy: .present(RegistrationStamp(build: RegistrationRig.olderBuild, path: RegistrationRig.otherPath))
        }
    }

    /// The registration calls the reconcile makes.
    var expectedCalls: [String] {
        switch self {
        case .firstRegistration: ["register"]
        case .movedBundle, .secondCopy: ["unregister", "register"]
        }
    }

    /// The scenario's name in the test report.
    var testDescription: String {
        switch self {
        case .firstRegistration: "first registration"
        case .movedBundle: "moved bundle"
        case .secondCopy: "second copy"
        }
    }
}

/// The two serving rows of agent access 2.3 the registrar verifies.
enum ServingCase: CaseIterable, Sendable {
    /// No account, agent access on: `serving(.noAccounts)`.
    case noAccounts
    /// An account with background delivery off: `serving(.onDemand)`.
    case onDemand

    /// Whether the registry holds an account.
    var hasAccount: Bool {
        switch self {
        case .noAccounts: false
        case .onDemand: true
        }
    }

    /// The background-delivery preference.
    var delivery: BackgroundDeliveryPreference {
        switch self {
        case .noAccounts: .on
        case .onDemand: .off
        }
    }

    /// The phase the live agent reports.
    var phase: AgentPhaseCode {
        switch self {
        case .noAccounts: .servingNoAccounts
        case .onDemand: .servingOnDemand
        }
    }

    /// The reason the registrar publishes.
    var reason: ServingReason {
        switch self {
        case .noAccounts: .noAccounts
        case .onDemand: .deliveryOff
        }
    }
}

/// A healthy agent the first verification window does not accept.
enum HealthyAgent: CaseIterable, Sendable {
    /// Alive and still launching.
    case stillLaunching
    /// Running with the instance seen before `register()`: the item was loaded although its status said otherwise.
    case loadedWhileTheStatusLagged
}

/// Whether a pass registers the item itself or finds it registered.
enum ItemAtPass: CaseIterable, Sendable {
    /// Not registered: the pass registers it, and waits for its agent without ever removing it.
    case registeredByThePass
    /// Registered for this copy already, its agent not live: the pass looks for it, then registers it once more.
    case foundRegistered

    /// What the item reads when the pass asks.
    var status: AgentRegistrationStatus {
        switch self {
        case .registeredByThePass: .notRegistered
        case .foundRegistered: .enabled
        }
    }

    /// The pid of the agent `agent.sqlite` shows before the pass: an agent that ran earlier, whose instance a
    /// registration must not accept, or, for an item found registered, one whose process is gone.
    var earlierAgentPid: Int32 {
        switch self {
        case .registeredByThePass: LaunchdStandIn.agentPid
        case .foundRegistered: LaunchdStandIn.deadPid
        }
    }

    /// The calls a pass that accepts no agent makes.
    var calls: [String] {
        switch self {
        case .registeredByThePass: ["register"]
        case .foundRegistered: ["unregister", "register"]
        }
    }
}
