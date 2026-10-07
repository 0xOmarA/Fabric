internal import FabricCore
internal import FabricJSON
package import Foundation
internal import os

/// The app scenarios of the benchmark harness (ES 1.10) a bench bundle runs: `--perf-scenario <name> --perf-root
/// <seeded root>` launches the app on the seeded data root, the app writes the scenario's result as JSON into that
/// root and quits. Only bundles whose build compiled the benchmark arguments in read them (`AppLaunchOptions`).
///
/// | Scenario | Result |
/// |----------|--------|
/// | `app.coldLaunch` (ES-B1) | the `CLOCK_UPTIME_RAW` instant of the first frame and the rooms it showed; the launcher subtracts its own reading taken before the launch, so process start and dyld are included |
///
/// Other `app.*` names are refused with a result naming the scenario as unknown, so a launcher never waits for a run
/// that cannot happen.
///
/// ```swift
/// let recording = PerfScenarioRecording(base: recording, name: "app.coldLaunch", root: root) { NSApp.terminate(nil) }
/// ```
nonisolated package final class PerfScenarioRecording: LaunchRecording {
    /// The scenarios this build runs.
    package static let known: Set<String> = ["app.coldLaunch"]

    /// The recording milestones also go to.
    private let base: any LaunchRecording
    /// The scenario.
    private let name: String
    /// Where the result is written.
    package let result: URL
    /// Ends the app once the result is written.
    private let finish: @Sendable () -> Void

    /// A recording of scenario `name` over the seeded `root`, ending the app through `finish`.
    package init(base: any LaunchRecording, name: String, root: URL, finish: @escaping @Sendable () -> Void) {
        self.base = base
        self.name = name
        result = root.appending(path: "\(name).json", directoryHint: .notDirectory)
        self.finish = finish
        guard Self.known.contains(name) else {
            write(["scenario": .string(name), "error": "unknown scenario"])
            finish()
            return
        }
    }

    /// Passes the milestone on; the first frame of `app.coldLaunch` writes its result and ends the app.
    package func record(_ milestone: LaunchMilestone) {
        base.record(milestone)
        guard name == "app.coldLaunch", case .firstFrame(let instant, let rooms) = milestone else {
            return
        }
        write([
            "scenario": .string(name), "firstFrameUptimeNanoseconds": .string(String(instant.nanoseconds)),
            "rooms": .number(JSONNumber(Int64(rooms))),
        ])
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
