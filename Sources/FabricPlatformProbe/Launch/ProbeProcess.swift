internal import FabricCore
internal import Foundation
internal import os

/// Chooses what this process is and hands control to it; nothing returns from here.
@MainActor
enum ProbeProcess {
    /// Selects the role with `LaunchRole.select` (which itself exits with `EX_USAGE` on a malformed role
    /// argument), then the probe invocation, and runs it. The probe only works from inside a bundle, because every
    /// platform behaviour it checks belongs to the bundle identity; started bare it exits with `EX_CONFIG`.
    static func run(_ arguments: [String]) -> Never {
        let role = LaunchRole.select(arguments)
        let invocation = invocation(arguments, role: role)
        let bundle = Bundle.main
        guard let bundleIdentifier = bundle.bundleIdentifier else {
            Log.platform.fault("platform probe started outside a bundle")
            exit(EX_CONFIG)
        }
        switch invocation {
        case .headless:
            HeadlessProbeRole(
                recorder: ProbeRecorder(bundleURL: bundle.bundleURL, role: .agent), bundleIdentifier: bundleIdentifier
            ).run()
        case .interface(let activation):
            InterfaceProbeRole(
                recorder: ProbeRecorder(bundleURL: bundle.bundleURL, role: .app), bundleIdentifier: bundleIdentifier,
                activation: activation
            ).run()
        case .oneShot(let probe):
            OneShotRunner(
                recorder: ProbeRecorder(bundleURL: bundle.bundleURL, role: .oneShot), bundleIdentifier: bundleIdentifier
            ).run(probe)
        }
    }

    /// The parsed invocation; a refused argument list is logged as a `fault` and exits with `EX_USAGE` before
    /// any probe code runs, like `LaunchRole.select` does for role arguments.
    private static func invocation(_ arguments: [String], role: LaunchRole) -> ProbeInvocation {
        do {
            return try ProbeInvocation.parse(arguments, role: role)
        } catch {
            Log.platform.fault("platform probe refused its arguments: \(String(describing: error), privacy: .public)")
            exit(EX_USAGE)
        }
    }
}
