internal import AppKit
internal import FabricAgentAccess
internal import FabricCore
internal import FabricNotify
internal import FabricPlatform
internal import FabricRuntime
internal import FabricStore
internal import os

/// The headless role of the one `Fabric` executable (PN 1.2.4, 1.2.5; backbone 1.4.1): `main.swift` calls `run()` when
/// launchd starts the bundle with `LaunchRole.agentArgument`, and it never returns.
///
/// It creates `NSApplication.shared`, sets activation policy `.prohibited` before `finishLaunching` (no Dock tile,
/// switcher entry, window or menu bar, F-PN23), installs `AgentDelegate` and the `SIGTERM` source, and runs the main run
/// loop. Its one task root composes the process (stores, presenter, signals; nothing creates an account or logs in),
/// installs the notification response router as the presenter's delegate (responses route through `ActivationRelay`),
/// and runs the lifecycle with its event sources as children: the platform's and this process's signals
/// (`accountsChanged`, `agentStatusChanged`), the bundle's `Info.plist` on disk and the relay; each episode's runtime
/// reports its safety passes to the same event feed, which reads the disk build again on that wakeup (PN 1.4). The stop
/// bound (`StopBound.guarding`) runs beside all of it from before composition, so a `SIGTERM` or AppKit quit that
/// arrives while the stores open still ends the process 5 s later. When the lifecycle ends (a stray second instance,
/// `SIGTERM`, an update on disk) the process calls `_exit(0)`; launchd's `KeepAlive` restarts it when it should. A process outside an assembled bundle (no
/// `FabricBuildID`) logs a fault and exits with `EX_CONFIG` before touching any data root.
///
/// This is the role's composition root for time (docs/TESTING.md 2): it chooses `TimeSource.system` once, and every
/// timer of the role (relay, startup bounds, runtime, stop bound) takes it from `AgentLaunchOptions.time`.
///
/// The closure of this library excludes every UI, media and WebRTC target (backbone G3), so no code reachable from
/// here can name one; dyld still maps them, which PN-P7 bounds.
///
/// This file is a task root of backbone 6.4 (lint L8): AppKit's run loop is entered synchronously, so the agent's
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
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let events = AgentEventFeed()
        let activations = ActivationFeed()
        let termination = TerminationSignal(feed: events)
        let delegate = AgentDelegate(events: events, activations: activations)
        application.delegate = delegate
        let options = AgentLaunchOptions.read(bundle: .main, environment: ProcessInfo.processInfo.environment, time: .system)
        let bound = StopBound(time: options.time, exit: ImmediateProcessExit())
        Task {
            let status = await bound.guarding(events.stopRequests, in: options.time.activity) {
                await AgentMain.run(options: options, events: events, activations: activations)
            }
            withExtendedLifetime(termination) {}
            _exit(status)
        }
        application.run()
        withExtendedLifetime(delegate) {}
        _exit(EXIT_SUCCESS)
    }
}

/// The agent's structured work, from composition to the lifecycle's end.
enum AgentMain {
    /// Composes the process and runs the lifecycle; returns the exit status.
    @MainActor
    static func run(options: AgentLaunchOptions, events: AgentEventFeed, activations: ActivationFeed) async -> Int32 {
        let process: AgentProcess
        let runtimes: AgentRuntimes
        do {
            process = try await AgentProcess.compose(options: options, bundle: .main)
            runtimes = try AgentRuntimes(process: process, safetyPasses: events)
        } catch {
            Log.launch.fault("the headless role could not be composed: \(String(describing: error), privacy: .public)")
            return EX_CONFIG
        }
        let relay = ActivationRelay(store: process.agentStore, signals: process.signals, launcher: ApplicationLauncher(time: options.time), time: options.time)
        let router = NotificationResponseRouter(
            routing: .headless(relay), resolver: StoreDestinationResolver(readers: runtimes.accounts), submitters: runtimes.accounts)
        await process.presenter.registerCategories(vocabulary: .base)
        await process.presenter.install(NotificationResponseDelegate(router: router))
        let lifecycle = AgentLifecycle(parts: process.lifecycleParts(runtimes: runtimes))
        let access = await AgentAccessComposition.service(process: process, runtimes: runtimes, events: events, options: options)
        await withTrackedTaskGroup(in: options.time.activity, of: AgentExit?.self) { group in
            group.addTask("agent.relay") { await relay.run(); return nil }
            group.addTask("agent.activations") { await forwardActivations(activations, to: relay); return nil }
            group.addTask("agent.platformSignals") { await forwardSignals(process.platformSignals.incoming(), to: events); return nil }
            group.addTask("agent.signals") { await forwardSignals(process.signals.incoming(), to: events); return nil }
            group.addTask("agent.diskWatch") { await forwardDiskChanges(process.builds.changes(), to: events); return nil }
            group.addTask("agent.lifecycle") { await lifecycle.run(events.events) }
            if let access {
                group.addTask("agent.access") { await access.run(); return nil }
            }
            while let finished = await group.next() {
                if let exit = finished {
                    Log.launch.notice("the headless role ends: \(String(describing: exit), privacy: .public)")
                    /* The relay and the forwarders wait on streams and timers that need not end promptly, so the
                       process ends here rather than waiting for the group to drain. */
                    _exit(EXIT_SUCCESS)
                }
            }
        }
        return EXIT_SUCCESS
    }

    /// Re-reads the standing on every signal that may change it.
    private static func forwardSignals(_ signals: TrackedStream<ProcessSignal>, to events: AgentEventFeed) async {
        for await signal in signals {
            switch signal {
            case .accountsChanged, .agentStatusChanged:
                events.send(.standingMayHaveChanged)
            case .storeCommitted, .ownershipReleased, .commandsSubmitted, .yieldRequested, .activationRequested, .sealingAccessRequested,
                .logExportRequested, .agentAccessChanged:
                break
            }
        }
    }

    /// Checks the disk build on every change of the bundle's `Info.plist`.
    private static func forwardDiskChanges(_ changes: TrackedStream<DiskBuildChange>, to events: AgentEventFeed) async {
        for await _ in changes {
            events.send(.diskChanged)
        }
    }

    /// Hands each activation the delegate received to the relay.
    private static func forwardActivations(_ activations: ActivationFeed, to relay: ActivationRelay) async {
        for await target in activations.targets {
            await relay.relay(target)
        }
    }
}
