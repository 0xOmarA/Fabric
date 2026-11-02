internal import AppKit
internal import FabricCore
internal import FabricPlatform
internal import FabricRuntime
internal import Synchronization
internal import os

/// The app role of the one `Fabric` executable (ES 1.9; PN 1.8.7, 1.13; backbone 1.4.1): `main.swift` calls `run()`
/// when no role argument is present, and it never returns.
///
/// Before `finishLaunching`, in order: the activation policy `.accessory` (no Dock tile, menu bar or switcher entry yet,
/// able to yield activation); the test-suite settings of a suite bundle; `app.lock` with a 500 ms retry. A process that
/// finds the lock held is the activator of PN 1.8.7: it yields activation to the running UI, posts
/// `activationRequested` and exits without creating a window, never having been a regular application. The process
/// that holds the lock switches to `.regular` (its Dock tile appears exactly once), installs the notification response
/// router as the notification center's delegate, and runs AppKit's run loop; `applicationWillFinishLaunching` builds
/// the menu and the window shell, and the role's one task composes the process and draws the first frame from the
/// store before the runtime starts (`AppComposition`). The `--activation <seq>` argument of a launch by the headless
/// role's relay names the request row the queue reads at window-ready (PN 1.8.7 step 4).
///
/// This file is a task root of backbone 6.4 (lint L8): AppKit's run loop is entered synchronously, so the role's
/// structured work hangs off the one task started here, and the two waits that must finish before `finishLaunching`
/// (the lock, the delegate) run on detached tasks this file owns.
///
/// ```swift
/// switch LaunchRole.select(CommandLine.arguments) {
/// case .agent: AgentRole.run()
/// case .app: AppRole.run()
/// }
/// ```
package enum AppRole {
    /// How long the role waits for `app.lock` before `finishLaunching`, beyond the lock's own 500 ms retry.
    static let lockWait: Duration = .seconds(5)
    /// How long it waits for the notification delegate to be installed.
    static let delegateWait: Duration = .seconds(2)

    /// Runs the app role until the process exits.
    @MainActor
    package static func run() -> Never {
        let interval = Signposts.begin(.launchFirstFrame)
        let application = NSApplication.shared
        _ = application.setActivationPolicy(.accessory)
        let arguments = CommandLine.arguments
        let options = AppLaunchOptions.read(bundle: .main, arguments: arguments, environment: ProcessInfo.processInfo.environment)
        let recording = recording(of: options)
        if let selfTest = SelfTest(options.selfTest) {
            runAndExit(selfTest, recording: recording)
        }
        let paths: FabricPaths
        do {
            paths = try options.paths()
        } catch {
            Log.launch.fault("the app role found no data root: \(String(describing: error), privacy: .public)")
            exit(EX_CONFIG)
        }
        let attempt = BlockingWait.value(within: lockWait, orElse: RoleLockAttempt.failed(errno: ETIMEDOUT)) {
            await RoleLockTaker().takeAppLock(paths)
        }
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: application, yielder: ApplicationLauncher(), signals: DistributedProcessSignals(),
            recording: recording
        ) { lock in
            InterfaceLaunch(lock: lock)
        }
        switch start {
        case .activator:
            exit(EXIT_SUCCESS)
        case .lockUnavailable:
            exit(EX_CANTCREAT)
        case .interface(let launch):
            runInterface(application: application, options: options, arguments: arguments, recording: recording, interval: interval, lock: launch.lock)
        }
    }

    /// Runs `selfTest` and exits with its status. The wait, bounded by `SelfTest.bound`, runs on a thread of its own
    /// while the main thread serves the main queue, because the call engine the self-tests drive is main-actor isolated
    /// and blocking the main thread for it deadlocked; the exit itself runs on the main actor, where the process's
    /// frameworks expect their teardown.
    private static func runAndExit(_ selfTest: SelfTest, recording: any LaunchRecording) -> Never {
        Thread.detachNewThread {
            let status = BlockingWait.value(within: SelfTest.bound, orElse: EXIT_FAILURE) { await selfTest.run(recording: recording) }
            Task { @MainActor in exit(status) }
        }
        dispatchMain()
    }

    /// Runs the UI of the process that holds `lock`.
    @MainActor
    private static func runInterface(
        application: NSApplication, options: AppLaunchOptions, arguments: [String], recording: any LaunchRecording, interval: ActiveSignpost,
        lock: HeldRoleLock
    ) -> Never {
        logActivation(in: arguments)
        let presenter: UserNotificationPresenter
        do {
            presenter = try UserNotificationPresenter(bundle: .main)
        } catch {
            Log.launch.fault("the app role runs outside an application bundle: \(String(describing: error), privacy: .public)")
            exit(EX_CONFIG)
        }
        let scenario = scenarioRun(of: recording)
        let frames: any FrameSourceMaking =
            switch scenario {
            case .drive(_, _, let meter, _): meter
            case .none: DisplayLinkFrames()
            }
        let composition = AppComposition(
            parts: .production(recording: recording, frames: frames), interval: interval, signIn: options.signIn, call: options.call,
            scenario: scenario)
        let events = AppEvents()
        let delegate = AppDelegate(composition: composition, events: events)
        application.delegate = delegate
        let responses = NotificationResponseDelegate(router: composition.router)
        BlockingWait.value(within: delegateWait, orElse: ()) {
            await presenter.registerCategories(vocabulary: .base)
            await presenter.install(responses)
        }
        let system: AppSystem
        do {
            system = try AppSystem.production(options: options, bundle: .main, presenter: presenter)
        } catch {
            composition.failBeforeComposing(error)
            Task { await composition.deferred.fail() }
            application.run()
            withExtendedLifetime(delegate) {}
            withExtendedLifetime(responses) {}
            exit(EX_CONFIG)
        }
        Task {
            await AppMain.run(composition: composition, system: system, events: events, application: application)
            withExtendedLifetime(lock) {}
        }
        application.run()
        withExtendedLifetime(delegate) {}
        withExtendedLifetime(responses) {}
        exit(EXIT_SUCCESS)
    }

    /// The suite report of a suite bundle, or logged milestones; in a bench bundle running a scenario, the scenario's
    /// result writer over them, which quits the app once the result is written.
    private static func recording(of options: AppLaunchOptions) -> any LaunchRecording {
        let base: any LaunchRecording =
            switch options.report {
            case .file(let url): SuiteReportFile(url: url)
            case .none: LoggedLaunchRecording()
            }
        guard case .scenario(let name, let root) = options.scenario else {
            return base
        }
        return PerfScenarioRecording(base: base, name: name, root: root) {
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
    }

    /// The scenario the window drives when `recording` runs one the composition drives (every `app.*` scenario but the
    /// cold launch, which ends at the first frame), with the display link timed for it.
    private static func scenarioRun(of recording: any LaunchRecording) -> PerfScenarioRun {
        guard let scenario = recording as? PerfScenarioRecording, let name = scenario.scenario, name != .coldLaunch else {
            return .none
        }
        return .drive(name, recording: scenario, meter: FrameMeter(base: DisplayLinkFrames(), pace: .displayLink), pacing: .bench)
    }

    /// Logs which activation request a launch by the relay names (PN 1.8.7 step 2); a malformed argument is a fault and
    /// the queue still reads every request row at window-ready.
    private static func logActivation(in arguments: [String]) {
        do {
            switch try ActivationArgument.parse(arguments) {
            case .request(let sequence): Log.launch.notice("launched for activation request \(sequence.value, privacy: .public)")
            case .lastState: break
            }
        } catch {
            Log.launch.fault("the activation argument was refused: \(String(describing: error), privacy: .public)")
        }
    }
}

/// The process that holds `app.lock`, before its UI is built: the lock it keeps for its life.
struct InterfaceLaunch {
    /// `app.lock`, held until the process ends.
    let lock: HeldRoleLock
}

/// The app role's one task: the composition's run beside the delegate's events, until the app terminates.
enum AppMain {
    /// Runs the composition and handles the delegate's events.
    @MainActor
    static func run(composition: AppComposition, system: AppSystem, events: AppEvents, application: NSApplication) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await runComposition(composition, system: system, application: application) }
            group.addTask { await handleEvents(events, composition: composition, application: application) }
            await group.waitForAll()
        }
    }

    /// Runs the composition; after a quit, lets AppKit terminate.
    @MainActor
    private static func runComposition(_ composition: AppComposition, system: AppSystem, application: NSApplication) async {
        switch await composition.run(system) {
        case .quit: application.reply(toApplicationShouldTerminate: true)
        case .notComposed: break
        }
    }

    /// Handles the delegate's events in order.
    @MainActor
    private static func handleEvents(_ events: AppEvents, composition: AppComposition, application: NSApplication) async {
        for await event in events.stream {
            await handle(event, composition: composition, application: application)
        }
    }

    /// Handles one event of the delegate.
    @MainActor
    private static func handle(_ event: AppEvent, composition: AppComposition, application: NSApplication) async {
        switch event {
        case .open(let urls):
            await composition.queue.open(urls: composition.takeSignInCallbacks(urls))
        case .becameActive:
            await composition.activated()
            await composition.queue.checkRequests()
        case .terminate:
            guard case .quit = await composition.confirmQuit() else {
                application.reply(toApplicationShouldTerminate: false)
                return
            }
            switch await composition.quit() {
            case .nothingToStop: application.reply(toApplicationShouldTerminate: true)
            case .stopping: break
            }
        }
    }
}

/// The waits that must finish before `finishLaunching`, while the main thread has no run loop yet: the work runs on a
/// detached task (it never needs the main actor) and the main thread waits for it, up to `within`; a wait that runs
/// out ends with `orElse`, a value naming that outcome, never with a guess. Nonisolated, because a self-test waits
/// on a thread of its own while the main thread serves the main actor its work needs (`AppRole.runAndExit`).
nonisolated enum BlockingWait {
    /// The value of `work`, or `fallback` when it did not finish within `limit`.
    @discardableResult
    static func value<Value: Sendable>(within limit: Duration, orElse fallback: Value, _ work: @escaping @Sendable () async -> Value) -> Value {
        let box = Mutex<Value?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let value = await work()
            box.withLock { $0 = value }
            done.signal()
        }
        let milliseconds = Int(limit.components.seconds) * 1_000 + Int(limit.components.attoseconds / 1_000_000_000_000_000)
        guard done.wait(timeout: .now() + .milliseconds(milliseconds)) == .success, let value = box.withLock({ $0 }) else {
            Log.launch.error("a launch step did not finish within its bound")
            return fallback
        }
        return value
    }
}
