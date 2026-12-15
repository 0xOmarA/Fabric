package import AppKit
package import FabricCore
package import FabricPlatform
internal import FabricRuntime
internal import FabricComponents
internal import FabricSearch
internal import FabricStore
internal import FabricUI
internal import Foundation
internal import Synchronization
internal import os

/// The app role of the one `Fabric` executable (ES 1.9; PN 1.8.7, 1.13; backbone 1.4.1): `main.swift` calls `run()`
/// when no role argument is present, and it never returns.
///
/// Before AppKit check-in, a suite bundle validates its data root and keychain run (`SuiteIsolation`). The UI role
/// then tries `app.lock` with a 500 ms retry. The owner keeps the bundled app's regular activation policy so
/// LaunchServices can honor the original open request. A second instance becomes an accessory, yields activation
/// to the owner, posts `activationRequested` and exits before creating a window. The owner installs the requested
/// window-screen watch (`WindowScreenWatch`) and the notification response
/// router as the notification center's delegate, and runs AppKit's run loop; `applicationWillFinishLaunching` builds
/// the menu and the window shell, and the role's one task composes the process and draws the first frame from the
/// store before the runtime starts (`AppComposition`). The `--activation <seq>` argument of a launch by the headless
/// role's relay names the request row the queue reads at window-ready (PN 1.8.7 step 4).
///
/// This file is a task root of backbone 6.4 (lint L8): AppKit's run loop is entered synchronously, so the role's
/// main task joins the local store opening started here. The two waits that must finish before
/// `finishLaunching` (the lock, the delegate) run on detached tasks this file owns.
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
        TestCrashFile.installInTestsChannel()
        let interval = Signposts.begin(.launchFirstFrame)
        let time = TimeSource.system
        let bound = SemaphoreLaunchBound()
        let arguments = CommandLine.arguments
        let options: AppLaunchOptions
        do {
            options = try AppLaunchOptions.read(
                bundle: .main, arguments: arguments, environment: ProcessInfo.processInfo.environment,
                searchPreference: SearchEngineChoice.launchChoice(clearing: .standard))
        } catch {
            SuiteIsolation.refuse(error)
        }
        options.autoFill.apply(to: .standard)
        TextSmoothing.apply(to: .standard)
        let recording = recording(of: options)
        if let selfTest = SelfTest(options.selfTest) {
            _ = FabricApplication.shared.setActivationPolicy(.accessory)
            runAndExit(selfTest, recording: recording, time: time, bound: bound)
        }
        let paths: FabricPaths
        do {
            paths = try options.paths()
        } catch {
            Log.launch.fault("the app role found no data root: \(cases: error)")
            exit(EX_CONFIG)
        }
        let updateSession: UpdateSession?
        let updateLease: UpdateSession.Lease?
        do {
            updateSession = try UpdateSession.read(data: paths.root, time: time)
            if let updateSession {
                guard updateSession.mode == .role else { exit(EX_CONFIG) }
                updateLease = BlockingWait.value(within: .seconds(60), on: bound, orElse: nil) {
                    try? await updateSession.awaitAdmission(.app)
                }
                guard updateLease != nil else { exit(EXIT_SUCCESS) }
            } else {
                updateLease = nil
            }
        } catch {
            Log.launch.fault("software update gate refused app launch: \(cases: error)")
            exit(EX_CONFIG)
        }
        let attempt = BlockingWait.value(within: lockWait, on: bound, orElse: RoleLockAttempt.failed(errno: ETIMEDOUT)) {
            await RoleLockTaker(time: time).takeAppLock(paths)
        }
        let application = FabricApplication.shared
        let activation = InterfaceActivation(mark: SuiteMark(bundle: .main), driver: options.driver)
        let start = InstanceStartup.start(
            InstanceGate.standing(of: attempt), policy: application, yielder: ApplicationLauncher(time: time), signals: DistributedProcessSignals(namespace: options.signalNamespace),
            recording: recording, activation: activation
        ) { lock in
            InterfaceLaunch(lock: lock)
        }
        switch start {
        case .activator:
            exit(EXIT_SUCCESS)
        case .lockUnavailable:
            exit(EX_CANTCREAT)
        case .interface(let launch):
            runInterface(
                application: application, activation: activation, options: options, arguments: arguments, recording: recording, interval: interval, lock: launch.lock,
                time: time, bound: bound, paths: paths, updateSession: updateSession, updateLease: updateLease)
        }
    }

    /// Runs `selfTest` on the role's clocks `time` and exits with its status. The wait, bounded by `selfTest.bound` as
    /// `bound` measures it, runs on a thread of its own while the main thread serves the main queue, because the call
    /// engine the self-tests drive is main-actor isolated and blocking the main thread for it deadlocked; the exit
    /// itself runs on the main actor, where the process's frameworks expect their teardown.
    private static func runAndExit(_ selfTest: SelfTest, recording: any LaunchRecording, time: TimeSource, bound: any LaunchBound) -> Never {
        Thread.detachNewThread {
            let status = BlockingWait.value(within: selfTest.bound, on: bound, orElse: EXIT_FAILURE) {
                await selfTest.run(recording: recording, time: time)
            }
            Task { @MainActor in exit(status) }
        }
        dispatchMain()
    }

    /// Runs the UI of the process that holds `lock`, on the role's clocks `time`, bounding the delegate's installation with
    /// `bound`.
    @MainActor
    private static func runInterface(
        application: NSApplication, activation: InterfaceActivation, options: AppLaunchOptions, arguments: [String], recording: any LaunchRecording, interval: ActiveSignpost,
        lock: HeldRoleLock, time: TimeSource, bound: any LaunchBound, paths: FabricPaths,
        updateSession: UpdateSession?, updateLease: UpdateSession.Lease?
    ) -> Never {
        logActivation(in: arguments)
        WindowScreenWatch.installForProcess()
        WindowMovementLog.startForProcess(
            environmentSet: ProcessInfo.processInfo.environment["FABRIC_WINDOW_SCREEN"] != nil,
            screenWatch: WindowScreenWatch.isInstalled, time: time)
        TooltipDelay.register(in: .standard)
        Tooltips.shared.start()
        MainWindowController.installTimelineHoverPreviews()
        SlackScroller.useFabricInks()
        let presenter: UserNotificationPresenter
        do {
            presenter = try UserNotificationPresenter(bundle: .main, time: time)
        } catch {
            Log.launch.fault("the app role runs outside an application bundle: \(cases: error)")
            exit(EX_CONFIG)
        }
        let scenario = scenarioRun(of: recording, attendance: options.attendance)
        let frames: any FrameSourceMaking =
            switch scenario {
            case .drive(_, _, let meter, _, _, _): meter
            case .none: options.frames.sources(time: time)
            }
        if case .loopback = options.browser {
            recording.record(.suiteBrowser("loopback"))
        }
        Log.launch.notice("the window's frames come from \(options.frames.name, privacy: .public)")
        let attention = options.attention.reading()
        let composition = AppComposition(
            parts: .production(
                recording: recording, frames: frames, time: time, devices: options.devices, paths: paths, browser: options.browser,
                files: options.files, attention: attention, activation: options.activation, links: options.links,
                storedRowCap: options.windowCap, windowSize: options.windowSize),
            interval: interval,
            signIn: options.signIn,
            call: options.call,
            scenario: scenario)
        composition.updateSession = updateSession
        composition.softwareUpdates = updateSession.flatMap { $0.canSchedule ? try? $0.coordinator() : nil }
            ?? UpdateCoordinator.production(root: paths.root, time: time)
        composition.ordersWindowAtLaunchEnd = activation.ordersWindowAtLaunchEnd
        let interface = AppInterface(composition: composition)
        composition.requestUpdateDrain = { [events = interface.events] id in events.send(.updateDrain(id)) }
        application.delegate = interface.delegate
        (application as? FabricApplication)?.quitPreparation = composition
        let responses = interface.responses
        BlockingWait.value(within: delegateWait, on: bound, orElse: ()) {
            await presenter.registerCategories(vocabulary: .base)
            await presenter.install(responses)
        }
        let system: AppSystem
        do {
            system = try AppSystem.production(options: options, bundle: .main, presenter: presenter, time: time, attention: attention)
        } catch {
            composition.failBeforeComposing(error)
            Task { await composition.deferred.fail() }
            application.run()
            withExtendedLifetime(interface) {}
            exit(EX_CONFIG)
        }
        composition.prepareStores(system)
        Task {
            await interface.run(system, replying: application)
            withExtendedLifetime(lock) {}
        }
        let driver = suiteDriver(options.driver, attention: attention)
        application.run()
        withExtendedLifetime(interface) {}
        withExtendedLifetime(driver) {}
        withExtendedLifetime(updateLease) {}
        exit(EXIT_SUCCESS)
    }

    /// The acceptance driver's in-app backend when the suite settings name its socket (`SuiteDriverChoice`), started on
    /// the application of the bundle the process runs from, which the listener checks for the suite mark again; it
    /// switches `attention` when that is a stand-in.
    private static func suiteDriver(_ choice: SuiteDriverChoice, attention: AttentionReading) -> SuiteDriverListener? {
        guard case .socket(let socket, let root) = choice else {
            return nil
        }
        do {
            return try SuiteDriverListener.start(socket: socket, root: root, bundle: .main, attention: attention)
        } catch {
            Log.launch.error("the suite driver did not start: \(cases: error)")
            return nil
        }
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
            RunLoopQuitTurn().start {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    /// The scenario the window drives when `recording` runs one the composition drives (every `app.*` scenario but the
    /// cold launch, which ends at the first frame), with the display link timed for it and the owner at the Mac as
    /// `attendance` says.
    private static func scenarioRun(of recording: any LaunchRecording, attendance: PerfAttendance) -> PerfScenarioRun {
        guard let scenario = recording as? PerfScenarioRecording, let name = scenario.scenario, name != .coldLaunch else {
            return .none
        }
        return .drive(
            name, recording: scenario, meter: FrameMeter(base: DisplayLinkFrames(), pace: .displayLink), pacing: .bench, readings: SystemPerfReadings(),
            attendance: attendance)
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
            Log.launch.fault("the activation argument was refused: \(cases: error)")
        }
    }
}

/// The process that holds `app.lock`, before its UI is built: the lock it keeps for its life.
struct InterfaceLaunch {
    /// `app.lock`, held until the process ends.
    let lock: HeldRoleLock
}

/// The app role's interface as `runInterface` wires it once the process holds `app.lock` (PN 1.8.7; ES 1.9): the
/// application delegate and the event stream it hands the role's task, the notification response delegate over the
/// composition's router, and the role's one task (`AppMain`), which runs the composition beside the delegate's events.
/// The role installs `delegate` as `NSApplication`'s and `responses` as the notification center's, and runs
/// `run(_:replying:)` on its task, replying to AppKit's termination through the application; the capability tests run
/// the same seam over the composition they build, standing where AppKit and the notification center call in.
///
/// ```swift
/// let interface = AppInterface(composition: composition)
/// application.delegate = interface.delegate          // AppKit holds it weakly: the role keeps `interface`
/// await presenter.install(interface.responses)
/// Task { await interface.run(system, replying: application) }
/// ```
package struct AppInterface {
    /// The composition root.
    package let composition: AppComposition
    /// The delegate's events, which the role's task reads.
    package let events: AppEvents
    /// The application delegate.
    package let delegate: AppDelegate
    /// The notification center's delegate, which hands each response to the composition's router.
    package let responses: NotificationResponseDelegate

    /// The interface of `composition`: its delegate reporting to a new event stream, and its response delegate.
    package init(composition: AppComposition) {
        self.composition = composition
        let events = AppEvents()
        self.events = events
        delegate = AppDelegate(composition: composition, events: events)
        responses = NotificationResponseDelegate(router: composition.router)
    }

    /// The role's one task: runs the composition over `system` beside the delegate's events, answering AppKit's
    /// termination requests through `application`, until the process ends.
    package func run(_ system: AppSystem, replying application: any TerminationReplying) async {
        await AppMain.run(composition: composition, system: system, events: events, application: application)
    }
}

/// Where the role's task answers AppKit's `applicationShouldTerminate` once it decided (`.terminateLater`): the
/// application in the app, a recorder in the capability tests, which stand where AppKit ends the process.
@MainActor
package protocol TerminationReplying: AnyObject, Sendable {
    /// Lets AppKit terminate (`true`) or keeps the app running (`false`).
    func reply(toApplicationShouldTerminate shouldTerminate: Bool)
}

/// AppKit's application answers its own termination requests.
extension NSApplication: TerminationReplying {}

/// Opening runs independently of the main actor. Even when the shell is slow to appear, a
/// newer schema must be detected before opening a writer or changing any files.
nonisolated enum StoreOpening: Sendable {
    case opened(AppProcess, LaunchCatalogs)
    case newer(NewerStoreFile, SchemaVersion)
    case failed(AppCompositionFailure)

    static func start(_ system: AppSystem) -> Task<StoreOpening, Never> {
        system.time.activity.root("app.openStores", priority: .userInitiated) {
            let catalogs = LaunchCatalogs()
            if case .newer(let file, let version) = await NewerStoreCheck.survey(system.paths, profile: .app, keeping: catalogs) {
                return .newer(file, version)
            }
            do throws(AppCompositionFailure) {
                return .opened(try await AppProcess.open(system), catalogs)
            } catch {
                return .failed(error)
            }
        }
    }
}

/// The app role's main task: the composition's run beside the delegate's events, until the app terminates.
enum AppMain {
    /// Runs the composition and handles the delegate's events.
    @MainActor
    static func run(composition: AppComposition, system: AppSystem, events: AppEvents, application: any TerminationReplying) async {
        let reply = QuitReply(application: application, time: system.time)
        await withTrackedTaskGroup(in: system.time.activity, of: Void.self) { group in
            group.addTask("app.composition") { await runComposition(composition, system: system, application: reply) }
            group.addTask("app.events") { await handleEvents(events, composition: composition, application: reply) }
            await group.waitForAll()
        }
    }

    /// Runs the composition; after a quit, lets AppKit terminate.
    @MainActor
    private static func runComposition(_ composition: AppComposition, system: AppSystem, application: QuitReply) async {
        switch await composition.run(system) {
        case .quit:
            if composition.acknowledgeUpdateDrain(), let app = NSApp as? FabricApplication {
                app.completeRehearsalQuit()
            } else {
                application.reply(toApplicationShouldTerminate: true)
            }
        case .notComposed: break
        }
    }

    /// Handles the delegate's events in order.
    @MainActor
    private static func handleEvents(_ events: AppEvents, composition: AppComposition, application: QuitReply) async {
        for await event in events.stream {
            await handle(event, composition: composition, application: application)
        }
    }

    /// Handles one event of the delegate.
    @MainActor
    private static func handle(_ event: AppEvent, composition: AppComposition, application: QuitReply) async {
        switch event {
        case .open(let urls):
            await composition.queue.open(urls: composition.takeSignInCallbacks(urls))
        case .openLink(let text):
            await composition.queue.open(linkText: text)
        case .becameActive:
            await composition.activated()
            await composition.queue.checkRequests()
        case .updateDrain(let transaction):
            guard await composition.prepareUpdateDrain(transaction) else { return }
            // AppKit terminates only after the completed runtime quit has acknowledged the transaction.
            _ = await composition.quit()
        case .terminate:
            await terminate(.quitFabric, composition: composition, application: application)
        case .sessionEnds:
            await terminate(.sessionEnds, composition: composition, application: application)
        }
    }

    /// Asks before quitting when `request` lets it (`confirmQuit(_:)`), then stops the composition, replying at once when
    /// nothing runs; otherwise `runComposition` replies when it ended, or `QuitReply` at its bound, whichever comes
    /// first. Only the person's answer to a question is waited for without a bound.
    @MainActor
    private static func terminate(_ request: TerminationRequest, composition: AppComposition, application: QuitReply) async {
        guard await composition.keepDraftsBeforeQuit(request) else {
            application.reply(toApplicationShouldTerminate: false)
            return
        }
        guard case .quit = await composition.confirmQuit(request) else {
            application.reply(toApplicationShouldTerminate: false)
            return
        }
        application.armDeadline()
        switch await composition.quit() {
        case .nothingToStop: application.reply(toApplicationShouldTerminate: true)
        case .stopping: break
        }
    }
}

/// The waits that must finish before `finishLaunching`, while the main thread has no run loop yet: the work runs on a
/// detached task (it never needs the main actor) and the main thread waits for it, up to `within` as `bound` measures
/// it; a wait that runs out ends with `orElse`, a value naming that outcome, never with a guess. The bound is the
/// system's real-time semaphore wait in the running app (`SemaphoreLaunchBound`) and one the test decides in tests, so
/// both outcomes are checked without waiting on real time. Nonisolated, because a self-test waits on a thread of its
/// own while the main thread serves the main actor its work needs (`AppRole.runAndExit`).
nonisolated enum BlockingWait {
    /// The value of `work`, or `fallback` when `bound` says it did not finish within `limit`.
    @discardableResult
    static func value<Value: Sendable>(
        within limit: Duration, on bound: any LaunchBound, orElse fallback: Value, _ work: @escaping @Sendable () async -> Value
    ) -> Value {
        let box = Mutex<Value?>(nil)
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            let value = await work()
            box.withLock { $0 = value }
            done.signal()
        }
        guard case .finished = bound.wait(on: done, within: limit), let value = box.withLock({ $0 }) else {
            Log.launch.error("a launch step did not finish within its bound")
            return fallback
        }
        return value
    }
}

/// AppKit's answer to the app's quit (`applicationShouldTerminate` answered `.terminateLater`), given once: when the
/// composition ended (every account yielded), or `bound` after the quit was decided, whichever comes first (A connected
/// program, 2026-11-16: a test copy whose account was changing hands with the background part answered "terminate
/// later" and never ended). The documents give a quit about 8 s at worst; past `bound` the process ends without waiting, which the store treats as a crash and the background part, whose
/// `flock` on `app.lock` returns at the exit, takes the accounts over. The quit question's answer is not under the
/// bound: the deadline starts once the quit is decided.
///
/// ```swift
/// let reply = QuitReply(application: NSApplication.shared, time: system.time)
/// reply.armDeadline()                                  // the quit is decided
/// reply.reply(toApplicationShouldTerminate: true)      // every account yielded: AppKit terminates
/// ```
@MainActor
package final class QuitReply: TerminationReplying {
    /// The longest the accounts' yield is waited for once the quit is decided: above the quit's documented worst case
    /// (about 8 s: a call's hang-up waited for 2 s, a token refresh on the wire 5 s, the reconciler's last pass 1 s), so
    /// only a quit that would never end reaches it.
    package static let bound = Duration.seconds(10)

    /// Where the answer goes.
    private let application: any TerminationReplying
    /// The clock the bound runs on.
    private let time: TimeSource
    /// The deadline of the quit decided, while it runs.
    private var deadline: Task<Void, Never>?
    /// Whether the deadline already let AppKit terminate, so a later answer is not given twice.
    private var terminatedAtTheBound = false

    /// Answers through `application`, the bound measured on `time`.
    package init(application: any TerminationReplying, time: TimeSource) {
        self.application = application
        self.time = time
    }

    /// The quit is decided: AppKit is answered "terminate" at `bound` unless the composition answered first.
    package func armDeadline() {
        deadline?.cancel()
        let clock = OpenedClock.continuous(of: time)
        let wait: @MainActor () async -> Void = { [weak self] in
            do throws(CancellationError) {
                try await clock.sleep(for: Self.bound)
            } catch {
                return
            }
            guard let self, self.deadline != nil else {
                return
            }
            Log.platform.error("the accounts did not yield within the quit's bound; the app ends without waiting, and the background part takes them over")
            self.deadline = nil
            self.terminatedAtTheBound = true
            self.application.reply(toApplicationShouldTerminate: true)
        }
        deadline = time.activity.root("app.quitDeadline", operation: wait)
    }

    /// The composition's answer; nothing once the deadline let AppKit terminate.
    package func reply(toApplicationShouldTerminate shouldTerminate: Bool) {
        deadline?.cancel()
        deadline = nil
        guard !terminatedAtTheBound else {
            return
        }
        application.reply(toApplicationShouldTerminate: shouldTerminate)
    }
}
