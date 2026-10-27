import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// PN-S28c's schedule (PN 4.2): an agent host with `--timing accelerated` (its 5-minute safety pass every 300 ms of real
/// time) owning one account with the recording presenter, a sleep and wake every 20 s, a path change every 30 s and a
/// handover to an app host every 2 minutes, its physical footprint (`phys_footprint`, the measure backbone 9.1 names,
/// which the host reads in-process and answers on its `footprint` line) sampled every minute, or at every 10-second
/// tick for the ten-minute variant's floor oracle (`HostSoakFloorGrowth`). Its scope, as PN states
/// it: the runtime, sync, ledger and reconciler; never UserNotifications objects or the agent role's run loop and
/// pools, which only PN-S28b covers.
///
/// Only the agent host runs accelerated. The app host it hands over to runs at production timing: its yield
/// escalation sends `SIGTERM` after 10 s of its own awake time (PN 1.3.3), which an accelerated app reaches 10 ms after
/// asking, before the agent's last pass and teardown can end, so the agent would be terminated at a handover instead of
/// yielding.
enum HostSoak {
    /// Runs the schedule for `duration`; returns the footprint samples in bytes at `sampling`'s cadence.
    static func run(_ scenario: SystemScenario, for duration: Duration, sampling: HostSoakSampling) async throws -> [Int64] {
        let agent = try await scenario.launch(.agent, arguments: ["--timing", "accelerated"])
        let account = try await scenario.signedIn("soak", through: agent)
        let start = ContinuousClock.now
        var samples: [Int64] = []
        var tick = 0
        while start.duration(to: ContinuousClock.now) < duration {
            tick += 1
            try await Task.sleep(until: start + .seconds(10 * tick))
            if tick.isMultiple(of: 2) {
                try await agent.command("sleep")
                try await agent.command("wake")
            }
            if tick.isMultiple(of: 3) {
                try await agent.command("path", ["interface": "en0"])
            }
            if tick.isMultiple(of: 12) {
                let app = try await scenario.launch(.app)
                try await app.waitForOwning(account.key)
                try await app.quit()
            }
            if tick.isMultiple(of: sampling.ticksPerSample) {
                samples.append(try await agent.ownFootprint())
            }
        }
        return samples
    }

    /// The least-squares slope of `samples` (one per minute), in bytes per hour.
    static func slopePerHour(_ samples: [Int64]) -> Double {
        let count = Double(samples.count)
        guard samples.count > 1 else {
            return 0
        }
        let xs = samples.indices.map(Double.init)
        let ys = samples.map(Double.init)
        let meanX = xs.reduce(0, +) / count
        let meanY = ys.reduce(0, +) / count
        let numerator = zip(xs, ys).reduce(0) { $0 + ($1.0 - meanX) * ($1.1 - meanY) }
        let denominator = xs.reduce(0) { $0 + ($1 - meanX) * ($1 - meanX) }
        return denominator == 0 ? 0 : numerator / denominator * 60
    }
}

/// How often `HostSoak.run` reads the agent's footprint. The long variant's hourly slope is defined over one sample a
/// minute; the ten-minute variant's floor oracle reads every 10-second tick, so a peak the allocator keeps for a while
/// cannot cover every sample of its window unless it lasts the whole window.
enum HostSoakSampling: Sendable {
    /// One sample a minute, after the minute's last tick: what `HostSoak.slopePerHour` expects.
    case everyMinute
    /// One sample at every 10-second tick, after the tick's sleep, wake, path change and handover.
    case everyTick

    /// The ticks between two samples.
    var ticksPerSample: Int {
        switch self {
        case .everyMinute: 6
        case .everyTick: 1
        }
    }
}

/// PN-S28c's ten-minute oracle over samples taken at every tick (`HostSoakSampling.everyTick`): how far the floor of
/// the last three minutes, its smallest sample, rose above the floor of the first three minutes after a two-minute
/// warm-up. Time-driven growth raises every later sample, so it raises the floor: a leak of 12 MiB an hour, a tenth of
/// the 10 KB-per-pass class at about 3.3 passes a second, moves it by 1 MiB between the windows' starts five minutes
/// apart. A peak the allocator keeps for a while and then returns raises only the samples it covers, so it moves the
/// floor only when it covers every tick of the last three minutes; the median of three minute samples it replaced
/// failed on one kept peak two samples long (CR-W13-12).
struct HostSoakFloorGrowth: Sendable, Equatable {
    /// The warm-up samples left out: two minutes of ticks, which include the first handover.
    static let warmUpSamples = 12
    /// The samples in each window: three minutes of ticks.
    static let windowSamples = 18

    /// The last window's floor minus the first window's, in bytes; negative when the floor fell.
    let bytes: Int64

    /// The floor growth of `samples`, or `nil` when they are too few for a warm-up and two windows that do not
    /// overlap.
    init?(_ samples: [Int64]) {
        let settled = samples.dropFirst(Self.warmUpSamples)
        guard settled.count >= 2 * Self.windowSamples, let first = settled.prefix(Self.windowSamples).min(),
            let last = settled.suffix(Self.windowSamples).min()
        else {
            return nil
        }
        bytes = last - first
    }
}

extension SystemHost {
    /// The host's physical footprint in bytes as it reads it itself (`footprint` line, `phys_footprint`): what PN-S28
    /// and PN-S28c sample, so no test inspects the host from outside.
    func ownFootprint() async throws -> Int64 {
        try await footprintReading().bytes
    }

    /// The host's whole `footprint` line: its footprint now, its lifetime maximum and its live malloc heap.
    func footprintReading() async throws -> HostFootprintReading {
        let line = try await command("footprint")
        return HostFootprintReading(
            bytes: try line.decode(Int64.self, at: "bytes"), lifetimeMaximum: try line.decode(Int64.self, at: "lifetimeMaximum"),
            heapInUse: try line.decode(Int64.self, at: "heapInUse"))
    }
}

/// One answer of a host's `footprint` line (PN 4.3), in bytes.
struct HostFootprintReading: Sendable, Equatable {
    /// The host's `phys_footprint` when it answered.
    let bytes: Int64
    /// The largest `phys_footprint` of the host since it started.
    let lifetimeMaximum: Int64
    /// The bytes the host's malloc zones held in live allocations when it answered (CR-W13-14).
    let heapInUse: Int64
}
