package import AppKit
package import FabricCore
package import FabricPlatform
package import FabricRuntime
package import FabricStore
internal import os

/// The UI role's `instanceLock` phase (PN 1.13, 1.8.7 step 3; ES 1.8.10): the process tries `app.lock` for 500 ms before
/// initializing AppKit. The lock result determines whether the process needs a policy change.
///
/// | `app.lock` | Standing | What follows |
/// |------------|----------|--------------|
/// | taken | `interface` | the bundled GUI retains its regular policy and LaunchServices activation |
/// | held by a running UI | `activator` | the duplicate adopts `.accessory`; the process yields activation to the running UI, posts `activationRequested` and exits without a window (`ActivatorRun`) |
/// | cannot be opened | `lockUnavailable` | the process logs a fault and exits: a UI without the lock could run twice on one root |
///
/// Taking the lock and deciding are separate so the decision is pure and the blocking wait stays in the role's entry
/// point, which owns the only task that may run before the run loop.
nonisolated package enum InstanceGate {
    /// How long a held `app.lock` is retried before this process counts as a second instance (PN 1.13).
    package static let lockRetry: Duration = .milliseconds(500)

    /// The standing a lock attempt gives this process.
    package static func standing(of attempt: RoleLockAttempt) -> InstanceStanding {
        switch attempt {
        case .acquired(let lock): .interface(lock)
        case .heldByAnotherInstance: .activator
        case .failed(let code): .lockUnavailable(errno: code)
        }
    }

    /// Demoting an active GUI gives the previous app the foreground. Only a controlled copy or a duplicate
    /// that has already handed over its activation may change to this policy.
    @MainActor
    static func becomeAccessory(_ policy: any ActivationPolicyControl) {
        if policy.activationPolicy() != .accessory {
            _ = policy.setActivationPolicy(.accessory)
        }
    }
}

/// An installed app inherits the open request's foreground or background placement. A controlled test GUI
/// checks in as an accessory and defers showing its window until AppKit has finished launching (B54).
nonisolated package enum InterfaceActivation: Sendable, Equatable {
    /// LaunchServices owns activation throughout the launch.
    case workspace
    /// An isolated copy can gain a Dock tile when someone explicitly activates it.
    case onceActive

    /// Whether the window waits to be ordered in until AppKit finishes launching.
    package var ordersWindowAtLaunchEnd: Bool { self == .onceActive }

    /// Only signed bundle configuration distinguishes a suite from an ordinary GUI. Test environment variables
    /// are ignored by a production bundle.
    package init(mark: SuiteMark, driver: SuiteDriverChoice) {
        switch (mark, driver) {
        case (.production, _): self = .workspace
        case (.suite("gui"), _), (.suite, .socket): self = .onceActive
        case (.suite, .none): self = .workspace
        }
    }
}

/// What the `instanceLock` phase made of this process.
nonisolated package enum InstanceStanding: Sendable {
    /// This process holds `app.lock` for its life: it is the UI.
    case interface(HeldRoleLock)
    /// A running UI holds `app.lock`: this process is a duplicate launch or an `ActivationRelay` activator.
    case activator
    /// The lock file could not be opened or locked.
    case lockUnavailable(errno: Int32)
}

/// What a UI-role process becomes after its `instanceLock` phase (PN 1.13, 1.8.7 step 3): the order is fixed here so
/// nothing of the UI exists before the standing is known.
///
/// | Standing | Effect |
/// |----------|--------|
/// | `interface` | the UI keeps its regular policy (suite copies follow `activation`), then `interface` builds it |
/// | `activator` | the duplicate adopts `.accessory`; `ActivatorRun` yields to the running UI and signals it; `interface` is never called, so no window, menu or Dock tile is created |
/// | `lockUnavailable` | nothing is built |
///
/// ```swift
/// switch InstanceStartup.start(standing, policy: NSApp, yielder: ApplicationLauncher(), signals: signals, recording: recording) { lock in compose(lock) } {
/// case .interface(let composition): run(composition)
/// case .activator, .lockUnavailable: exit(...)
/// }
/// ```
@MainActor
package enum InstanceStartup {
    /// Enters `standing` and builds the UI only for the process that holds `app.lock`.
    package static func start<Interface>(
        _ standing: InstanceStanding, policy: any ActivationPolicyControl, yielder: any InterfaceYielding, signals: any ProcessSignals,
        recording: any LaunchRecording, activation: InterfaceActivation = .workspace, interface: (HeldRoleLock) -> Interface
    ) -> InstanceStart<Interface> {
        switch standing {
        case .interface(let lock):
            if activation == .onceActive {
                InstanceGate.becomeAccessory(policy)
                policy.becomeRegularOnceActive()
            }
            recording.record(.interface(pid: ProcessInfo.processInfo.processIdentifier))
            return .interface(interface(lock))
        case .activator:
            let outcome = ActivatorRun.run(yielder: yielder, signals: signals, activation: activation)
            InstanceGate.becomeAccessory(policy)
            recording.record(.activator(outcome))
            return .activator(outcome)
        case .lockUnavailable(let code):
            Log.launch.fault("app.lock could not be opened: errno \(code, privacy: .public)")
            return .lockUnavailable(errno: code)
        }
    }
}

/// What `InstanceStartup` made of the process.
package enum InstanceStart<Interface> {
    /// The UI, built.
    case interface(Interface)
    /// An activator that yielded to the running UI; the process exits without a window.
    case activator(ActivatorOutcome)
    /// `app.lock` could not be opened; the process exits.
    case lockUnavailable(errno: Int32)
}

/// Takes `app.lock` for the UI role.
nonisolated package protocol AppLockTaking: Sendable {
    /// Takes `app.lock` under `paths`, retrying while another process holds it for `InstanceGate.lockRetry`.
    func takeAppLock(_ paths: FabricPaths) async -> RoleLockAttempt
}

/// `app.lock` through the runtime's `RoleLock` (backbone 3.1, 3.3), the same lock the agent probes, retried on the
/// continuous clock of its `TimeSource`, so a test on a manual clock moves through the 500 ms window by advancing it.
nonisolated package struct RoleLockTaker: AppLockTaking {
    /// The clocks the retry window is measured on.
    private let time: TimeSource

    /// A taker retrying on `time`.
    package init(time: TimeSource) {
        self.time = time
    }

    /// `RoleLock.acquireApp` with the phase's retry.
    package func takeAppLock(_ paths: FabricPaths) async -> RoleLockAttempt {
        await RoleLock.acquireApp(paths, retryFor: InstanceGate.lockRetry, time: time)
    }
}

/// Sets the process's activation policy: `NSApplication` in the app, a recorder in tests.
@MainActor
package protocol ActivationPolicyControl: AnyObject {
    /// The policy AppKit assigned at check-in.
    func activationPolicy() -> NSApplication.ActivationPolicy
    /// Sets the policy; true when AppKit accepted it.
    func setActivationPolicy(_ policy: NSApplication.ActivationPolicy) -> Bool
    /// Sets the policy to `.regular` the first time the app is active (now, if it already is).
    func becomeRegularOnceActive()
}

/// The application object sets its own policy.
extension NSApplication: ActivationPolicyControl {
    /// Turns `.regular` when the app first becomes active: a row's raise or macOS's activation for a notification's
    /// click (B54); later activations find it regular already.
    package func becomeRegularOnceActive() {
        guard !isActive else {
            _ = setActivationPolicy(.regular)
            return
        }
        FirstActivation.observation = NotificationObservation(
            center: .default, names: [NSApplication.didBecomeActiveNotification], object: self, delivery: .duringPost
        ) {
            let application = NSApplication.shared
            if application.activationPolicy() != .regular {
                _ = application.setActivationPolicy(.regular)
            }
            FirstActivation.observation = nil
        }
    }
}

/// The suite copy's wait for its first activation (B54), kept until that activation ends it.
@MainActor
private enum FirstActivation {
    /// The registration for `didBecomeActiveNotification`, while the copy has not been active yet.
    static var observation: NotificationObservation?
}

/// The activator of PN 1.8.7 step 3 (warm path): a UI-role process that found `app.lock` held becomes an accessory
/// and hands activation to the running UI (`yieldActivation(to:)`, then `activate(from:options:)`, the
/// primary order of W0-3), posts `activationRequested` so the running UI reads the new `activation_request` rows
/// (PN 1.8.7 step 4), and exits without creating a window. When macOS refuses the activation the running UI still
/// navigates on the signal and asks for attention itself (W0-3 fallback, `ActivationQueue`).
///
/// ```swift
/// let outcome = ActivatorRun.run(yielder: ApplicationLauncher(), signals: DistributedProcessSignals())
/// exit(EXIT_SUCCESS)
/// ```
@MainActor
package enum ActivatorRun {
    /// Yields to the running UI and signals it; returns what the yield did.
    package static func run(yielder: any InterfaceYielding, signals: any ProcessSignals, activation: InterfaceActivation = .workspace) -> ActivatorOutcome {
        let outcome: ActivatorOutcome = switch activation {
        case .workspace: yielder.yieldToRunningInterface()
        case .onceActive: .signalledInBackground
        }
        signals.post(.activationRequested)
        Log.launch.notice("this launch is an activator: \(cases: outcome); exiting without a window")
        return outcome
    }
}

/// Hands activation to the running UI role: FabricPlatform's `ApplicationLauncher`, a recorder in tests.
@MainActor
package protocol InterfaceYielding: AnyObject {
    /// Yields this process's activation to the running UI role and asks macOS to activate it.
    func yieldToRunningInterface() -> ActivatorOutcome
}

/// The platform launcher's warm path.
extension ApplicationLauncher: InterfaceYielding {}
