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
/// lifeline) runs its already-quitting runtime to its immediate end and exits.
enum HostProcess {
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
        let surface = await HostSurface(
            routing: routing(of: options, relay: relay, output: output), accounts: runtime.accounts, role: options.role, idle: environment.idle,
            time: environment.time.source, output: output)
        let started = WakeSignal()
        let quit: @Sendable () async -> Void = {
            await runtime.quit(.terminating)
            started.notify()
        }
        let controller = HostController(
            environment: environment, runtime: runtime, output: output, surface: surface, quit: quit, start: { started.notify() })
        let reporter = HostReporter(coordinator: runtime.coordinator, board: environment.runtime.board, output: output)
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
                await runtime.run()
                return .runtime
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
                await quit()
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
    private static func readControl(_ controller: HostController) async {
        await withTaskGroup(of: Void.self) { group in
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
