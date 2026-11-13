internal import FabricAgentAccess
internal import FabricCore
internal import FabricJSON
internal import FabricNet
internal import FabricRuntime
internal import FabricStore
internal import Foundation

/// One host from its composition to its end (PN 4.4), on the platform it was composed on (`HostPlatform`): the
/// environment, the role's lock, the production `ProcessRuntime` in the role's behaviour, the role's main-actor parts,
/// the event reporter and the control lines. A `FabricHost` process is one member on the process's platform
/// (`HostProcess`); an in-process rig composes several members over one root, each on a platform of its own.
///
/// The app host holds `app.lock` for its life, as the UI role's instance lock does, so an agent host stands by while
/// it runs; the agent host holds `agent.lock`, the agent singleton's. The host quits (every account yields, every lease
/// ends) on a `quit` line or the end of its lifeline (`quit()`), and on `SIGTERM` (`terminate()`: the app's escalation
/// and the lifeline's polite request). The `ready` event names how the crash-safe files opened (`agent.sqlite`, and
/// `ui.sqlite` in the app), and with `--runtime held` the runtime starts only at the `start` line; a quit releases the
/// hold too, so a held host that is asked to quit runs its already-quitting runtime to its immediate end. An agent
/// host's runtime starts only while its standing serves (background delivery wanted, or agent access on), under the
/// plan of `ServingStanding`, and the host quits when a plan says stop while it runs (`HostStanding`); a quit during
/// that dormancy ends without running the runtime. An agent host stops as the agent role does on launchd's `SIGTERM`
/// (PN 1.2.4, backbone 3.3): on `terminate()` or a switch-off it quits and ends at most `agentStopBound` later on the
/// host's continuous clock (on a manual clock, once a test advances it that far) even when a lease has not ended by
/// then, with the `exited` event's `bounded: true`. An agent host that only observes an account the app owns quits
/// without that bound: its account's standby on `app.lock` ends at the quit (CR-W12-114). Responses and receipts reach the accounts through the host's `ProcessAccess` (agent access
/// 2.6), the object the agent role builds: idle over a runtime that is never run until the host's runtime starts, then
/// switched to it. An app host is activated once its runtime starts, as the UI role is when it launches (PN 1.8.1).
/// Every task of the host but the lifeline's (the control reader and the `SIGTERM` wait of a process) is a tracked task
/// of the host's activity (backbone 3.7), so on a manual clock the host's quiescence covers the runtime, the reporter,
/// the receipt gate, the standing and the relay.
///
/// ```swift
/// let member = try await HostMember.start(options, platform: platform, output: output, wire: wire)
/// let run = time.activity.root("rig.member") { await member.run() }
/// await member.controller.handle(line: #"{"id": 1, "cmd": "status"}"#)
/// await member.quit()
/// #expect(await run.value == .quit)
/// ```
final class HostMember: Sendable {
    /// How long an agent host's launchd-style stop may take before the host ends (backbone 3.3: at most 5 s).
    static let agentStopBound = Duration.seconds(5)

    /// The environment, on the member's platform.
    let environment: HostEnvironment
    /// The runtime.
    let runtime: ProcessRuntime
    /// Carries out the control lines.
    let controller: HostController
    /// Counts the control lines read from the lifeline and answered.
    let controlLoop: ControlLoop
    /// The role's lock, released when the host ends.
    private let roleLock: HeldRoleLock
    /// Where events go.
    private let output: HostOutput
    /// The accounts responses and receipts reach.
    private let access: ProcessAccess
    /// The role's main-actor parts.
    private let surface: HostSurface
    /// The agent host's standing; absent in an app host.
    private let standing: HostStanding?
    /// The event reporter.
    private let reporter: HostReporter
    /// The activation relay of a host that routes headless.
    private let relay: ActivationRelay?
    /// The `start` line, or a quit, released a held runtime.
    private let started: WakeSignal
    /// A quit was asked for.
    private let quitRequested: WakeSignal
    /// The runtime started running.
    private let running = WakeSignal()
    /// An agent host was asked to stop, which starts its stop bound.
    private let stopRequested: WakeSignal
    /// The demanded accounts its standing reads (`setAccessDemand`, or agent access's `AccessDemand`).
    private let demand: HostDemand
    /// The agent-access server once composed, for the probes and answers that read it.
    private let serving: HostAccessServing

    /// Composes the host of `options` on `platform`, its requests going out through the transport `wire` makes (the
    /// system's URL loading in a process, an in-process homeserver's transport in a test), takes the role's lock and
    /// writes `ready`. Throws when the root, a store, the lock or the runtime cannot be had; nothing is left held then.
    static func start(
        _ options: HostOptions, platform: HostPlatform, output: HostOutput,
        wire: @Sendable (ResourceCensus) -> any HTTPTransport = { systemTransport(appVersion: "fabric-host", census: $0) }
    ) async throws(HostStartFailure) -> HostMember {
        let environment = try await HostEnvironment.build(options, platform: platform, output: output, wire: wire)
        let roleLock = try await takeRoleLock(options.role, paths: options.paths, time: environment.time)
        let runtime: ProcessRuntime
        let spare: ProcessRuntime
        do {
            runtime = try ProcessRuntime(environment: environment.runtime, agentStatus: environment.agentStatus, logouts: environment.logouts)
            spare = try ProcessRuntime(environment: environment.runtime, agentStatus: environment.agentStatus, logouts: environment.logouts)
        } catch {
            roleLock.release()
            throw .composition(error)
        }
        let member = await HostMember(environment: environment, runtime: runtime, spare: spare, roleLock: roleLock, output: output)
        output.event(
            "ready",
            JSONObject(members: [
                JSONObject.Member(key: "role", value: .string(options.role.name)),
                JSONObject.Member(key: "pid", value: .number(JSONNumber(Int64(platform.process.pid)))),
                JSONObject.Member(key: "agentStatus", value: .string(environment.agentStatusOpening.name)),
                JSONObject.Member(key: "uiState", value: .string(environment.uiState?.opening.name ?? "none")),
                JSONObject.Member(key: "storeSyncs", value: .string(options.storeSyncs == .declared ? "declared" : "skipped")),
            ]))
        return member
    }

    /// A member over its composed parts; `spare` is the runtime `ProcessAccess` stands on until the host's runs.
    private init(environment: HostEnvironment, runtime: ProcessRuntime, spare: ProcessRuntime, roleLock: HeldRoleLock, output: HostOutput) async {
        let options = environment.options
        self.environment = environment
        self.runtime = runtime
        self.roleLock = roleLock
        self.output = output
        let relay = Self.relay(of: options, environment: environment, output: output)
        self.relay = relay
        let access = ProcessAccess(initial: spare)
        self.access = access
        let surface = await HostSurface(
            routing: Self.routing(of: options, relay: relay, output: output), accounts: access, role: options.role, idle: environment.idle,
            time: environment.time.source, output: output)
        self.surface = surface
        let started = WakeSignal()
        let quitRequested = WakeSignal()
        let stopRequested = WakeSignal()
        self.started = started
        self.quitRequested = quitRequested
        self.stopRequested = stopRequested
        let demand = HostDemand()
        self.demand = demand
        let standing = Self.standing(of: options, environment: environment, demand: demand, output: output)
        self.standing = standing
        let quit = Self.quitting(runtime: runtime, quitRequested: quitRequested, started: started)
        let serving = HostAccessServing()
        self.serving = serving
        controller = HostController(
            environment: environment, runtime: runtime, access: access, output: output, surface: surface, quit: quit, start: { started.notify() }, demand: demand,
            standing: standing, serving: serving)
        controlLoop = ControlLoop(census: environment.runtime.resources)
        reporter = await HostReporter.open(coordinator: runtime.coordinator, board: environment.runtime.board, output: output)
    }

    /// Asks the host to quit, as a `quit` line or the end of a process's standard input does: every account yields and
    /// the run ends once every lease ended.
    func quit() async {
        await Self.quitting(runtime: runtime, quitRequested: quitRequested, started: started)()
    }

    /// Asks the host to stop, as `SIGTERM` does a process: it quits, and an agent host ends at most `agentStopBound`
    /// later on its continuous clock even when a lease has not ended by then.
    func terminate() async {
        if case .agent = environment.options.role {
            stopRequested.notify()
        }
        await quit()
    }

    /// Runs the host until it ends; answers how it ended. On `standardStreams` the control lines come from standard
    /// input, `SIGTERM` terminates the host and the process exits once the host ended, so the call never returns. On
    /// `inProcess` the call returns once the host ended, its remaining tasks were cancelled and every one of them ended,
    /// its system events finished, its role lock was released and `exited` was written.
    func run() async -> HostEnding {
        switch environment.platform.lifeline {
        case .standardStreams:
            /* The control lines and SIGTERM are the outside world, read in untracked tasks as a test drives a manual
               clock from one: a line's handler may advance the clocks or await quiescence, which a tracked task cannot. */
            await withTrackedTaskGroup(in: .untracked, of: Void.self) { outside in
                outside.addTask("host.control") {
                    await self.controlLoop.run(lines: FileHandle.standardInput.bytes.lines) { line in
                        await self.controller.handle(line: line)
                    }
                    await self.quit()
                }
                outside.addTask("host.termination") {
                    await Self.terminationRequested()
                    await self.terminate()
                }
                outside.addTask("host.tasks") {
                    /* The control reader may sit in a blocking read of standard input that cancellation cannot
                       interrupt, so the process ends as soon as the host ended rather than waiting for the groups to
                       drain. */
                    _ = await self.runTasks { ending in
                        self.finish(ending)
                        exit(EXIT_SUCCESS)
                    }
                }
            }
            return .quit
        case .inProcess:
            let ending = await runTasks { _ in }
            finish(ending)
            return ending
        }
    }

    /// Runs the host's tracked tasks until the runtime ended (every lease ended after a quit) or an agent's stop bound
    /// passed; hands the ending to `ended` before the remaining tasks are cancelled, then answers it once they ended.
    private func runTasks(_ ended: @escaping @Sendable (HostEnding) -> Void) async -> HostEnding {
        let options = environment.options
        let time = environment.time.source
        let runtime = runtime
        let standing = standing
        let access = access
        let started = started
        let quitRequested = quitRequested
        let running = running
        let stopRequested = stopRequested
        let reporter = reporter
        let surface = surface
        let relay = relay
        let stop: @Sendable () async -> Void = { await self.terminate() }
        return await withTrackedTaskGroup(in: time.activity, of: HostTask.self) { group in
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
                let incoming = self.environment.signals.incoming()
                group.addTask("host.standing") {
                    await running.wait(since: 0)
                    if case .switchedOff = await standing.followWhileRunning(incoming, runtime: runtime) {
                        await stop()
                    }
                    return .helper
                }
                group.addTask("host.stopBound") {
                    await stopRequested.wait(since: 0)
                    do throws(CancellationError) {
                        try await OpenedClock.continuous(of: time).sleep(for: Self.agentStopBound)
                    } catch {
                        return .helper
                    }
                    return .stopBound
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
            if case .on(let port, let rates, let catalog) = options.agentAccess {
                let environment = environment
                let demand = demand
                let output = output
                let serving = serving
                let seeded = options.seededFault
                group.addTask("host.agentAccess") {
                    do {
                        try await SeededFault.seed(seeded, into: environment.paths, profile: environment.runtime.role.connectionProfile)
                    } catch {
                        output.event("accessFailed", ["reason": .string("seeded fault: \(error)")])
                        return .helper
                    }
                    await HostAgentAccessServer.run(
                        port: port, listening: environment.platform.accessListening, rates: rates, catalog: SeededFault.entries(of: catalog, seeding: seeded),
                        listPageSize: catalog.listPageSize, environment: environment, access: access, demand: demand, serving: serving, output: output)
                    return .helper
                }
            }
            var ending = HostEnding.quit
            ending: while let finished = await group.next() {
                switch finished {
                case .runtime:
                    ending = .quit
                    break ending
                case .stopBound:
                    ending = .bounded
                    break ending
                case .helper:
                    continue
                }
            }
            ended(ending)
            group.cancelAll()
            return ending
        }
    }

    /// The host's end: the system events finish, the role's lock is released and `exited` is written, with
    /// `bounded: true` when the agent's stop bound ended it before every lease had ended.
    private func finish(_ ending: HostEnding) {
        environment.events.finish()
        roleLock.release()
        switch ending {
        case .bounded: output.event("exited", JSONObject(members: [JSONObject.Member(key: "bounded", value: true)]))
        case .quit: output.event("exited")
        }
    }

    /// The quit of a host: the hold of `--runtime held` is released and every account yields.
    private static func quitting(runtime: ProcessRuntime, quitRequested: WakeSignal, started: WakeSignal) -> @Sendable () async -> Void {
        {
            quitRequested.notify()
            await runtime.quit(.terminating)
            started.notify()
        }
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
            store: environment.agentStore, signals: environment.signals, launcher: HostLauncher(output: output), time: environment.time.source)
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

/// How a host ended.
enum HostEnding: Sendable, Equatable {
    /// The runtime ended: every lease ended after a quit.
    case quit
    /// An agent's stop bound passed before every lease had ended.
    case bounded
}

/// How a child of the host's tracked task group ended.
private enum HostTask: Sendable {
    /// The runtime: every lease ended after a quit.
    case runtime
    /// The agent's stop bound passed.
    case stopBound
    /// Anything else.
    case helper
}
