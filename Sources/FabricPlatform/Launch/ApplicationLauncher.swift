package import AppKit
package import FabricCore
package import FabricRuntime
internal import os

/// The platform side of `ActivationRelay` (PN 1.8.7): the cold launch of a fresh UI-role instance from the headless
/// role, and the activator's yield to a running UI.
///
/// Cold path (`openFreshInstance`): `NSWorkspace.openApplication(at:configuration:)` on this bundle with
/// `createsNewApplicationInstance` and `activates`, the activation argument of `ActivationArgument` and the run's
/// window-screen request and signpost switch (`LaunchConfiguration`); the launch
/// can never start the headless role, which needs the agent argument (backbone 1.4.1). The launch itself is an external
/// wait on `platform.openApplication` (backbone 3.7): LaunchServices answers it, not a tracked task. A launcher in an
/// application (`HandOver.yieldsActivation`) then hands its activation to the launched process (`yieldActivation(to:)`,
/// then `activate(from:)`) and repeats it each time macOS activates it during the next 5 s, measured on the continuous
/// clock of the role's `TimeSource`, since macOS can activate the process a response was delivered to after the launch
/// (F-PN18). The headless role's launcher hands nothing over (`HandOver.none`): it is no application, so macOS never
/// activates it, and `NSApplication.shared` would make it one, which LaunchServices would then count as Fabric running
/// (its Dock tile kept running after the app quits).
///
/// Warm path (`yieldToRunningInterface`): a UI-role process that found `app.lock` held is an activator; it yields
/// to the running UI role (this bundle, `.regular`, another pid) and asks for its activation
/// (`activate(from:options:)`), the primary order of W0-3. When that is refused the running UI navigates and requests
/// attention itself (ES).
///
/// ```swift
/// let launcher = ApplicationLauncher(time: time)
/// let relay = ActivationRelay(store: agentStore, signals: signals, launcher: launcher, time: time)
/// ```
@MainActor
package final class ApplicationLauncher: FreshInstanceLauncher {
    /// How long a later activation of this process is still handed to the launched UI role.
    package static let handOverWindow: Duration = .seconds(5)

    /// The bundle launched.
    private let bundle: URL
    /// Finds the running UI role.
    private let probe: RunningProcessProbe
    /// The clocks the hand-over window is measured on.
    private let time: TimeSource
    /// The hand-over in progress, if any.
    private var handOver: ActivationHandOver?
    /// The environment whose window-screen request and signpost switch each launch passes on (`LaunchConfiguration`).
    private let environment: [String: String]
    /// Opens the bundle through LaunchServices.
    private let opener: any ApplicationOpening
    /// Whether a cold launch hands this process's activation to the launched one.
    private let handsOver: HandOver

    /// A launcher of `bundle` (the running bundle by default) whose hand-over window runs on `time`, whose launches pass
    /// on the window-screen request and signpost switch of `environment` (this process's by default), go through
    /// `opener` (`NSWorkspace` by default) and hand activation over as `handsOver` says (an application's launcher does).
    package init(
        time: TimeSource, bundle: URL = Bundle.main.bundleURL, probe: RunningProcessProbe = RunningProcessProbe(),
        environment: [String: String] = WindowScreenRequest.currentEnvironment(), opener: any ApplicationOpening = WorkspaceOpener(),
        handsOver: HandOver = .yieldsActivation
    ) {
        self.handsOver = handsOver
        self.time = time
        self.bundle = bundle
        self.probe = probe
        self.environment = environment
        self.opener = opener
    }

    /// Launches a fresh UI-role instance naming `activation`, and hands activation to it.
    package nonisolated func openFreshInstance(_ activation: ActivationLaunch) async -> LaunchOutcome {
        await launch(activation)
    }

    /// The activator's warm path: yields to the running UI role and asks macOS to activate it.
    package func yieldToRunningInterface() -> ActivatorOutcome {
        guard case .running(let interface) = probe.runningInterface() else {
            Log.platform.notice("an activator found no running UI role to yield to")
            return .noInterface
        }
        NSApplication.shared.yieldActivation(to: interface)
        guard interface.activate(from: .current, options: []) else {
            Log.platform.notice("macOS refused to activate the running UI role, pid \(interface.processIdentifier, privacy: .public)")
            return .refused(pid: interface.processIdentifier)
        }
        return .handedOver(pid: interface.processIdentifier)
    }

    /// The configuration a cold launch naming `activation` opens the bundle with: the window-screen request and
    /// signpost switch of this launcher's environment passed on. The one place a launch's configuration is built.
    package func configuration(for activation: ActivationLaunch) -> LaunchConfiguration {
        LaunchConfiguration(activation, environment: environment)
    }

    /// Opens the bundle as a new instance with `configuration(for:)` and starts the hand-over to it.
    private func launch(_ activation: ActivationLaunch) async -> LaunchOutcome {
        let opened = await opener.open(bundle, with: configuration(for: activation))
        switch opened {
        case .launched(let pid):
            handOver?.stop()
            if case .yieldsActivation = handsOver {
                handOver = NSRunningApplication(processIdentifier: pid).map { ActivationHandOver.start(to: $0, for: Self.handOverWindow, on: time) }
            }
            Log.platform.notice("launched a UI-role instance, pid \(pid, privacy: .public)")
            return .launched
        case .failed(let code):
            return .failed(code: code)
        }
    }
}

/// Whether a launcher's cold launch hands this process's activation to the launched UI role.
package enum HandOver: Sendable, Equatable {
    /// An application's launcher (the platform suite's): macOS may activate it for a response it received, so it yields.
    case yieldsActivation
    /// The headless role's: it is no application, macOS never activates it, and it must never create `NSApplication`.
    case none
}

/// What LaunchServices answered a cold launch: the launched process by its pid, which the main actor looks up again for
/// the hand-over (a process that already ended gets none).
package enum OpenedApplication: Sendable, Equatable {
    /// The launched process.
    case launched(pid: Int32)
    /// The launch failed with this Cocoa error code.
    case failed(code: Int)
}

/// Opens an application bundle through LaunchServices for a cold launch: `WorkspaceOpener` in the running roles; tests
/// record what would have been opened and open nothing.
package protocol ApplicationOpening: Sendable {
    /// Opens `bundle` as `configuration` says and returns LaunchServices' answer.
    func open(_ bundle: URL, with configuration: LaunchConfiguration) async -> OpenedApplication
}

/// `NSWorkspace.openApplication(at:configuration:completionHandler:)` with the configuration's `openConfiguration()`,
/// an external wait on `platform.openApplication` (backbone 3.7): LaunchServices answers it, not a tracked task.
package struct WorkspaceOpener: ApplicationOpening {
    /// The opener.
    package init() {}

    /// Opens `bundle` through `NSWorkspace`.
    package func open(_ bundle: URL, with configuration: LaunchConfiguration) async -> OpenedApplication {
        let open = configuration.openConfiguration()
        return await ExternalWait.wait(on: "platform.openApplication") { (resumer: TrackedResumer<OpenedApplication, Never>) in
            NSWorkspace.shared.openApplication(at: bundle, configuration: open) { application, error in
                switch (application, error) {
                case (.some(let application), .none): resumer.resume(returning: .launched(pid: application.processIdentifier))
                case (_, .some(let error)): resumer.resume(returning: .failed(code: (error as NSError).code))
                case (.none, .none): resumer.resume(returning: .failed(code: NSFileReadUnknownError))
                }
            }
        }
    }
}

/// What an activator's yield did.
package enum ActivatorOutcome: Sendable, Equatable {
    /// The running UI role was asked to activate and macOS accepted.
    case handedOver(pid: Int32)
    /// macOS refused to activate it; the UI requests attention when it navigates (W0-3 fallback).
    case refused(pid: Int32)
    /// No UI role of this bundle runs besides this process.
    case noInterface
    /// A controlled test copy notified its running interface without changing desktop focus.
    case signalledInBackground
}

/// The open configuration of a cold launch: always a new instance, always activating, with the activation argument and
/// this process's window-screen request and signpost switch (`LaunchForwarding`: LaunchServices passes none of the
/// caller's environment on, so without them a UI role the headless role starts would open its windows on the main
/// display and signpost in a quiet test run; nothing when they are unset), and the suite run's data root, Keychain run
/// and agent job (`LaunchdJobRegistration.forwardedVariables`), which a suite's agent job carries: without them the UI
/// role a suite agent starts for a notification click would open the channel's own data root and Keychain items and
/// register the bundle's login item. The shipping agent's job sets none of them, and a production bundle ignores them.
package struct LaunchConfiguration: Sendable, Equatable {
    /// `createsNewApplicationInstance`: the headless role is a running instance of the same bundle, so without a new
    /// instance LaunchServices hands the open to it (F-PN23).
    package let instance: InstanceChoice
    /// `activates`.
    package let activation: ActivationChoice
    /// The launch arguments.
    package let arguments: [String]
    /// The variables set in the launched process: the window-screen request and signpost switch of `environment`
    /// (`LaunchForwarding`) and its suite run's settings (`LaunchdJobRegistration.forwarded(from:)`).
    package let environment: [String: String]

    /// The configuration of a launch naming `launch`, from a process whose environment is `environment` (a launcher's,
    /// `ApplicationLauncher.configuration(for:)`; there is no default, so no launch takes another process's by omission).
    package init(_ launch: ActivationLaunch, environment: [String: String]) {
        instance = .newInstance
        activation = .activates
        arguments = ActivationArgument.arguments(for: launch)
        self.environment = LaunchForwarding.variables(from: environment).merging(LaunchdJobRegistration.forwarded(from: environment)) { forwarded, _ in
            forwarded
        }
    }

    /// The configuration as `NSWorkspace` takes it.
    package func openConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = instance == .newInstance
        configuration.activates = activation == .activates
        configuration.arguments = arguments
        configuration.environment = environment
        return configuration
    }
}

/// Whether a launch starts a new instance of the bundle.
package enum InstanceChoice: Sendable, Equatable {
    /// A new process, even while an instance runs.
    case newInstance
}

/// Whether a launch activates the launched application.
package enum ActivationChoice: Sendable, Equatable {
    /// It is activated.
    case activates
}

/// Hands this process's activation to a launched UI-role process: at once, and again each time macOS activates this
/// process during the window, because the activation macOS gives the process a notification response was delivered
/// to can arrive after the launched process asked for its own (F-PN18). The window ends on the continuous clock of the
/// role's `TimeSource`, as a tracked root of its activity (backbone 3.7, 6.4), so a test on a manual clock closes it by
/// advancing.
@MainActor
final class ActivationHandOver {
    /// The launched UI-role process.
    private let target: NSRunningApplication
    /// The observer of this process's activation while the window is open.
    private var observer: (any NSObjectProtocol)?
    /// The task that ends the window.
    private var closing: Task<Void, Never>?

    /// A hand-over to `target` that has not started.
    private init(target: NSRunningApplication) {
        self.target = target
    }

    /// Hands activation to `target` now and on every activation of this process within `window` of `time`'s continuous
    /// clock.
    static func start(to target: NSRunningApplication, for window: Duration, on time: TimeSource) -> ActivationHandOver {
        let handOver = ActivationHandOver(target: target)
        handOver.perform()
        handOver.observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                autoreleasepool { handOver.perform() }
            }
        }
        handOver.closeWindow(after: window, on: OpenedClock.continuous(of: time), in: time.activity)
        return handOver
    }

    /// Starts the tracked root that ends the window `window` from now on `clock`, unless `stop()` cancels it first. It
    /// holds the hand-over until then, at most the window's length.
    private func closeWindow(after window: Duration, on clock: OpenedClock, in activity: Activity) {
        let handOver = self
        closing = activity.root("platform.activationHandOver") {
            guard (try? await clock.sleep(for: window)) != nil else {
                return
            }
            await handOver.stop()
        }
    }

    /// Stops watching this process's activation and the window's timer.
    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        closing?.cancel()
        closing = nil
    }

    /// Lets `target` take the activation and asks for it on its behalf.
    private func perform() {
        NSApplication.shared.yieldActivation(to: target)
        target.activate(from: .current, options: [])
    }
}
