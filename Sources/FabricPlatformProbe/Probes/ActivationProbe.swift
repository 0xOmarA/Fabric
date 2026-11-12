internal import AppKit
internal import FabricCore

/// `openFreshInstance`, the platform half of `ActivationRelay` (PN 1.8.7; PN-P3, W0-3): launch a new UI-role
/// process of this bundle with the activation argument, whether or not a UI role already runs.
@MainActor
enum ActivationProbe {
    /// The sequence a relay of a notification response passes; commands from the suite pass their own.
    static let responseSequence = 1

    /// Opens a fresh instance of the running bundle with `--activation <sequence>` and the run's window-screen request
    /// and signpost switch (`ProbeWindowScreen`, `LaunchForwarding`, which LaunchServices would otherwise drop), and reports `launched` with the
    /// launched pid, or `failed` with the error. Once it is launched, this process hands it the activation (`ActivationHandOver`): macOS activates
    /// the headless role that received a notification click (PN-M2), so without the hand-over the launched UI role is
    /// put behind it. While the run asks for the built-in display neither the launch nor the hand-over activates
    /// anything (`ProbeFocus`).
    static func openFreshInstance(sequence: Int, then report: @escaping @Sendable ([String: String]) -> Void) {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.activates = ProbeFocus.mayActivate
        configuration.arguments = [ProbeInvocation.activationOption, String(sequence)]
        configuration.environment = LaunchForwarding.variables(from: ProbeWindowScreen.environment())
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { application, error in
            if let application {
                DispatchQueue.main.async {
                    ActivationHandOver.start(to: application)
                }
            }
            let values: [String: String?] = [
                "outcome": application == nil ? "failed" : "launched",
                "sequence": String(sequence),
                "launchedPid": application.map { String($0.processIdentifier) },
                "error": error.map { String(describing: $0) },
            ]
            report(values.compactMapValues { $0 })
        }
    }
}

/// Hands this process's activation to a launched UI-role process: at once, and again each time macOS activates this
/// process during the next five seconds, because the activation macOS gives the process a notification response was
/// delivered to can arrive after the launched process asked for its own (PN-M2).
@MainActor
final class ActivationHandOver {
    /// How long a later activation of this process is still handed over.
    private static let window = DispatchTimeInterval.seconds(5)

    /// The launched UI-role process.
    private let target: NSRunningApplication
    /// The observer of this process's activation while the window is open.
    private var observer: (any NSObjectProtocol)?

    /// A hand-over to `target` that has not started.
    private init(target: NSRunningApplication) {
        self.target = target
    }

    /// Hands the activation to `target` now and on every activation of this process within the window; nothing while
    /// this process may not activate (`ProbeFocus.mayActivate`).
    static func start(to target: NSRunningApplication) {
        guard ProbeFocus.mayActivate else {
            return
        }
        let handOver = ActivationHandOver(target: target)
        handOver.perform()
        handOver.observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                handOver.perform()
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + window) {
            MainActor.assumeIsolated {
                handOver.stop()
            }
        }
    }

    /// Lets `target` take the activation and asks for it on its behalf.
    private func perform() {
        NSApplication.shared.yieldActivation(to: target)
        target.activate(from: .current)
    }

    /// Stops watching this process's activation.
    private func stop() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
    }
}
