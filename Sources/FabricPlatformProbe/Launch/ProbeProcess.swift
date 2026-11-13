internal import FabricCore
internal import FabricUI
internal import Foundation
internal import os

/// Chooses what this process is and hands control to it; nothing returns from here.
@MainActor
enum ProbeProcess {
    /// Selects the role with `LaunchRole.select` (which itself exits with `EX_USAGE` on a malformed role
    /// argument), then the probe invocation, and runs it. The probe only works from inside a bundle, because every
    /// platform behaviour it checks belongs to the bundle identity; started bare it exits with `EX_CONFIG`, and so does
    /// a role whose results folder names no backend (`ProbeBackend.read`). Before anything else it takes on the run
    /// settings the suite left in the results folder (`ProbeWindowScreen.adoptIntoProcess`), so a role launchd or macOS
    /// started without the run's environment makes no signposts in a quiet run either.
    static func run(_ arguments: [String]) async -> Never {
        refuseAChannelIdentity()
        ProbeWindowScreen.adoptIntoProcess()
        let role = LaunchRole.select(arguments)
        let invocation = invocation(arguments, role: role)
        let bundle = Bundle.main
        guard let bundleIdentifier = bundle.bundleIdentifier else {
            Log.platform.fault("platform probe started outside a bundle")
            exit(EX_CONFIG)
        }
        switch invocation {
        case .headless:
            let recorder = ProbeRecorder(bundleURL: bundle.bundleURL, role: .agent)
            let role = HeadlessProbeRole(
                recorder: recorder, bundleIdentifier: bundleIdentifier,
                operations: operations(in: recorder.folder, bundleIdentifier: bundleIdentifier))
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await AccessListenerHost.runIfRequested(recorder: recorder, bundleIdentifier: bundleIdentifier) }
                await role.run()
            }
            exit(EX_SOFTWARE)
        case .interface(let activation):
            WindowScreenWatch.installForProcess(placement: ProbeWindowScreen.placement())
            let recorder = ProbeRecorder(bundleURL: bundle.bundleURL, role: .app)
            await InterfaceProbeRole(
                recorder: recorder, bundleIdentifier: bundleIdentifier,
                operations: operations(in: recorder.folder, bundleIdentifier: bundleIdentifier), activation: activation
            ).run()
        case .glassShell:
            WindowScreenWatch.installForProcess(placement: ProbeWindowScreen.placement())
            await GlassShellRole(recorder: ProbeRecorder(bundleURL: bundle.bundleURL, role: .app), bundleIdentifier: bundleIdentifier).run()
        case .oneShot(let probe):
            OneShotRunner(
                recorder: ProbeRecorder(bundleURL: bundle.bundleURL, role: .oneShot), bundleIdentifier: bundleIdentifier
            ).run(probe)
        }
    }

    /// Refuses, before anything else, a probe bundle that carries a channel's identifier, marked as a test copy or not
    /// (the probe is never the real app): the probe reads no data root, and under that identifier its background item,
    /// notifications, keychain items and process signals would be the real app's (`SuiteIsolation.checkIdentity`). The
    /// `platform` suite's bundle is `app.fabric.mac.platformtest`.
    private static func refuseAChannelIdentity() {
        guard let identifier = Bundle.main.bundleIdentifier else {
            return
        }
        do {
            try SuiteIsolation.checkIdentity(mark: .suite("platform"), bundleIdentifier: identifier)
        } catch {
            SuiteIsolation.refuse(error)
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

    /// The operations of the backend the results folder names; a missing or unknown backend, or adapters that cannot
    /// be created, is logged as a `fault` and exits with `EX_CONFIG`, so the suite times out naming the missing launch
    /// instead of observing the wrong backend.
    private static func operations(in folder: URL, bundleIdentifier: String) -> any ProbeOperations {
        do {
            switch try ProbeBackend.read(in: folder) {
            case .platformCalls:
                return PlatformCallOperations(bundleIdentifier: bundleIdentifier)
            case .productionAdapters:
                return try AdapterOperations(bundleIdentifier: bundleIdentifier)
            }
        } catch {
            Log.platform.fault("platform probe has no backend: \(String(describing: error), privacy: .public)")
            exit(EX_CONFIG)
        }
    }
}
