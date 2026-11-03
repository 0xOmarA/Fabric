internal import FabricCore
internal import FabricJSON
internal import FabricRuntime
internal import Foundation

/// One host process from start to exit (PN 4.4): the environment, the role's lock, the production `ProcessRuntime` in
/// the role's behaviour, the role's main-actor parts, the event reporter and the control channel.
///
/// The app host holds `app.lock` for its life, as the UI role's instance lock does, so an agent host stands by while
/// it runs; the agent host holds `agent.lock`, the agent singleton's. The host quits (every account yields, every lease
/// ends) on a `quit` line, on `SIGTERM` (the app's escalation and the lifeline's polite request) and at the end of its
/// standard input, which is its lifeline: a test process that dies takes its hosts with it. The `ready` event names how
/// the crash-safe files opened (`agent.sqlite`, and `ui.sqlite` in the app), and with `--runtime held` the runtime
/// starts only at the `start` line; a quit releases the hold too, so a held host that is asked to quit (or loses its
/// lifeline) runs its already-quitting runtime to its immediate end and exits. An agent host's runtime starts only
/// while its standing serves (background delivery wanted, or agent access on), under the plan of `ServingStanding`,
/// and the host quits when a plan says stop while it runs (`HostStanding`); a quit during that dormancy exits without
/// running the runtime. An agent host stops as the agent
/// role does on launchd's `SIGTERM` (PN 1.2.4, backbone 3.3): on `SIGTERM` or a switch-off it quits and ends at most
/// `agentStopBound` later on the host's continuous clock (on a manual clock, once a test advances it that far) even
/// when a lease has not ended by then (an account standing by on `app.lock` waits in a
/// lock call that only the app's quit ends), with the `exited` event's `bounded: true`. Responses and receipts reach the
/// accounts through the host's `ProcessAccess` (agent access 2.6), the object the agent role builds: idle over a runtime
/// that is never run until the host's runtime starts, then switched to it. An app host is activated once
/// its runtime starts, as the UI role is when it launches (PN 1.8.1: the permission is read, and asked for while
/// `notDetermined`). Every task of the host but the control reader and the `SIGTERM` wait is a tracked task of the
/// host's activity (backbone 3.7), so on a manual clock the host's quiescence covers the runtime, the reporter, the
/// receipt gate, the standing and the relay.
enum HostProcess {
    /// How long an agent host's launchd-style stop may take before the process ends (backbone 3.3: at most 5 s).
    static let agentStopBound = Duration.seconds(5)

    /// Runs the host of `options` until it quits; returns its exit status.
    static func run(_ options: HostOptions, output: HostOutput) async -> Int32 {
        let environment: HostEnvironment
        let roleLock: HeldRoleLock
        let runtime: ProcessRuntime
        do throws(HostStartFailure) {
            environment = try await HostEnvironment.build(options, output: output)
            roleLock = try await takeRoleLock(options.role, paths: options.paths, time: environment.time)
            do {
                runtime = try ProcessRuntime(environment: environment.runtime, agentStatus: environment.agentStatus, logouts: environment.logouts)
            } catch {
                roleLock.release()
                throw HostStartFailure.composition(error)
            }
        } catch {
            output.event("failed", JSONObject(members: [JSONObject.Member(key: "reason", value: .string(String(describing: error)))]))
            return EX_SOFTWARE
        }
        let relay = relay(of: options, environment: environment, output: output)
        let spare: ProcessRuntime
        do {
            spare = try ProcessRuntime(environment: environment.runtime, agentStatus: environment.agentStatus, logouts: environment.logouts)
        } catch {
            roleLock.release()
            output.event("failed", JSONObject(members: [JSONObject.Member(key: "reason", value: .string(String(describing: HostStartFailure.composition(error))))]))
            return EX_SOFTWARE
        }
        let access = ProcessAccess(initial: spare)
        let surface = await HostSurface(
            routing: routing(of: options, relay: relay, output: output), accounts: access, role: options.role, idle: environment.idle,
            time: environment.time.source, output: output)
        let started = WakeSignal()
        let quitRequested = WakeSignal()
        let running = WakeSignal()
        let quit: @Sendable () async -> Void = {
            quitRequested.notify()
            await runtime.quit(.terminating)
            started.notify()
        }
        let stopRequested = WakeSignal()
        let stop: @Sendable () async -> Void = {
            if case .agent = options.role {
                stopRequested.notify()
            }
            await quit()
        }
        let demand = HostDemand()
        let standing = standing(of: options, environment: environment, demand: demand, output: output)
        let controller = HostController(
            environment: environment, runtime: runtime, output: output, surface: surface, quit: quit, start: { started.notify() }, demand: demand,
            standing: standing)
        let reporter = await HostReporter.open(coordinator: runtime.coordinator, board: environment.runtime.board, output: output)
        output.event(
            "ready",
            JSONObject(members: [
                JSONObject.Member(key: "role", value: .string(options.role.name)),
                JSONObject.Member(key: "pid", value: .number(JSONNumber(Int64(ProcessInfo.processInfo.processIdentifier)))),
                JSONObject.Member(key: "agentStatus", value: .string(environment.agentStatusOpening.name)),
                JSONObject.Member(key: "uiState", value: .string(environment.uiState?.opening.name ?? "none")),
            ]))
        let time = environment.time.source
        let ending = HostExit(environment: environment, roleLock: roleLock, output: output)
        /* The control lines and SIGTERM are the outside world, read in untracked tasks as a test drives a manual clock
           from one: a line's handler may advance the clocks or await quiescence, which a tracked task cannot. Everything
           else is a tracked task of the host's activity, so on a manual clock `advanceClock` and `settle` see it reach
           its next wait (backbone 3.7). */
        await withTrackedTaskGroup(in: .untracked, of: Void.self) { outside in
            outside.addTask("host.control") {
                await readControl(controller, census: environment.runtime.resources)
                await quit()
            }
            outside.addTask("host.termination") {
                await terminationRequested()
                await stop()
            }
            outside.addTask("host.tasks") {
                await withTrackedTaskGroup(in: time.activity, of: HostTask.self) { group in
                    group.addTask("host.runtime") {
                        if case .held = options.start {
                            await started.wait(since: 0)
                        }
                        if let standing {
                            switch await standing.waitUntilServing(quit: quitRequested) {
                            case .quitting: return .runtime
                            case .started(let plan): await runtime.apply(plan)
                            }
                        }
                        await access.switchTo(ProcessAccess.Episode(runtime: runtime))
                        running.notify()
                        await runtime.run()
                        await access.episodeEnded()
                        return .runtime
                    }
                    if let standing {
                        let signals = environment.signals.incoming()
                        group.addTask("host.standing") {
                            await running.wait(since: 0)
                            if case .switchedOff = await standing.followWhileRunning(signals, runtime: runtime) {
                                await stop()
                            }
                            return .helper
                        }
                        group.addTask("host.stopBound") {
                            await stopRequested.wait(since: 0)
                            do throws(CancellationError) {
                                try await OpenedClock.continuous(of: time).sleep(for: agentStopBound)
                            } catch {
                                return .helper
                            }
                            ending.now(bounded: true)
                        }
                    }
                    if case .app = options.role {
                        group.addTask("host.activation") {
                            await running.wait(since: 0)
                            await runtime.activated()
                            return .helper
                        }
                    }
                    group.addTask("host.reporter") {
                        await reporter.run()
                        return .helper
                    }
                    group.addTask("host.receipts") {
                        await surface.runReceipts()
                        return .helper
                    }
                    if let relay {
                        group.addTask("host.activationRelay") {
                            await relay.run()
                            return .helper
                        }
                    }
                    while let finished = await group.next() {
                        if case .runtime = finished {
                            break
                        }
                    }
                    /* The control reader may sit in a blocking read of standard input that cancellation cannot
                       interrupt, so the process ends here rather than waiting for the groups to drain. */
                    ending.now(bounded: false)
                }
            }
        }
        return EXIT_SUCCESS
    }

    /// The standing of an agent host (PN 1.2.4, agent access 2.3); an app host runs whatever the preferences say.
    private static func standing(of options: HostOptions, environment: HostEnvironment, demand: HostDemand, output: HostOutput) -> HostStanding? {
        switch options.role {
        case .app: nil
        case .agent:
            HostStanding(
                preferences: environment.preferences, registry: environment.registry, platform: environment.platformSignals, demand: demand,
                time: environment.time.source, output: output)
        }
    }

    /// Takes the role's lock: `app.lock` for the app (another app host is refused once its retries on the host's clocks
    /// `time` are spent, `HostTime.appLockRetry`: at once on a manual clock, whose retries no control line could move
    /// yet), `agent.lock` for the agent.
    static func takeRoleLock(_ role: HostRole, paths: FabricPaths, time: HostTime) async throws(HostStartFailure) -> HeldRoleLock {
        let attempt =
            switch role {
            case .app: await RoleLock.acquireApp(paths, retryFor: time.appLockRetry, time: time.source)
            case .agent: await RoleLock.acquireAgent(paths)
            }
        switch attempt {
        case .acquired(let held): return held
        case .heldByAnotherInstance: throw .roleLockHeld
        case .failed(let code): throw .roleLock(errno: code)
        }
    }

    /// The activation relay of a host that routes headless, which writes `agent.sqlite`'s activation requests.
    private static func relay(of options: HostOptions, environment: HostEnvironment, output: HostOutput) -> ActivationRelay? {
        guard case .headless = effectiveRouting(of: options) else {
            return nil
        }
        return ActivationRelay(
            store: environment.agentStore, signals: environment.signals, launcher: HostLauncher(output: output),
            awake: environment.time.source.suspending)
    }

    /// The router's routing: navigation in process, or the relay.
    private static func routing(of options: HostOptions, relay: ActivationRelay?, output: HostOutput) -> ResponseRouting {
        if let relay {
            return .headless(relay)
        }
        return .ui(HostNavigation(output: output))
    }

    /// The routing in force: the flag's, or the role's own.
    private static func effectiveRouting(of options: HostOptions) -> RoutingChoice {
        switch (options.routing, options.role) {
        case (.byRole, .app): .ui
        case (.byRole, .agent): .headless
        case (let chosen, _): chosen
        }
    }

    /// Reads control lines until the end of standard input, each handled in its own child task so a slow command never
    /// holds back the next one (`ControlLoop`, counted in the runtime's census).
    private static func readControl(_ controller: HostController, census: ResourceCensus) async {
        await ControlLoop.run(lines: FileHandle.standardInput.bytes.lines, census: census) { line in
            await controller.handle(line: line)
        }
    }

    /// Returns when the process receives `SIGTERM`: an external wait, which the signal source's handler ends.
    private static func terminationRequested() async {
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        await ExternalWait.wait(on: "host.sigterm") { (resumer: TrackedResumer<Void, Never>) in
            source.setEventHandler { _ = resumer.resume(returning: ()) }
            source.resume()
        }
        source.cancel()
    }
}

/// How the host process ends once its runtime has ended or its stop bound has passed: the system events finish, the
/// role's lock is released, the `exited` event is written and the process exits.
private struct HostExit: Sendable {
    /// The environment whose system events finish.
    let environment: HostEnvironment
    /// The role's lock.
    let roleLock: HeldRoleLock
    /// Where the `exited` event goes.
    let output: HostOutput

    /// Ends the process; `bounded` when the agent's stop bound ended it before every lease had ended.
    func now(bounded: Bool) -> Never {
        environment.events.finish()
        roleLock.release()
        if bounded {
            output.event("exited", JSONObject(members: [JSONObject.Member(key: "bounded", value: true)]))
        } else {
            output.event("exited")
        }
        exit(EXIT_SUCCESS)
    }
}

/// How a child of the host's tracked task group ended.
private enum HostTask: Sendable {
    /// The runtime: every lease ended after a quit.
    case runtime
    /// Anything else.
    case helper
}
