import Foundation
import Testing

extension PlatformChecks {
    /// AA-B9's report leg (agent access 3.2, 14; CR-W12-110): the bundled bridge's footprint while it relays a 3 MiB
    /// upload and a 4 MiB read, its round trip measured whole (client to handler and back, which bounds what the bridge
    /// adds) and the time it takes to exit after stdin's end, `SIGINT` and `SIGTERM`, written to the facts records for
    /// the release report. It never fails on a figure (docs/TESTING.md rules 3 and 4): the product targets (under 6 MB,
    /// p95 under 2 ms, exit within 100 ms) are judged from the report, and `AgentAccessBridgeChecks` gates on counts.
    @Suite struct AgentAccessBridgeReportTests {
        /// The footprint, the round trip's median and p95 over 200 requests and the exit after stdin's end.
        @Test(.registersABackgroundItem) func bridgeReportsItsFootprintRoundTripAndExit() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9-report")
            let peakTool = try Self.peakFootprintTool()
            let bridge = try LiveBridge(helper: bundle.helper)
            defer { bridge.stop() }
            _ = try AgentAccessBridgeChecks.answer(bridge, to: AgentAccessBridgeChecks.line(id: 0))

            // Act
            var roundTrips: [Duration] = []
            for id in 1...200 {
                let start = ContinuousClock.now
                _ = try AgentAccessBridgeChecks.answer(bridge, to: AgentAccessBridgeChecks.line(id: id))
                roundTrips.append(ContinuousClock.now - start)
            }
            _ = try AgentAccessBridgeChecks.answer(bridge, to: AgentAccessBridgeChecks.call(id: 300, payloadBytes: 3 * 1024 * 1024))
            _ = try AgentAccessBridgeChecks.answer(bridge, to: AgentAccessBridgeChecks.read(id: 301, blobBytes: 4 * 1024 * 1024))
            let footprint = try Self.footprint(of: bridge.pid, tool: peakTool)
            let exit = Self.timeToExit(bridge) { bridge.closeInput() }
            let sorted = roundTrips.sorted()
            try facts.note("roundTripP95", "\(sorted[189])")
            try facts.note("roundTripMedian", "\(sorted[99])")
            try facts.note("footprint", footprint)
            try facts.note("exitAfterStdinEnd", "\(exit)")
            try facts.finish()

            // Assert
            #expect(roundTrips.count == 200)
        }

        /// The time a connected bridge takes to exit after `SIGINT` and after `SIGTERM`.
        @Test(.registersABackgroundItem) func bridgeReportsItsExitAfterASignal() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9-signals-report")
            let interrupted = try LiveBridge(helper: bundle.helper)
            defer { interrupted.stop() }
            let terminated = try LiveBridge(helper: bundle.helper)
            defer { terminated.stop() }
            _ = try AgentAccessBridgeChecks.answer(interrupted, to: AgentAccessBridgeChecks.line(id: 1))
            _ = try AgentAccessBridgeChecks.answer(terminated, to: AgentAccessBridgeChecks.line(id: 1))

            // Act
            let afterInterrupt = Self.timeToExit(interrupted) { kill(interrupted.pid, SIGINT) }
            let afterTerminate = Self.timeToExit(terminated) { kill(terminated.pid, SIGTERM) }
            try facts.note("exitAfterSIGINT", "\(afterInterrupt)")
            try facts.note("exitAfterSIGTERM", "\(afterTerminate)")
            try facts.finish()

            // Assert
            #expect(!interrupted.process.isRunning && !terminated.process.isRunning)
        }

        /// The time from `trigger` until the bridge has exited.
        private static func timeToExit(_ bridge: LiveBridge, after trigger: () -> Void) -> Duration {
            let start = ContinuousClock.now
            trigger()
            bridge.process.waitUntilExit()
            return ContinuousClock.now - start
        }

        /// The peak footprint tool, compiled into the scratch scope.
        private static func peakFootprintTool() throws(PlatformCheckError) -> URL {
            try AccessProbePrograms.compileC(peakSource, named: "peak-footprint")
        }

        /// The current and lifetime peak footprint of `pid`, in bytes.
        private static func footprint(of pid: Int32, tool: URL) throws(PlatformCheckError) -> ReportedFootprint {
            let outcome = try Processes.run(tool, arguments: [String(pid)], timeout: .seconds(10))
            let numbers = outcome.standardOutput.split(separator: " ").compactMap { Int64($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            guard outcome.status == 0, numbers.count == 2 else {
                throw .processFailed("peak-footprint \(pid) answered \(outcome.status): \(outcome.standardOutput)")
            }
            return ReportedFootprint(current: numbers[0], peak: numbers[1])
        }

        /// The peak tool: `peak-footprint PID` prints the current and the lifetime peak physical footprint in bytes.
        private static let peakSource = #"""
            #include <libproc.h>
            #include <stdio.h>
            #include <stdlib.h>
            #include <sys/resource.h>

            int main(int argc, char **argv) {
                if (argc != 2) return 64;
                struct rusage_info_v4 info;
                if (proc_pid_rusage(atoi(argv[1]), RUSAGE_INFO_V4, (rusage_info_t *)&info) != 0) return 69;
                printf("%llu %llu\n", (unsigned long long)info.ri_phys_footprint, (unsigned long long)info.ri_lifetime_max_phys_footprint);
                return 0;
            }
            """#
    }
}

/// A process's footprint as the kernel counts it, for the report only.
struct ReportedFootprint: Sendable, Encodable {
    /// Now, in bytes.
    let current: Int64
    /// The most it ever was, in bytes.
    let peak: Int64
}
