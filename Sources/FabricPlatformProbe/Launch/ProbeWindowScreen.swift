internal import FabricCore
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
}
