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
/// | `app.idleCPU` (ES-B11) | the process's CPU time and the wall time of each phase: frontmost and static, occluded, minimised; on screen only with the owner at the Mac (`--perf-owner-present`), since it brings the app to the front |
/// | `app.memory` (ES-B13) | the physical footprint the app reads of itself (`proc_pid_rusage`) once the room list and one room are shown and the app is idle |
/// | `app.mediaScroll` (ES-B14) | the footprint before, at its peak and after scrolling the media room to its oldest row and back, the most media interest the timeline held at once and the rows one screen shows |
/// | `app.threadOpen` (ES-B20) | each thread card's open (as the replies bar opens it) to the refresh that shows its replies: every thread of the first room cold, then the last ones opened again warm |
/// | `app.firstSyncLargeAccount` (ES-B18) | on a root with no account: the sign-in form signs in with the password the root's `app.firstSyncLargeAccount.sign-in.json` gives (`FirstSyncSignIn`), and the times from the refresh after the server issued the token to the refresh that shows the room list's first 60 rooms, and to the store's `initialized` |
///
/// Any other `app.*` name is refused with a result naming it unknown, so a launcher never waits for a run that cannot
/// happen.
///
/// ```swift
/// let recording = PerfScenarioRecording(base: recording, name: "app.coldLaunch", root: root) { NSApp.terminate(nil) }
/// ```
nonisolated package final class PerfScenarioRecording: LaunchRecording {
    /// The scenarios this build runs.
    package static var known: Set<String> {
        Set(PerfScenarioName.allCases.map(\.rawValue))
    }


    /// The recording milestones also go to.
    private let base: any LaunchRecording
    /// The scenario, when this build runs it.
    package let scenario: PerfScenarioName?
    /// The name asked for.
    private let name: String
    /// The seeded root the scenario runs over.
    package let root: URL
    /// Where the result is written.
    package let result: URL
    /// Ends the app once the result is written.
    private let finish: @Sendable () -> Void

    /// A recording of scenario `name` over the seeded `root`, ending the app through `finish`.
    package init(base: any LaunchRecording, name: String, root: URL, finish: @escaping @Sendable () -> Void) {
        self.base = base
        self.name = name
        self.root = root
        scenario = PerfScenarioName(rawValue: name)
        result = root.appending(path: "\(name).json", directoryHint: .notDirectory)
        self.finish = finish
        guard scenario != nil else {
            write(["scenario": .string(name), "error": "unknown scenario"])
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
    /// ES-B14.
    case mediaScroll = "app.mediaScroll"
    /// ES-B20.
    case threadOpen = "app.threadOpen"
    /// ES-B18.
    case firstSyncLargeAccount = "app.firstSyncLargeAccount"

    /// Whether the scenario's result needs the window's refreshes timed (`FrameMeter`).
    package var measuresFrames: Bool {
        switch self {
        case .scroll10k, .typing: true
        case .coldLaunch, .roomSwitchWarm, .roomSwitchCold, .sendEcho, .idleCPU, .memory, .mediaScroll, .threadOpen, .firstSyncLargeAccount: false
        }
    }
}

/// The scenario a bench bundle's composition drives after the first frame.
package enum PerfScenarioRun {
    /// None (every other bundle, and `app.coldLaunch`, which ends at the first frame).
    case none
    /// Drive `name` at `pacing`, timing refreshes with `meter`, measuring with `readings`, with the owner at the Mac or not
    /// as `attendance` says, and complete `recording` with the result.
    case drive(
        PerfScenarioName, recording: PerfScenarioRecording, meter: FrameMeter, pacing: PerfScenarioPacing, readings: any PerfReadings,
        attendance: PerfAttendance = .unattended)
}

/// The sign-in `app.firstSyncLargeAccount` makes (ES-B18): the server, user and password of the seeded large account,
/// which the launcher writes into the scenario's root as `app.firstSyncLargeAccount.sign-in.json`
/// (`{"server": ..., "user": ..., "password": ...}`) for a seeded account on a server of its own on loopback.
nonisolated package struct FirstSyncSignIn: Sendable, Equatable {
    /// The file's name in the root.
    package static let fileName = "app.firstSyncLargeAccount.sign-in.json"

    /// What the server field is given.
    package let server: String
    /// The user name field.
    package let user: String
    /// The password field.
    package let password: String

    /// A sign-in from its fields.
    package init(server: String, user: String, password: String) {
        self.server = server
        self.user = user
        self.password = password
    }

    /// The sign-in the file in `root` gives; nil when it is missing or not of that form.
    package static func read(in root: URL) -> FirstSyncSignIn? {
        guard let data = try? Data(contentsOf: root.appending(path: fileName, directoryHint: .notDirectory)),
            let view = try? JSONDocument.parse(Array(data)).root,
            let server = try? view.decode(String.self, at: "server"), let user = try? view.decode(String.self, at: "user"),
            let password = try? view.decode(String.self, at: "password")
        else {
            return nil
        }
        return FirstSyncSignIn(server: server, user: user, password: password)
    }
}
