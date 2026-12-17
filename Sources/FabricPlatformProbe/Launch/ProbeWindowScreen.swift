internal import FabricCore
internal import FabricPlatform
internal import Foundation
internal import os

/// The run settings of a probe process (`LaunchForwarding`: the window-screen request and the signpost switch): its own
/// environment's, or, for each one it was started without, the one the suite left in the results folder
/// (`LaunchForwarding.storedFiles`). launchd starts the headless role from the job `SMAppService` registered, with none
/// of the run's environment, so every role reads its signpost switch from here before its first signposter
/// (`adoptIntoProcess`), and the UI roles it launches (`ActivationProbe`, `ApplicationLauncher`) get both settings from
/// here.
enum ProbeWindowScreen {
    /// The environment of this process with the stored settings taken on, for the bundle at `bundleURL`.
    static func environment(bundleURL: URL = Bundle.main.bundleURL) -> [String: String] {
        let folder = ProbeRecorder(bundleURL: bundleURL, role: .agent).folder
        return LaunchForwarding.adopting { name in try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }
    }

    /// Reads this process's signpost switch from `environment()` (`SignpostSwitch.adoptForProcess`), so a role
    /// launchd or macOS started without the run's environment makes no signposts in a quiet run. Called first thing,
    /// before any signposter; a switch already read is logged as a `fault`.
    static func adoptIntoProcess(bundleURL: URL = Bundle.main.bundleURL) {
        if !SignpostSwitch.adoptForProcess(environment(bundleURL: bundleURL)) {
            Log.platform.fault("platform probe read its signpost switch before taking on the run's")
        }
    }

    /// The window placement of a UI role: over `environment()`, so a role macOS starts itself (a notification click
    /// with only the headless role running, the Dock, opening the scratch bundle by identifier), with none of the run's
    /// environment, still keeps its windows on the built-in display.
    @MainActor
    static func placement(bundleURL: URL = Bundle.main.bundleURL) -> WindowScreenPlacement {
        WindowScreenPlacement(environment: environment(bundleURL: bundleURL), screens: PlacementScreen.attached)
    }
}
