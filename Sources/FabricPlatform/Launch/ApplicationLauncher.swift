package import AppKit
package import FabricRuntime
internal import FabricCore
internal import os

/// The platform side of `ActivationRelay` (PN 1.8.7): the cold launch of a fresh UI-role instance from the headless
/// role, and the activator's yield to a running UI.
///
/// Cold path (`openFreshInstance`): `NSWorkspace.openApplication(at:configuration:)` on this bundle with
/// `createsNewApplicationInstance` and `activates`, and the activation argument of `ActivationArgument`; the launch
/// can never start the headless role, which needs the agent argument (backbone 1.4.1). macOS activates the process a
/// notification response was delivered to, the headless role included, possibly after the launch (F-PN18), so once
/// the launch returns the process this process hands its activation to the launched one (`yieldActivation(to:)`, then
/// `activate(from:)`) and repeats the hand-over each time it becomes active during the next 5 s.
///
/// Warm path (`yieldToRunningInterface`): a UI-role process that found `app.lock` held is an activator; it yields
/// to the running UI role (this bundle, `.regular`, another pid) and asks for its activation
/// (`activate(from:options:)`), the primary order of W0-3. When that is refused the running UI navigates and requests
/// attention itself (ES).
///
/// ```swift
/// let launcher = ApplicationLauncher()
/// let relay = ActivationRelay(store: agentStore, signals: signals, launcher: launcher, awake: time.suspending)
/// ```
@MainActor
package final class ApplicationLauncher: FreshInstanceLauncher {
    /// How long a later activation of this process is still handed to the launched UI role.
    package static let handOverWindow: Duration = .seconds(5)

    /// The bundle launched.
    private let bundle: URL
    /// Finds the running UI role.
    private let probe: RunningProcessProbe
    /// The hand-over in progress, if any.
    private var handOver: ActivationHandOver?

    /// A launcher of `bundle` (the running bundle by default).
    package init(bundle: URL = Bundle.main.bundleURL, probe: RunningProcessProbe = RunningProcessProbe()) {
        self.bundle = bundle
        self.probe = probe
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

    /// Opens the bundle as a new instance and starts the hand-over to it.
    private func launch(_ activation: ActivationLaunch) async -> LaunchOutcome {
        let configuration = LaunchConfiguration(activation).openConfiguration()
        do {
            let launched = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
            handOver?.stop()
            handOver = ActivationHandOver.start(to: launched, for: Self.handOverWindow)
            Log.platform.notice("launched a UI-role instance, pid \(launched.processIdentifier, privacy: .public)")
            return .launched
        } catch {
            return .failed(code: (error as NSError).code)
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
}

/// The open configuration of a cold launch: always a new instance, always activating, with the activation argument.
package struct LaunchConfiguration: Sendable, Equatable {
    /// `createsNewApplicationInstance`: the headless role is a running instance of the same bundle, so without a new
    /// instance LaunchServices hands the open to it (F-PN23).
    package let instance: InstanceChoice
    /// `activates`.
    package let activation: ActivationChoice
    /// The launch arguments.
    package let arguments: [String]

    /// The configuration of a launch naming `launch`.
    package init(_ launch: ActivationLaunch) {
        instance = .newInstance
        activation = .activates
        arguments = ActivationArgument.arguments(for: launch)
    }

    /// The configuration as `NSWorkspace` takes it.
    package func openConfiguration() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = instance == .newInstance
        configuration.activates = activation == .activates
        configuration.arguments = arguments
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
/// to can arrive after the launched process asked for its own (F-PN18).
@MainActor
final class ActivationHandOver {
    /// The launched UI-role process.
    private let target: NSRunningApplication
    /// The observer of this process's activation while the window is open.
    private var observer: (any NSObjectProtocol)?

    /// A hand-over to `target` that has not started.
    private init(target: NSRunningApplication) {
        self.target = target
    }

    /// Hands activation to `target` now and on every activation of this process within `window`.
    static func start(to target: NSRunningApplication, for window: Duration) -> ActivationHandOver {
        let handOver = ActivationHandOver(target: target)
        handOver.perform()
        handOver.observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                autoreleasepool { handOver.perform() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(Int(window.components.seconds))) {
            MainActor.assumeIsolated {
                handOver.stop()
            }
        }
        return handOver
    }

    /// Stops watching this process's activation.
    func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
    }

    /// Lets `target` take the activation and asks for it on its behalf.
    private func perform() {
        NSApplication.shared.yieldActivation(to: target)
        target.activate(from: .current, options: [])
    }
}
