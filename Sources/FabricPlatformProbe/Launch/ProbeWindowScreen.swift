internal import FabricCore
internal import FabricUI
internal import Foundation

/// The window-screen request of a probe process (`WindowScreenRequest`): its own environment's, or, when it was started
/// without one, the one the suite left in the results folder (`WindowScreenRequest.fileName`). launchd starts the
/// headless role from the job `SMAppService` registered, with none of the run's environment, so the UI roles the headless
/// role launches (`ActivationProbe`, `ApplicationLauncher`) get the request from here.
enum ProbeWindowScreen {
    /// The environment of this process with the stored request taken on, for the bundle at `bundleURL`.
    static func environment(bundleURL: URL = Bundle.main.bundleURL) -> [String: String] {
        let file = ProbeRecorder(bundleURL: bundleURL, role: .agent).folder.appending(path: WindowScreenRequest.fileName)
        return WindowScreenRequest.adopting(try? String(contentsOf: file, encoding: .utf8))
    }

    /// The window placement of a UI role: over `environment()`, so a role macOS starts itself (a notification click
    /// with only the headless role running, the Dock, opening the scratch bundle by identifier), with none of the run's
    /// environment, still keeps its windows on the built-in display.
    @MainActor
    static func placement(bundleURL: URL = Bundle.main.bundleURL) -> WindowScreenPlacement {
        WindowScreenPlacement(environment: environment(bundleURL: bundleURL), screens: PlacementScreen.attached)
    }
}
