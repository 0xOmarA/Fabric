import FabricCore
import FabricJSON
import FabricTestHarness
import Foundation

/// PN-S28c's schedule (PN 4.2): an agent host with `--timing accelerated` (its 5-minute safety pass every 300 ms of real
/// time) owning one account with the recording presenter, a sleep and wake every 20 s, a path change every 30 s and a
/// handover to an app host every 2 minutes, its physical footprint (`phys_footprint`, the measure backbone 9.1 names,
/// which the host reads in-process and answers on its `footprint` line) sampled every minute. Its scope, as PN states
/// it: the runtime, sync, ledger and reconciler; never UserNotifications objects or the agent role's run loop and
/// pools, which only PN-S28b covers.
///
/// Only the agent host runs accelerated. The app host it hands over to runs at production timing: its yield
/// escalation sends `SIGTERM` after 10 s of its own awake time (PN 1.3.3), which an accelerated app reaches 10 ms after
/// asking, before the agent's last pass and teardown can end, so the agent would be terminated at a handover instead of
/// yielding.
enum HostSoak {
    /// Runs the schedule for `duration`; returns the footprint samples in bytes, one per minute.
    static func run(_ scenario: SystemScenario, for duration: Duration) async throws -> [Int64] {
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
            if tick.isMultiple(of: 6) {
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

    /// The median of `values`.
    static func median(_ values: ArraySlice<Int64>) -> Int64 {
        let sorted = values.sorted()
        return sorted.isEmpty ? 0 : sorted[sorted.count / 2]
    }
}

extension SystemHost {
    /// The host's physical footprint in bytes as it reads it itself (`footprint` line, `phys_footprint`).
    func ownFootprint() async throws -> Int64 {
        try await command("footprint").decode(Int64.self, at: "bytes")
    }
}

/// A process's physical footprint read with `/usr/bin/footprint`, which inspects the process from outside; PN-S28c reads
/// the host's own figure instead (`SystemHost.ownFootprint`). Still used by PN-S28's system variant (W11.1).
enum Footprint {
    /// The footprint of `pid` in bytes, `nil` when the tool cannot read it.
    static func of(_ pid: Int32) -> Int64? {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/footprint")
        process.arguments = ["--pid", String(pid), "-f", "bytes", "--noCategories"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: "Footprint: ") else {
            return nil
        }
        return Int64(text[range.upperBound...].prefix { $0.isNumber })
    }
}
