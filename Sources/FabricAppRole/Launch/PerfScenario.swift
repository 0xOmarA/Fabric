internal import FabricCore
package import FabricJSON
package import Foundation
internal import os

/// The app scenarios of the benchmark harness (ES 1.10, ES-S4) a bench bundle runs: `--perf-scenario <name>
/// --perf-root <seeded root>` launches the app on the seeded data root; the app runs the scenario, writes its result as
/// JSON into that root and quits. Only bundles whose build compiled the benchmark arguments in read them
/// (`AppLaunchOptions`).
///
/// | Scenario | Result |
/// |----------|--------|
/// | `app.coldLaunch` (ES-B1) | the `CLOCK_UPTIME_RAW` instant of the first frame and the rooms it showed; the launcher subtracts its own reading taken before the launch, so process start and dyld are included |
/// | `app.roomSwitchWarm` (ES-B2), `app.roomSwitchCold` (ES-B3) | each switch's time from the room's opening (as a click opens it) to the display refresh that shows its rows |
/// | `app.scroll10k` (ES-B4) | the display link's intervals and each refresh's main-thread work while the timeline scrolls at a fixed speed |
/// | `app.typing` (ES-B5) | each keystroke's main-thread time (the insertion plus the refreshes until the next key) at 30 keys/s while 50 sends/s are recorded in another room |
/// | `app.sendEcho` (ES-B6) | each send's time from Return to the refresh that shows its echo |
/// | `app.idleCPU` (ES-B11) | the process's CPU time and the wall time of each phase: frontmost and static, occluded, minimised |
/// | `app.memory` (ES-B13) | the physical footprint `/usr/bin/footprint` reads once the room list and one room are shown and the app is idle |
///
/// `app.mediaScroll` (ES-B14) is refused with its reason: the window composes each account's media repository, but the
/// offline bench root has no server to download 2,000 photos and voice messages from and nothing seeds their bytes into
/// its media caches yet, so photo rows would never decode and the scenario would measure nothing (ES 1.10). Any other
/// `app.*` name is refused with a result naming it unknown, so a launcher never waits for a run that cannot happen.
///
/// ```swift
/// let recording = PerfScenarioRecording(base: recording, name: "app.coldLaunch", root: root) { NSApp.terminate(nil) }
/// ```
nonisolated package final class PerfScenarioRecording: LaunchRecording {
    /// The scenarios this build runs.
    package static var known: Set<String> {
        Set(PerfScenarioName.allCases.map(\.rawValue))
    }

    /// The scenarios this build refuses, with the reason it gives.
    package static let refused: [String: String] = [
        "app.mediaScroll": "not measurable: the offline bench root has no media seeded into its caches, so photo rows never decode (ES 1.10)"
    ]

    /// The recording milestones also go to.
    private let base: any LaunchRecording
    /// The scenario, when this build runs it.
    package let scenario: PerfScenarioName?
    /// The name asked for.
    private let name: String
    /// Where the result is written.
    package let result: URL
    /// Ends the app once the result is written.
    private let finish: @Sendable () -> Void

    /// A recording of scenario `name` over the seeded `root`, ending the app through `finish`.
    package init(base: any LaunchRecording, name: String, root: URL, finish: @escaping @Sendable () -> Void) {
        self.base = base
        self.name = name
        scenario = PerfScenarioName(rawValue: name)
        result = root.appending(path: "\(name).json", directoryHint: .notDirectory)
        self.finish = finish
        guard scenario != nil else {
            write(["scenario": .string(name), "error": .string(Self.refused[name] ?? "unknown scenario")])
            finish()
            return
        }
    }

    /// Passes the milestone on; the first frame of `app.coldLaunch` writes its result and ends the app.
    package func record(_ milestone: LaunchMilestone) {
        base.record(milestone)
        guard scenario == .coldLaunch, case .firstFrame(let instant, let rooms) = milestone else {
            return
        }
        complete([
            "firstFrameUptimeNanoseconds": .string(String(instant.nanoseconds)), "rooms": .number(JSONNumber(Int64(rooms))),
        ])
    }

    /// Writes the result of a scenario the window drove (`members` beside the scenario's name) and ends the app.
    package func complete(_ members: [String: JSONValue]) {
        write(members.merging(["scenario": .string(name)]) { _, scenario in scenario })
        finish()
    }

    /// Writes the result file.
    private func write(_ members: [String: JSONValue]) {
        var object = JSONObject()
        for (key, value) in members.sorted(by: { $0.key < $1.key }) {
            object[JSONKey(key)] = value
        }
        do {
            try Data(JSONValue.object(object).encoded()).write(to: result)
        } catch {
            Log.launch.error("the scenario result could not be written: \(String(describing: error), privacy: .public)")
        }
    }
}

/// The `app.*` scenarios this build runs (ES 1.10 table).
nonisolated package enum PerfScenarioName: String, Sendable, CaseIterable {
    /// ES-B1.
    case coldLaunch = "app.coldLaunch"
    /// ES-B2.
    case roomSwitchWarm = "app.roomSwitchWarm"
    /// ES-B3.
    case roomSwitchCold = "app.roomSwitchCold"
    /// ES-B4.
    case scroll10k = "app.scroll10k"
    /// ES-B5.
    case typing = "app.typing"
    /// ES-B6.
    case sendEcho = "app.sendEcho"
    /// ES-B11.
    case idleCPU = "app.idleCPU"
    /// ES-B13.
    case memory = "app.memory"

    /// Whether the scenario's result needs the window's refreshes timed (`FrameMeter`).
    package var measuresFrames: Bool {
        switch self {
        case .scroll10k, .typing: true
        case .coldLaunch, .roomSwitchWarm, .roomSwitchCold, .sendEcho, .idleCPU, .memory: false
        }
    }
}

/// The scenario a bench bundle's composition drives after the first frame.
package enum PerfScenarioRun {
    /// None (every other bundle, and `app.coldLaunch`, which ends at the first frame).
    case none
    /// Drive `name` at `pacing`, timing refreshes with `meter`, and complete `recording` with the result.
    case drive(PerfScenarioName, recording: PerfScenarioRecording, meter: FrameMeter, pacing: PerfScenarioPacing)
}
