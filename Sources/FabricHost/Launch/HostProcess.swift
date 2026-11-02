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
/// `agentStopBound` later even when a lease has not ended by then (an account standing by on `app.lock` waits in a
/// lock call that only the app's quit ends), with the `exited` event's `bounded: true`. Responses and receipts reach the
/// accounts through the host's `ProcessAccess` (agent access 2.6), the object the agent role builds: idle over a runtime
/// that is never run until the host's runtime starts, then switched to it. An app host is activated once
/// its runtime starts, as the UI role is when it launches (PN 1.8.1: the permission is read, and asked for while
/// `notDetermined`).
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
            roleLock = try await takeRoleLock(options.role, paths: options.paths)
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
        await withTaskGroup(of: HostTask.self) { group in
            group.addTask {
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
                group.addTask {
                    await running.wait(since: 0)
                    if case .switchedOff = await standing.followWhileRunning(signals, runtime: runtime) {
                        await stop()
                    }
                    return .helper
                }
                group.addTask {
                    await stopRequested.wait(since: 0)
                    do {
                        try await Task.sleep(for: agentStopBound)
                    } catch {
                        return .helper
                    }
                    environment.events.finish()
                    roleLock.release()
                    output.event("exited", JSONObject(members: [JSONObject.Member(key: "bounded", value: true)]))
                    exit(EXIT_SUCCESS)
                }
            }
            if case .app = options.role {
                group.addTask {
                    await running.wait(since: 0)
                    await runtime.activated()
                    return .helper
                }
            }
            group.addTask {
                await reporter.run()
                return .helper
            }
            group.addTask {
                await readControl(controller)
                await quit()
                return .helper
            }
            group.addTask {
                await terminationRequested()
                await stop()
                return .helper
            }
            group.addTask {
                await surface.runReceipts()
                return .helper
            }
            if let relay {
                group.addTask {
                    await relay.run()
                    return .helper
                }
            }
            while let finished = await group.next() {
                if case .runtime = finished {
                    break
                }
            }
            environment.events.finish()
            roleLock.release()
            output.event("exited")
            /* The control reader may sit in a blocking read of standard input that cancellation cannot interrupt, so
               the process ends here rather than waiting for the group to drain. */
            exit(EXIT_SUCCESS)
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
                clock: environment.time.continuous, output: output)
        }
    }

    /// Takes the role's lock: `app.lock` for the app (another app host is refused), `agent.lock` for the agent.
    private static func takeRoleLock(_ role: HostRole, paths: FabricPaths) async throws(HostStartFailure) -> HeldRoleLock {
        let attempt =
            switch role {
            case .app: await RoleLock.acquireApp(paths, retryFor: .seconds(5))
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
            store: environment.agentStore, signals: environment.signals, launcher: HostLauncher(output: output), awake: environment.time.suspending)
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

    /// Reads control lines until the end of standard input, handling each in its own child task so a slow command
    /// never holds back the next one.
    ///
    /// The group is a discarding one: a child that has ended is freed at once. A plain task group keeps every ended
    /// child until it is awaited, and this loop never awaits one, so each line left about 2.9 KB of live heap behind
    /// for the host's whole life, which PN-S28c's two-hour soak read as time-driven growth (PN 4.4; BB CR-W13-14).
    private static func readControl(_ controller: HostController) async {
        await withDiscardingTaskGroup { group in
            do {
                for try await line in FileHandle.standardInput.bytes.lines where !line.isEmpty {
                    group.addTask { await controller.handle(line: line) }
                }
            } catch {
                return
            }
        }
    }

    /// Returns when the process receives `SIGTERM`.
    private static func terminationRequested() async {
        let (requests, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        signal(SIGTERM, SIG_IGN)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler { continuation.yield() }
        source.resume()
        for await _ in requests {
            break
        }
        source.cancel()
    }
}

/// How a child of the host's task group ended.
private enum HostTask: Sendable {
    /// The runtime: every lease ended after a quit.
    case runtime
    /// Anything else.
    case helper
}
