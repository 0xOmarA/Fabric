internal import Foundation
internal import FabricAgentAccess
internal import FabricCore
internal import FabricNotify
internal import FabricPlatform
internal import FabricRuntime
internal import FabricSearch
internal import FabricStore
internal import Synchronization
internal import os

/// The headless role of the one `Fabric` executable (PN 1.2.4, 1.2.5; backbone 1.4.1): `main.swift` calls `run()` when
/// launchd starts the bundle with `LaunchRole.agentArgument`, and it never returns.
///
/// It never creates `NSApplication`: an application object would make the process an instance of the bundle that
/// LaunchServices counts as Fabric running, so a Finder or Dock open would be handed to it and the Dock tile that open
/// made would stay shown as running after the app quits, for as long as the agent runs (row A14). Without one, the
/// process has no Dock tile, switcher entry, window or menu bar, macOS never activates it, a Finder or Dock open starts
/// the UI role itself, and a quit addressed to Fabric reaches only the UI role; the end of the session reaches it as
/// launchd's `SIGTERM`. It installs the `SIGTERM` source and runs the main run loop (`CFRunLoopRun`, which also runs the
/// main queue and the distributed notifications the signals arrive by). Its one task root composes the process (stores,
/// presenter, signals; nothing creates an account or logs in),
/// installs the notification response router as the presenter's delegate (responses route through `ActivationRelay`),
/// and runs the lifecycle with its event sources as children (`AgentTasks`): the platform's and this process's signals
/// (`accountsChanged`, `agentStatusChanged`; `StandingSignals`, subscribed before the lifecycle starts), the bundle's
/// `Info.plist` on disk, the relay and, once composed, agent access's server (agent access 2.1); each episode's runtime
/// reports its safety passes to the same event feed, which reads the disk build again on that wakeup (PN 1.4). The stop
/// bound (`StopBound.guarding`) runs beside all of it from before composition, so a `SIGTERM` that arrives while the
/// stores open still ends the process 5 s later. When the lifecycle ends (a stray second instance,
/// `SIGTERM`, an update on disk) the process calls `_exit(0)`; launchd's `KeepAlive` restarts it when it should. A process outside an assembled bundle (no
/// `FabricBuildID`) logs a fault and exits with `EX_CONFIG` before touching any data root.
///
/// This is the role's composition root for time (docs/TESTING.md 2): it chooses `TimeSource.system` once, and every
/// timer of the role (relay, startup bounds, runtime, stop bound) takes it from `AgentLaunchOptions.time`.
///
/// The closure of this library excludes every UI, media and WebRTC target (backbone G3), so no code reachable from
/// here can name one; dyld still maps them, which PN-P7 bounds.
///
/// This file is a task root of backbone 6.4 (lint L8): the main run loop is entered synchronously, so the agent's
/// structured work hangs off the one task started here, which owns every other task of the role.
///
/// ```swift
/// switch LaunchRole.select(CommandLine.arguments) {
/// case .agent: AgentRole.run()
/// case .app: AppRole.run()
/// }
/// ```
package enum AgentRole {
    /// Runs the headless role until the process exits.
    @MainActor
    package static func run() -> Never {
        TestCrashFile.installInTestsChannel()
        let options: AgentLaunchOptions
        do {
            options = try AgentLaunchOptions.read(
                bundle: .main, environment: ProcessInfo.processInfo.environment, time: .system, searchPreference: SearchEngineChoice.launchChoice(clearing: .standard))
        } catch {
            SuiteIsolation.refuse(error)
        }
        let composition = AgentComposition()
        let termination = TerminationSignal(feed: composition.events)
        let bound = StopBound(time: options.time, exit: ImmediateProcessExit())
        Task {
            let status = await bound.guarding(composition.events.stopRequests, in: options.time.activity) {
                let updateSession: UpdateSession?
                let updateLease: UpdateSession.Lease?
                do {
                    updateSession = try UpdateSession.read(data: options.paths().root, time: options.time)
                    switch updateSession?.mode {
                    case .coordinate:
                        try await updateSession?.coordinate()
                        return EXIT_SUCCESS
                    case .preferences:
                        try await updateSession?.configurePreferences()
                        return EXIT_SUCCESS
                    case .pairWorker:
                        try await updateSession?.pairWorker()
                        return EXIT_SUCCESS
                    case .probe:
                        try updateSession?.probe()
                        return EXIT_SUCCESS
                    case .role:
                        updateLease = try await updateSession?.awaitAdmission(.worker)
                        guard updateLease != nil else { return EXIT_SUCCESS }
                    case nil:
                        updateLease = nil
                    }
                } catch {
                    Log.launch.fault("software update gate refused worker launch: \(cases: error)")
                    return EX_CONFIG
                }
                let system: AgentSystem
                do {
                    system = try AgentSystem.production(options: options, bundle: .main)
                } catch {
                    Log.launch.fault("the headless role could not be composed: \(cases: error)")
                    return EX_CONFIG
                }
                let result = await AgentMain.run(system: system, events: composition.events, scheduleUpdates: true, updateSession: updateSession)
                withExtendedLifetime(updateLease) {}
                return result
            }
            withExtendedLifetime(termination) {}
            _exit(status)
        }
        CFRunLoopRun()
        _exit(EXIT_SUCCESS)
    }
}

/// The headless role's composition root (backbone 10.3; PN 1.2.4), as `AppComposition` is the app role's: the event
/// feed the `SIGTERM` source feeds, and `run(_:)`, which composes the process over an
/// `AgentSystem` and runs the lifecycle with every companion. `AgentRole.run()` builds it over the running bundle; a
/// test builds it over its own system and ends it with `stop()`, so everything above the system is what ships.
///
/// ```swift
/// let composition = AgentComposition()
/// let status = await composition.run(try AgentSystem.production(options: options, bundle: .main))
/// ```
package final class AgentComposition: Sendable {
    /// The lifecycle's events: signals, `SIGTERM`, the disk build.
    package let events = AgentEventFeed()

    /// A composition not run yet.
    package init() {}

    /// Composes the process over `system` and runs the lifecycle until it ends; the exit status.
    @MainActor
    package func run(_ system: AgentSystem) async -> Int32 {
        await AgentMain.run(system: system, events: events)
    }

    /// Asks the role to stop from inside the process (a test's end): the lifecycle stops its episode and ends.
    package func stop() {
        events.requestStop(.composition)
    }
}

/// The agent's structured work, from composition to the lifecycle's end.
enum AgentMain {
    /// Composes the process over `system` and runs the lifecycle; returns the exit status.
    ///
    /// The standing signals are subscribed right after composition (`StandingSignals`), before `AgentTasks.run` starts
    /// the lifecycle and so before its first read of the standing (backbone 2.5, CR-W13-146 item 4).
    ///
    /// `agent.lock` is taken first: a second instance (launchd starting the new build while the old agent still finishes
    /// during a re-registration) writes nothing and listens to nothing. Composing deletes the activation requests and
    /// the role's tasks start the relay and the agent-access listener, so a second instance that did those before the
    /// lifecycle's own lock step could delete the pending activations of the instance that runs, and a notification
    /// click would open Fabric without its conversation (U-C-6).
    @MainActor
    static func run(
        system: AgentSystem, events: AgentEventFeed, scheduleUpdates: Bool = false, updateSession: UpdateSession? = nil
    ) async -> Int32 {
        let options = system.options
        let lock: AgentRoleLock
        do {
            lock = AgentRoleLock(paths: try options.paths())
        } catch {
            Log.launch.fault("the headless role found no data root: \(cases: error)")
            return EX_CONFIG
        }
        switch await lock.take() {
        case .acquired:
            break
        case .heldByAnotherInstance:
            Log.launch.notice("another agent instance holds agent.lock; this instance exits before it opens anything")
            return EXIT_SUCCESS
        case .failed(let failure):
            Log.launch.fault("agent.lock could not be taken: \(cases: failure)")
            return EXIT_SUCCESS
        }
        let process: AgentProcess
        let runtimes: AgentRuntimes
        do {
            process = try await AgentProcess.compose(system: system)
            runtimes = try AgentRuntimes(process: process, safetyPasses: events)
        } catch {
            Log.launch.fault("the headless role could not be composed: \(cases: error)")
            return EX_CONFIG
        }
        let signals = StandingSignals(own: process.signals, platform: process.platformSignals)
        let relay = ActivationRelay(store: process.agentStore, signals: process.signals, launcher: system.launcher, time: options.time)
        let router = NotificationResponseRouter(
            routing: .headless(relay), resolver: StoreDestinationResolver(readers: runtimes.accounts), submitters: runtimes.accounts)
        // The center holds its delegate weakly: the role keeps it for its whole life, or a banner's click or Reply
        // macOS hands to this process would be answered with nothing done (E4, E5).
        let responses = NotificationResponseDelegate(router: router)
        await system.responses.install(responses)
        let lifecycle = AgentLifecycle(parts: process.lifecycleParts(runtimes: runtimes, lock: lock))
        let access = await AgentAccessComposition.service(process: process, runtimes: runtimes, events: events)
        var companions = companions(process: process, system: system, relay: relay, events: events)
        if scheduleUpdates, let updates = updateSession.flatMap({ $0.canSchedule ? try? $0.coordinator() : nil })
            ?? UpdateCoordinator.production(root: process.paths.root, time: options.time) {
            companions.append(AgentCompanion("agent.updates") {
                await updates.schedule(role: .worker, authorized: {
                    guard await lifecycle.currentPhase != .launching else { return false }
                    return await system.registration.status() == .enabled
                })
            })
        }
        let drain = WorkerUpdateDrain()
        if let updateSession {
            companions.append(AgentCompanion("agent.updateSession") {
                let clock = OpenedClock.continuous(of: options.time)
                while !Task.isCancelled {
                    if case .reported(let status) = try? await process.agentStore.status(),
                       status.build == system.builds.running, status.diskBuild == status.build, status.pid == getpid(),
                       status.phase != .known(.launching), status.phase != .known(.stopping),
                       await system.registration.status() == .enabled { break }
                    do { try await clock.sleep(for: .milliseconds(100)) }
                    catch { return }
                }
                guard !Task.isCancelled else { return }
                await updateSession.observe(.worker) { transaction in
                    drain.record(transaction)
                    events.requestStop(.composition)
                    return true
                }
            })
        }
        if let access {
            companions.append(AgentCompanion("agent.access") { await access.run() })
        }
        await AgentTasks.run(lifecycle, events: events, signals: signals, beside: companions, in: options.time.activity) { exit in
            if exit == .terminated, let updateSession, let transaction = drain.transaction {
                updateSession.acknowledge(.worker, transaction: transaction)
            }
            Log.launch.notice("the headless role ends: \(cases: exit)")
            /* The relay and the forwarders wait on streams and timers that need not end promptly, so the process ends
               here rather than waiting for the group to drain (`ImmediateProcessExit`); a system whose exit returns
               (a test) has the role's tasks cancelled and waited for instead. */
            system.exit.exit()
        }
        withExtendedLifetime(responses) {}
        return EXIT_SUCCESS
    }

    /// The children the role runs beside its lifecycle, agent access's server aside: the activation relay, the disk
    /// watch, and the log-export responder. Every subscription is made here, before the role's tasks start.
    static func companions(process: AgentProcess, system: AgentSystem, relay: ActivationRelay, events: AgentEventFeed) -> [AgentCompanion] {
        [
            AgentCompanion("agent.relay") { await relay.run() },
            AgentCompanion("agent.diskWatch") { await forwardDiskChanges(system.builds.changes(), to: events) },
            logExport(process: process, system: system),
        ]
    }

    /// The companion that answers the app's "Export Logs…" for a user who is not an administrator (PN 1.14): it writes
    /// the agent's own entries (`system.logs`) into the data root's exchange folder for each request another process
    /// signals on the platform.
    private static func logExport(process: AgentProcess, system: AgentSystem) -> AgentCompanion {
        let responder = AgentLogExportResponder(folder: LogExportFolder(paths: process.paths), source: system.logs, signals: process.platformSignals)
        return AgentCompanion("agent.logExport") { await responder.run() }
    }

    /// Checks the disk build on every change of the bundle's `Info.plist`.
    private static func forwardDiskChanges(_ changes: TrackedStream<DiskBuildChange>, to events: AgentEventFeed) async {
        for await _ in changes {
            events.send(.diskChanged)
        }
    }

}


private final class WorkerUpdateDrain: Sendable {
    private let pending = Mutex<UUID?>(nil)

    var transaction: UUID? { pending.withLock { $0 } }
    func record(_ transaction: UUID) { pending.withLock { $0 = transaction } }
}
