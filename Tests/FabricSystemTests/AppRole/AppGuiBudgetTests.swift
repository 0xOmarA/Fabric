import AppKit
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// ES-S4: the `app.*` benchmarks on the bench bundle (ES 1.10; ES-B1 to ES-B6, ES-B11, ES-B13), each launched by
/// LaunchServices with `--perf-scenario <name> --perf-root <seeded root>` over a root seeded for it (`SeedPlan`); the
/// app drives its window through the scenario, writes the samples and quits, and the budget is checked here on them
/// (ES-B14 too: the media room's thumbnails are seeded into the account's media cache, as the offline root has no
/// server).
///
/// The `gui` suite runs them (`scripts/test.sh gui --opt-in`, the owner at the Mac: the windows come on screen and the
/// sealing items go into the login keychain); everywhere else they are skipped. The budgets are release budgets for a
/// quiet machine.
@Suite(.scratchDirectory, .serialized, .timeLimit(.minutes(60)), .enabled(if: GuiSuite.isOptedIn))
struct AppGuiBudgetTests {
    /// ES-B1 `app.coldLaunch` over a root seeded with 2,000 rooms: the first frame comes p50 under 250 ms and p95 under
    /// 350 ms after the launcher's `CLOCK_UPTIME_RAW` reading, with the first page of rooms shown.
    @Test @MainActor func appColdLaunchOnTheBenchBundleIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 2_000))
        defer { bench.cleanUp() }
        var samples: [UInt64] = []
        var rooms: [Int64] = []

        // Act
        for _ in 0..<5 {
            let before = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            let line = try await bench.run("app.coldLaunch")
            samples.append((UInt64(try line.decode(String.self, at: "firstFrameUptimeNanoseconds")) ?? 0) &- before)
            rooms.append(try line.decode(Int64.self, at: "rooms"))
        }
        let sorted = samples.sorted()

        // Assert
        #expect(sorted[2] < 250_000_000, "\(sorted)")
        #expect(sorted[4] < 350_000_000, "\(sorted)")
        #expect(rooms.allSatisfy { $0 == 60 })
    }

    /// ES-B2 `app.roomSwitchWarm` among five rooms of 50 messages: p95 under 16 ms from opening a room to the refresh
    /// that shows its rows.
    @Test @MainActor func appRoomSwitchWarmIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 5, messagesPerRoom: 50))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.roomSwitchWarm")
        let p95 = try BenchRun.nanoseconds(line, "switchP95")
        let samples = try BenchRun.samples(line, "switchSamples")

        // Assert
        #expect(p95 < 16_000_000, "\(samples)")
    }

    /// ES-B3 `app.roomSwitchCold` into three rooms of 100,000 events each, never shown before: p95 under 60 ms.
    @Test @MainActor func appRoomSwitchColdIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 3, largeRooms: 3, largeRoomMessages: 100_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.roomSwitchCold")
        let p95 = try BenchRun.nanoseconds(line, "switchP95")
        let samples = try BenchRun.samples(line, "switchSamples")

        // Assert
        #expect(p95 < 60_000_000, "\(samples)")
    }

    /// ES-B4 `app.scroll10k` in a room of 10,000 mixed messages: frame time p99 under 8.3 ms with none over 16.7 ms, and
    /// main-thread work per frame p99 under 4 ms.
    @Test @MainActor func appScroll10kIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1, largeRooms: 1, largeRoomMessages: 10_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.scroll10k")

        // Assert
        #expect(try BenchRun.nanoseconds(line, "intervalP99") < 8_300_000)
        #expect(try line.decode(Int64.self, at: "framesOver16ms") == 0)
        #expect(try BenchRun.nanoseconds(line, "workP99") < 4_000_000)
    }

    /// ES-B5 `app.typing` in a room of 10,000 members at 30 keys/s while 50 sends/s are recorded in another room:
    /// main-thread time per keystroke p99 under 8 ms.
    @Test @MainActor func appTypingIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 2, messagesPerRoom: 20, membersInFirstRoom: 10_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.typing")

        // Assert
        #expect(try BenchRun.nanoseconds(line, "keystrokeP99") < 8_000_000)
    }

    /// ES-B6 `app.sendEcho`: p95 under 16 ms from Return to the refresh that shows the echo.
    @Test @MainActor func appSendEchoIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1, messagesPerRoom: 50))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.sendEcho")

        // Assert
        #expect(try BenchRun.nanoseconds(line, "echoP95") < 16_000_000)
    }

    /// ES-B11 `app.idleCPU` with 1,000 rooms: under 2% CPU frontmost and static, under 0.5% occluded and minimised; the
    /// phases' kernel CPU time is consistent with `ps -o time=` read around the whole run.
    @Test @MainActor func appIdleCPUIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1_000, messagesPerRoom: 1))
        defer { bench.cleanUp() }

        // Act
        let observed = try await bench.runMeasuringCPU("app.idleCPU")
        let fractions = try ["frontmost", "occluded", "minimised"].map { phase in
            let member = try observed.line.member(JSONKey(phase))
            let cpu = Double(UInt64(try member.decode(String.self, at: "cpuNanoseconds")) ?? .max)
            let wall = Double(UInt64(try member.decode(String.self, at: "wallNanoseconds")) ?? 1)
            return cpu / wall
        }
        let phasesCPU = try ["frontmost", "occluded", "minimised"].reduce(0.0) { total, phase in
            total + Double(UInt64(try observed.line.member(JSONKey(phase)).decode(String.self, at: "cpuNanoseconds")) ?? 0) / 1_000_000_000
        }

        // Assert
        #expect(fractions[0] < 0.02, "\(fractions)")
        #expect(fractions[1] < 0.005, "\(fractions)")
        #expect(fractions[2] < 0.005, "\(fractions)")
        #expect(observed.psSeconds + 1 >= phasesCPU, "ps \(observed.psSeconds) s, phases \(phasesCPU) s")
    }

    /// ES-B13 `app.memory` with 1,000 rooms holding 100,000 cached events, one room open and idle: physical footprint
    /// under 200 MB.
    @Test @MainActor func appMemoryIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1_000, messagesPerRoom: 100))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.memory")

        // Assert
        #expect(try line.decode(Int64.self, at: "physicalFootprintBytes") < 200 * 1_024 * 1_024)
    }

    /// ES-B14 `app.mediaScroll` over 2,000 voice messages and 2,000 12 MP photos, scrolled to the oldest row and back:
    /// peak footprint under 400 MB, media interest held only within the visible screen and two screens on either side,
    /// and the footprint back within 10% of where it started.
    @Test @MainActor func appMediaScrollIsWithinBudget() async throws {
        // Arrange
        let bench = try await BenchRun.prepare(SeedPlan(rooms: 1, photosAndVoicesInFirstRoom: 2_000))
        defer { bench.cleanUp() }

        // Act
        let line = try await bench.run("app.mediaScroll")
        let start = try line.decode(Int64.self, at: "startFootprintBytes")
        let end = try line.decode(Int64.self, at: "endFootprintBytes")

        // Assert
        #expect(try line.decode(Bool.self, at: "reachedOldest"))
        #expect(try line.decode(Bool.self, at: "reachedNewest"))
        #expect(try line.decode(Int64.self, at: "peakFootprintBytes") < 400 * 1_024 * 1_024)
        #expect(try line.decode(Int64.self, at: "maxHeldInterest") <= 5 * line.decode(Int64.self, at: "rowsPerScreen"))
        #expect(end <= start + start / 10, "start \(start), end \(end)")
    }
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

    /// As `run`, with the app's CPU time read by `ps -o time=` once the result is written.
    @MainActor
    func runMeasuringCPU(_ name: String) async throws -> CPUObservation {
        try await launch(name, measuringCPU: true)
    }

    /// Unregisters the bundle and deletes the root's keychain item.
    func cleanUp() {
        seeded.cleanUp()
        AppBundleRig.unregister(bundle)
    }

    /// The nanoseconds of a result's member written as decimal text.
    static func nanoseconds(_ line: JSONView, _ member: String) throws -> UInt64 {
        UInt64(try line.decode(String.self, at: JSONKey(member))) ?? .max
    }

    /// The samples of a result's member.
    static func samples(_ line: JSONView, _ member: String) throws -> [String] {
        try line.decode([String].self, at: JSONKey(member))
    }

    /// One launch of `name`.
    @MainActor
    private func launch(_ name: String, measuringCPU: Bool = false) async throws -> CPUObservation {
        let result = seeded.root.appending(path: "\(name).json")
        try? FileManager.default.removeItem(at: result)
        let report = try AppReport.make(named: name)
        let app = try await AppBundleRig.open(
            bundle, root: seeded.root, keychainRun: seeded.keychainRun, report: report.file,
            arguments: ["--perf-scenario", name, "--perf-root", seeded.root.path(percentEncoded: false)])
        defer { app.forceTerminate() }
        let line = try await eventuallyFinds("the scenario writes its result", timeout: .seconds(600), interval: .milliseconds(50)) {
            try? JSONDocument.parse(Array(try Data(contentsOf: result))).root
        }
        let seconds = measuringCPU ? try Self.cpuSeconds(of: app.processIdentifier) : 0
        try await eventually("the app quits after the scenario", timeout: .seconds(60), interval: .milliseconds(100)) { app.isTerminated }
        return CPUObservation(line: line, psSeconds: seconds)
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
