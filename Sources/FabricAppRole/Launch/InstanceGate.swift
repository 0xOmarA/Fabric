package import AppKit
package import FabricCore
package import FabricPlatform
package import FabricRuntime
package import FabricStore
internal import os

/// The UI role's `instanceLock` phase (PN 1.13, 1.8.7 step 3; ES 1.8.10): every UI-role process starts with activation
/// policy `.accessory` (no Dock tile, menu bar or switcher entry, yet able to be active and to yield activation) and
/// tries `app.lock` for 500 ms before `finishLaunching`.
///
/// | `app.lock` | Standing | What follows |
/// |------------|----------|--------------|
/// | taken | `interface` | the policy becomes `.regular`, so the UI's own Dock tile appears exactly once, and the app runs |
/// | held by a running UI | `activator` | the policy stays `.accessory`; the process yields activation to the running UI, posts `activationRequested` and exits without a window (`ActivatorRun`) |
/// | cannot be opened | `lockUnavailable` | the process logs a fault and exits: a UI without the lock could run twice on one root |
///
/// Taking the lock and deciding are separate so the decision is pure and the blocking wait stays in the role's entry
/// point, which owns the only task that may run before the run loop.
///
/// ```swift
/// let standing = InstanceGate.standing(of: await RoleLockTaker(time: time).takeAppLock(paths))
/// InstanceGate.enter(standing, policy: NSApplication.shared)
/// ```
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

    /// Switches the activation policy for `standing`: `.regular` for the UI, at once or, for a copy started for a suite
    /// run, once it first becomes active (`activation`); untouched (`.accessory`) otherwise.
    @MainActor
    package static func enter(_ standing: InstanceStanding, policy: any ActivationPolicyControl, activation: InterfaceActivation = .atCheckIn) {
        switch standing {
        case .interface:
            switch activation {
            case .atCheckIn:
                _ = policy.setActivationPolicy(.regular)
            case .onceActive:
                policy.becomeRegularOnceActive()
            }
        case .activator, .lockUnavailable:
            break
        }
    }
}

/// When the UI's activation policy becomes `.regular` (B54). A process that turns `.regular` while macOS has just seen
/// real input (`allDisabled=1` at its check-in) is brought to the front by macOS about 300 ms later, whatever it asked
/// at launch; a person launching Fabric wants exactly that, a copy a suite starts in the background must never take the
/// front by itself.
nonisolated package enum InterfaceActivation: Sendable, Equatable {
    /// At check-in, as every launch of the shipping app, and a suite bundle started without the suite driver.
    case atCheckIn
    /// The first time the app becomes active: a copy started for a suite run (it carries the suite driver) stays an
    /// accessory until a row brings it forward or macOS activates it (a notification's click), then gains its Dock tile
    /// and menu bar.
    case onceActive

    /// Whether the window shell waits for AppKit's end of launch to be ordered in (`AppComposition.ordersWindowAtLaunchEnd`):
    /// a copy that must never take the front by itself has no window on screen while AppKit launches it.
    package var ordersWindowAtLaunchEnd: Bool {
        self == .onceActive
    }

    /// The activation of a launch whose suite driver choice is `driver`: only a suite bundle's run with its own driver
    /// socket waits; the shipping app's options never carry one (`AppLaunchOptions.read`).
    package init(driver: SuiteDriverChoice) {
        switch driver {
        case .none: self = .atCheckIn
        case .socket: self = .onceActive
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
/// | `interface` | the policy becomes `.regular`, then `interface` builds the UI |
/// | `activator` | the policy stays `.accessory`; `ActivatorRun` yields to the running UI and signals it; `interface` is never called, so no window, menu or Dock tile is created |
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
        recording: any LaunchRecording, activation: InterfaceActivation = .atCheckIn, interface: (HeldRoleLock) -> Interface
    ) -> InstanceStart<Interface> {
        InstanceGate.enter(standing, policy: policy, activation: activation)
        switch standing {
        case .interface(let lock):
            recording.record(.interface(pid: ProcessInfo.processInfo.processIdentifier))
            return .interface(interface(lock))
        case .activator:
            let outcome = ActivatorRun.run(yielder: yielder, signals: signals)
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

/// The activator of PN 1.8.7 step 3 (warm path): a UI-role process that found `app.lock` held never becomes a regular
/// application; it hands activation to the running UI (`yieldActivation(to:)`, then `activate(from:options:)`, the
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
    package static func run(yielder: any InterfaceYielding, signals: any ProcessSignals) -> ActivatorOutcome {
        let outcome = yielder.yieldToRunningInterface()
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
