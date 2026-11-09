import AppKit
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// ES-S4: the `app.*` benchmarks on the bench bundle (ES 1.10; ES-B1 to ES-B6, ES-B11, ES-B13, ES-B14, ES-B18, ES-B20), each launched
/// by LaunchServices with `--perf-scenario <name> --perf-root <seeded root>` over a root seeded for it (`SeedPlan`); the
/// app drives its window through the scenario, writes the samples and quits (ES-B14 too: the media room's thumbnails
/// are seeded into the account's media cache, as the offline root has no server).
///
/// A report suite (owner decision 18, docs/TESTING.md rule 4): the figures go into the release report (`ReportRun`)
/// beside their BB 9.1 targets and never fail a run; the counted tests of the ui suite gate the work behind them. A
/// test still fails on what the scenario must do (the first page shows 60 rooms, the media scroll reaches both ends and
/// holds media interest within five screens). Only `scripts/test.sh report` with `gui --opt-in` runs it, the owner at
/// the Mac (the windows come on screen and the sealing items go into the login keychain). The app's window goes on the
/// built-in display when the run asks for it (`FABRIC_WINDOW_SCREEN`). `app.idleCPU` brings the app forward for its
/// frontmost phase, floats a window over it and sends it to the Dock, so it runs only when the owner marks by hand that
/// they are at the Mac (`OwnerAtTheMac`, never in a queue job) and its launch says so (`--perf-owner-present`); without
/// that the bundle refuses the scenario on screen.
@Suite(.scratchDirectory, .serialized, .enabled(if: GuiSuite.isOptedIn), .reportRun)
struct AppGuiReportTests {
    /// ES-B1 `app.coldLaunch` over a root seeded with 2,000 rooms: five launches, each timed from the launcher's
    /// `CLOCK_UPTIME_RAW` reading to the first frame (targets p50 250 ms, p95 350 ms), with the first page of rooms shown.
    @Test @MainActor func appColdLaunchOnTheBenchBundleReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 2_000))
        defer { bench.cleanUp() }
        var samples: [Int64] = []
        var rooms: [Int64] = []

        // Act
        for _ in 0..<5 {
            let before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let line = try await bench.run("app.coldLaunch")
            samples.append(Int64(truncatingIfNeeded: (UInt64(try line.decode(String.self, at: "firstFrameUptimeNanoseconds")) ?? 0) &- before))
            rooms.append(try line.decode(Int64.self, at: "rooms"))
        }

        // Assert
        #expect(rooms.allSatisfy { $0 == 60 })
        try ReportRun.record(try ReportFigure(scenario: "app.coldLaunch", unit: .nanoseconds, samples: samples, target: FigureTarget(.p95, limit: 350_000_000)))
    }

    /// ES-B2 `app.roomSwitchWarm` among five rooms of 50 messages: from opening a room to the refresh that shows its
    /// rows (target p95 16 ms).
    @Test @MainActor func appRoomSwitchWarmReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 5, messagesPerRoom: 50))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.roomSwitchWarm")
        let samples = try BenchRun.samples(line, "switchSamples")

        // Assert
        #expect(!samples.isEmpty)
        try ReportRun.record(try ReportFigure(scenario: "app.roomSwitchWarm", unit: .nanoseconds, samples: samples, target: FigureTarget(.p95, limit: 16_000_000)))
    }

    /// ES-B3 `app.roomSwitchCold` into three rooms of 100,000 events each, never shown before (target p95 60 ms).
    @Test @MainActor func appRoomSwitchColdReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 3, largeRooms: 3, largeRoomMessages: 100_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.roomSwitchCold")
        let samples = try BenchRun.samples(line, "switchSamples")

        // Assert
        #expect(!samples.isEmpty)
        try ReportRun.record(try ReportFigure(scenario: "app.roomSwitchCold", unit: .nanoseconds, samples: samples, target: FigureTarget(.p95, limit: 60_000_000)))
    }

    /// ES-B4 `app.scroll10k` in a room of 10,000 mixed messages: the frame interval's p99 (target 8.3 ms), the frames
    /// over 16.7 ms (target none) and the main-thread work per frame's p99 (target 4 ms).
    @Test @MainActor func appScroll10kReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1, largeRooms: 1, largeRoomMessages: 10_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.scroll10k")
        let interval = try BenchRun.nanoseconds(line, "intervalP99")
        let work = try BenchRun.nanoseconds(line, "workP99")
        let slowFrames = try line.decode(Int64.self, at: "framesOver16ms")

        // Assert
        #expect(interval > 0)
        #expect(work > 0)
        try ReportRun.record(try ReportFigure(scenario: "app.scroll10k.intervalP99", unit: .nanoseconds, samples: [interval], target: FigureTarget(.p99, limit: 8_300_000)))
        try ReportRun.record(try ReportFigure(scenario: "app.scroll10k.workP99", unit: .nanoseconds, samples: [work], target: FigureTarget(.p99, limit: 4_000_000)))
        try ReportRun.record(try ReportFigure(scenario: "app.scroll10k.framesOver16ms", unit: .count, samples: [slowFrames]))
    }

    /// ES-B5 `app.typing` in a room of 10,000 members at 30 keys/s while 50 sends/s are recorded in another room:
    /// main-thread time per keystroke (target p99 8 ms).
    @Test @MainActor func appTypingReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 2, messagesPerRoom: 20, membersInFirstRoom: 10_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.typing")
        let keystroke = try BenchRun.nanoseconds(line, "keystrokeP99")

        // Assert
        #expect(keystroke > 0)
        try ReportRun.record(try ReportFigure(scenario: "app.typing.keystrokeP99", unit: .nanoseconds, samples: [keystroke], target: FigureTarget(.p99, limit: 8_000_000)))
    }

    /// ES-B6 `app.sendEcho`: from Return to the refresh that shows the echo (target p95 16 ms).
    @Test @MainActor func appSendEchoReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1, messagesPerRoom: 50))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.sendEcho")
        let echo = try BenchRun.nanoseconds(line, "echoP95")

        // Assert
        #expect(echo > 0)
        try ReportRun.record(try ReportFigure(scenario: "app.sendEcho.echoP95", unit: .nanoseconds, samples: [echo], target: FigureTarget(.p95, limit: 16_000_000)))
    }

    /// ES-B11 `app.idleCPU` with 1,000 rooms: the CPU share of each phase in parts per million (targets 2% frontmost and
    /// static, 0.5% occluded and minimised), with the run's CPU time `ps -o time=` read around it as a diagnostic. It takes
    /// the focus, so it runs only with the owner at the Mac (`OwnerAtTheMac`), and says so to the bundle.
    @Test(.enabled(if: OwnerAtTheMac.isPresent, OwnerAtTheMac.reason)) @MainActor func appIdleCPUReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1_000, messagesPerRoom: 1))
        defer { bench.cleanUp() }
        let phases = [IdlePhase(name: "frontmost", limit: 20_000), IdlePhase(name: "occluded", limit: 5_000), IdlePhase(name: "minimised", limit: 5_000)]

        // Act
        let observed = try await bench.runMeasuringCPU("app.idleCPU", arguments: ["--perf-owner-present"])
        let shares = try phases.map { phase in
            let member = try observed.line.member(JSONKey(phase.name))
            let cpu = Int64(try member.decode(String.self, at: "cpuNanoseconds")) ?? 0
            let wall = max(Int64(try member.decode(String.self, at: "wallNanoseconds")) ?? 1, 1)
            return Int64(truncatingIfNeeded: Int128(cpu) * 1_000_000 / Int128(wall))
        }

        // Assert
        #expect(shares.count == phases.count)
        for (phase, share) in zip(phases, shares) {
            try ReportRun.record(
                try ReportFigure(scenario: "app.idleCPU.\(phase.name)", unit: .partsPerMillion, samples: [share], target: FigureTarget(.median, limit: phase.limit)))
        }
        FileHandle.standardOutput.write(Data("ES-B11 diagnostics: ps -o time= reported \(observed.psSeconds) s for the run\n".utf8))
    }

    /// ES-B13 `app.memory` with 1,000 rooms holding 100,000 cached events, one room open and idle: physical footprint
    /// (target 200 MB).
    @Test @MainActor func appMemoryReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1_000, messagesPerRoom: 100))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.memory")
        let footprint = try line.decode(Int64.self, at: "physicalFootprintBytes")

        // Assert
        #expect(footprint > 0)
        try ReportRun.record(try ReportFigure(scenario: "app.memory", unit: .bytes, samples: [footprint], target: FigureTarget(.median, limit: 200 * 1_024 * 1_024)))
    }

    /// ES-B14 `app.mediaScroll` over 2,000 voice messages and 2,000 12 MP photos, scrolled to the oldest row and back:
    /// the scroll reaches both ends and holds media interest only within the visible screen and two screens on either
    /// side (checked), the peak footprint (target 400 MB) and the footprint left above where it started (target 10% of
    /// the start, read by the owner) are reported.
    @Test @MainActor func appMediaScrollReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1, photosAndVoicesInFirstRoom: 2_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.mediaScroll")
        let start = try line.decode(Int64.self, at: "startFootprintBytes")
        let end = try line.decode(Int64.self, at: "endFootprintBytes")
        let peak = try line.decode(Int64.self, at: "peakFootprintBytes")

        // Assert
        #expect(try line.decode(Bool.self, at: "reachedOldest"))
        #expect(try line.decode(Bool.self, at: "reachedNewest"))
        #expect(try line.decode(Int64.self, at: "maxHeldInterest") <= 5 * line.decode(Int64.self, at: "rowsPerScreen"))
        try ReportRun.record(try ReportFigure(scenario: "app.mediaScroll.peak", unit: .bytes, samples: [peak], target: FigureTarget(.median, limit: 400 * 1_024 * 1_024)))
        try ReportRun.record(try ReportFigure(scenario: "app.mediaScroll.leftAboveStart", unit: .bytes, samples: [end - start]))
    }

    /// ES-B20 `app.threadOpen` over 30 threads of 200 replies each in the first room: every thread's card opened once
    /// cold, then the last four again in turn, warm, each from the open (as the replies bar opens it) to the refresh that
    /// shows a reply (targets p95 60 ms cold and 16 ms warm, CR-W14-12). Every thread must be opened, and warm samples
    /// taken; the work behind them is gated by `ThreadCardWorkTests` (DESIGN.md R3-8).
    @Test @MainActor func appThreadOpenReport() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 2, messagesPerRoom: 20, threadsInFirstRoom: 30, repliesPerThread: 200))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.threadOpen")
        let cold = try BenchRun.samples(line, "coldSamples")
        let warm = try BenchRun.samples(line, "warmSamples")

        // Assert
        #expect(cold.count == 30)
        #expect(!warm.isEmpty)
        try ReportRun.record(try ReportFigure(scenario: "app.threadOpen.cold", unit: .nanoseconds, samples: cold, target: FigureTarget(.p95, limit: 60_000_000)))
        try ReportRun.record(try ReportFigure(scenario: "app.threadOpen.warm", unit: .nanoseconds, samples: warm, target: FigureTarget(.p95, limit: 16_000_000)))
    }

    /// ES-B18 `app.firstSyncLargeAccount` in the bundle's window (R2-PERFORMANCE-09, R3-PERFORMANCE-05; the owner's
    /// sliding-sync evidence): the seeded large account (`LargeAccount`: 3,000 rooms, 200 encrypted rooms of 300 members)
    /// on a tuwunel of its own on loopback, and the bench bundle on an empty root whose sign-in form signs in to it with
    /// the account's password (a new device, so the first sync starts from nothing). From the refresh after the server
    /// issued the token, the time to the refresh that shows the room list's first 60 rooms (target p95 10 s) and to the
    /// store's `initialized` (target 120 s). A reporting row: the main-thread clause is ES-B16's count, and a miss is the
    /// owner's sliding-sync trigger, never tuned away. The test fails only when the window never shows 60 rooms or the
    /// store never becomes `initialized`. The app writes the new account's sealing item under the run's test Keychain
    /// namespace, so this leg runs once build-W13-2-gui's test-only keychain is on develop (PLAN W13.2 notes).
    @Test @MainActor func appFirstSyncLargeAccountReport() async throws {
        // Arrange
        let large = try await LargeAccount.prepare(suite: "gui")
        let bundle = try AppBundleRig.assemble(suite: "bench")
        defer { AppBundleRig.unregister(bundle) }
        let root = try TestScratch.newFolder(named: "first-sync-root")
        let instance = try await TuwunelInstance.start(large.variant)

        // Act
        let line: JSONView
        do {
            let main = large.manifest.main
            let signIn = ["server": instance.baseURL.absoluteString, "user": main.userID.rawValue, "password": main.password]
            try JSONSerialization.data(withJSONObject: signIn).write(to: root.appending(path: "app.firstSyncLargeAccount.sign-in.json"))
            line = try await BenchRun.run("app.firstSyncLargeAccount", of: bundle, on: root, keychainRun: "w132-\(UUID().uuidString.prefix(8).lowercased())")
        } catch {
            await instance.stop(retaining: .keep)
            throw error
        }
        await instance.stop()
        let firstRooms = try BenchRun.nanoseconds(line, "firstRoomsNanoseconds")
        let initialized = try BenchRun.nanoseconds(line, "initializedNanoseconds")

        // Assert
        #expect(try line.decode(Int64.self, at: "roomsShown") >= 60)
        try ReportRun.record(
            try ReportFigure(scenario: "app.firstSyncLargeAccount.firstRooms", unit: .nanoseconds, samples: [firstRooms], target: FigureTarget(.p95, limit: 10_000_000_000)))
        try ReportRun.record(
            try ReportFigure(
                scenario: "app.firstSyncLargeAccount.initialized", unit: .nanoseconds, samples: [initialized], target: FigureTarget(.p95, limit: 120_000_000_000)))
    }
}

/// One phase of ES-B11 and its CPU-share target in parts per million.
private struct IdlePhase {
    /// The phase's member in the scenario's result.
    let name: String
    /// The target.
    let limit: Int64
}

/// The bench bundle over one seeded root, running scenarios one launch at a time.
struct BenchRun {
    /// The bundle.
    let bundle: GuiAgentBundle
    /// The seeded root.
    let seeded: SeededAppRoot

    /// Assembles the bench bundle and seeds a root as `plan` says.
    @MainActor
    static func prepare(_ plan: SeedPlan) async throws -> BenchRun {
        let bundle = try AppBundleRig.assemble(suite: "bench")
        do {
            return BenchRun(bundle: bundle, seeded: try await SeededAppRoot.make(plan))
        } catch {
            AppBundleRig.unregister(bundle)
            throw error
        }
    }

    /// Launches the bundle on the root with scenario `name`, waits for its result and for the app to quit, and returns
    /// the result.
    @MainActor
    func run(_ name: String) async throws -> JSONView {
        try await launch(name).line
    }

    /// As `run`, with the scenario's launch given `arguments` too, and the app's CPU time read by `ps -o time=` once the
    /// result is written.
    @MainActor
    func runMeasuringCPU(_ name: String, arguments: [String] = []) async throws -> CPUObservation {
        try await launch(name, arguments: arguments, measuringCPU: true)
    }

    /// Unregisters the bundle and deletes the root's keychain item.
    func cleanUp() {
        seeded.cleanUp()
        AppBundleRig.unregister(bundle)
    }

    /// The nanoseconds of a result's member written as decimal text.
    static func nanoseconds(_ line: JSONView, _ member: String) throws -> Int64 {
        guard let value = Int64(try line.decode(String.self, at: JSONKey(member))) else {
            throw AgentRigError.tool("the scenario's \(member) is not a whole number of nanoseconds")
        }
        return value
    }

    /// The samples of a result's member, in nanoseconds written as decimal text.
    static func samples(_ line: JSONView, _ member: String) throws -> [Int64] {
        try line.decode([String].self, at: JSONKey(member)).map { text in
            guard let value = Int64(text) else {
                throw AgentRigError.tool("the scenario's \(member) holds \(text), not a whole number of nanoseconds")
            }
            return value
        }
    }

    /// The run's `FABRIC_WINDOW_SCREEN` (the machine queue sets `builtin`), passed on to the app, whose main window then
    /// goes on the Mac's built-in display.
    static var windowScreen: [String: String] {
        ProcessInfo.processInfo.environment["FABRIC_WINDOW_SCREEN"].map { ["FABRIC_WINDOW_SCREEN": $0] } ?? [:]
    }

    /// Launches `bundle` on `root`, a data root with no account, with scenario `name` and the test Keychain namespace
    /// `keychainRun`, waits for its result and for the app to quit, and returns the result (ES-B18, whose app signs in
    /// itself).
    @MainActor
    static func run(_ name: String, of bundle: GuiAgentBundle, on root: URL, keychainRun: String) async throws -> JSONView {
        let result = root.appending(path: "\(name).json")
        let report = try AppReport.make(named: name)
        let app = try await AppBundleRig.open(
            bundle, root: root, keychainRun: keychainRun, report: report.file,
            arguments: ["--perf-scenario", name, "--perf-root", root.path(percentEncoded: false)], environment: windowScreen)
        defer { app.forceTerminate() }
        let line = try await pollResult("the scenario writes its result", timeout: .seconds(900), interval: .milliseconds(50)) {
            try? JSONDocument.parse(Array(try Data(contentsOf: result))).root
        }
        try await pollResult("the app quits after the scenario", timeout: .seconds(60), interval: .milliseconds(100)) {
            app.isTerminated ? () : nil
        }
        return line
    }

    /// One launch of `name`, with `arguments` added to the scenario's.
    @MainActor
    private func launch(_ name: String, arguments: [String] = [], measuringCPU: Bool = false) async throws -> CPUObservation {
        let result = seeded.root.appending(path: "\(name).json")
        try? FileManager.default.removeItem(at: result)
        let report = try AppReport.make(named: name)
        let app = try await AppBundleRig.open(
            bundle, root: seeded.root, keychainRun: seeded.keychainRun, report: report.file,
            arguments: ["--perf-scenario", name, "--perf-root", seeded.root.path(percentEncoded: false)] + arguments, environment: Self.windowScreen)
        defer { app.forceTerminate() }
        let line = try await Self.pollResult("the scenario writes its result", timeout: .seconds(600), interval: .milliseconds(50)) {
            try? JSONDocument.parse(Array(try Data(contentsOf: result))).root
        }
        let seconds = measuringCPU ? try Self.cpuSeconds(of: app.processIdentifier) : 0
        try await Self.pollResult("the app quits after the scenario", timeout: .seconds(60), interval: .milliseconds(100)) {
            app.isTerminated ? () : nil
        }
        return CPUObservation(line: line, psSeconds: seconds)
    }

    /// Reads `produce` every `interval` on the continuous clock until it returns a value, failing with
    /// `HarnessFailure.timedOut` naming `what` once `timeout` has passed: the wait for a scenario's result file, which
    /// the report reads while the app still runs so that it can sample the app's CPU time before the app quits, and the
    /// wait for the app's exit after it. The release report runs outside the runner's no-progress watchdog
    /// (`scripts/test.sh report`), so both waits carry a deadline (`AppBundleRig.awaitExit` has none). The poll is this
    /// report suite's own (private), so no test that gates can call it.
    private static func pollResult<Value>(_ what: String, timeout: Duration, interval: Duration, _ produce: () throws -> Value?) async throws -> Value {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while true {
            if let value = try produce() {
                return value
            }
            guard clock.now < deadline else {
                throw HarnessFailure.timedOut(what: what)
            }
            try await clock.sleep(for: interval)
        }
    }

    /// The CPU time `ps -o time=` reports for `pid`, in seconds.
    private static func cpuSeconds(of pid: Int32) throws -> Double {
        let outcome = try ToolRun.run("/bin/ps", ["-o", "time=", "-p", String(pid)])
        let fields = outcome.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: ":")
        guard outcome.status == 0, fields.count == 2, let minutes = Double(fields[0]), let seconds = Double(fields[1]) else {
            throw AgentRigError.tool("ps did not report the app's CPU time: \(outcome.standardOutput)")
        }
        return minutes * 60 + seconds
    }
}

/// A scenario's result with the CPU time `ps` reported for the run.
struct CPUObservation {
    /// The result.
    let line: JSONView
    /// The app's CPU time in seconds, when measured.
    let psSeconds: Double
}
