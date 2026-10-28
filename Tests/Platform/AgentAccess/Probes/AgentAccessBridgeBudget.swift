import Foundation
import Testing

extension PlatformChecks {
    /// AA-B9 (agent access 3.2, 14): the bundled bridge against the probe listener. Its footprint stays under 6 MB
    /// while it relays a 3 MiB upload and a 4 MiB read, its round trip adds under 2 ms at p95 (measured whole, client
    /// to handler and back, which bounds what the bridge adds), and it exits within 100 ms of stdin's end, `SIGINT`
    /// and `SIGTERM`, and when its parent exits. Wall-clock budgets for a quiet machine, so a `Budget` suite.
    @Suite struct AgentAccessBridgeBudget {
        /// The footprint and the round trip while relaying, and the exit after stdin's end.
        @Test func bridgeStaysSmallFastAndExitsOnStdinEnd() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9")
            let peakTool = try AccessProbePrograms.peakFootprint()
            let bridge = try LiveBridge(helper: bundle.helper)
            defer { bridge.stop() }
            try Self.roundTrip(bridge, id: 0)

            // Act
            var roundTrips: [Duration] = []
            for id in 1...200 {
                roundTrips.append(try Self.roundTrip(bridge, id: id))
            }
            let upload = try Self.answer(bridge, to: Self.call(id: 300, payloadBytes: 3 * 1024 * 1024))
            let read = try Self.answer(bridge, to: Self.read(id: 301, blobBytes: 4 * 1024 * 1024))
            let footprint = try AccessProbePrograms.footprint(of: bridge.pid, tool: peakTool)
            let exit = Self.timeToExit(bridge) { bridge.closeInput() }
            let p95 = roundTrips.sorted()[189]
            try facts.note("roundTripP95", "\(p95)")
            try facts.note("roundTripMedian", "\(roundTrips.sorted()[99])")
            try facts.note("footprint", footprint)
            try facts.note("uploadAnswerBytes", upload.count)
            try facts.note("readAnswerBytes", read.count)
            try facts.note("exitAfterStdinEnd", "\(exit)")
            try facts.finish()

            // Assert
            #expect(String(decoding: upload.prefix(200), as: UTF8.self).contains(#""id":300"#))
            #expect(read.count > 4 * 1024 * 1024)
            #expect(footprint.peak < 6_000_000)
            #expect(p95 < .milliseconds(2))
            #expect(exit < .milliseconds(100))
        }

        /// `SIGINT` and `SIGTERM` each end a connected bridge within 100 ms.
        @Test func bridgeExitsWithinAHundredMillisecondsOfASignal() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9-signals")
            let interrupted = try LiveBridge(helper: bundle.helper)
            defer { interrupted.stop() }
            let terminated = try LiveBridge(helper: bundle.helper)
            defer { terminated.stop() }
            try Self.roundTrip(interrupted, id: 1)
            try Self.roundTrip(terminated, id: 1)

            // Act
            let afterInterrupt = Self.timeToExit(interrupted) { kill(interrupted.pid, SIGINT) }
            let afterTerminate = Self.timeToExit(terminated) { kill(terminated.pid, SIGTERM) }
            try facts.note("exitAfterSIGINT", "\(afterInterrupt)")
            try facts.note("exitAfterSIGTERM", "\(afterTerminate)")
            try facts.finish()

            // Assert
            #expect(afterInterrupt < .milliseconds(100))
            #expect(afterTerminate < .milliseconds(100))
        }

        /// The parent watch (3.2 step 4): a bridge whose launcher exits while the client's stdin stays open exits too.
        @Test func bridgeExitsWhenItsParentExits() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9-parent")
            let launcher = try AccessProbePrograms.launcher()
            let run = try WatchedRun.start(launcher, arguments: ["leave:1500", bundle.helper.path()])
            defer { run.stop() }
            try run.input.fileHandleForWriting.write(contentsOf: Data((Self.line(id: 1) + "\n").utf8))
            let answered = await run.awaitLine(startingWith: [#"{"jsonrpc""#], timeout: .seconds(20))
            guard let child = run.launchedChild else {
                Issue.record("the launcher named no child: \(run.standardError)")
                return
            }

            // Act
            let exited = await Processes.awaitExit(of: child, within: .seconds(10))
            try facts.note("answered", answered ?? "none")
            try facts.note("exitedAfterParent", exited)
            try facts.finish()

            // Assert
            #expect(answered != nil)
            #expect(exited)
        }

        /// One modern `tools/list` with `id`, answered within 5 s; answers the round trip.
        @discardableResult
        private static func roundTrip(_ bridge: LiveBridge, id: Int) throws(PlatformCheckError) -> Duration {
            let start = ContinuousClock.now
            _ = try answer(bridge, to: line(id: id))
            return ContinuousClock.now - start
        }

        /// Sends `request` and answers the next line, which is its answer (requests go one at a time).
        private static func answer(_ bridge: LiveBridge, to request: String) throws(PlatformCheckError) -> Data {
            try bridge.send(request)
            guard let answer = bridge.nextLine(timeout: .seconds(30)) else {
                throw .timedOut("the bridge's answer to \(request.prefix(80))")
            }
            return answer
        }

        /// The time from `trigger` until the bridge has exited.
        private static func timeToExit(_ bridge: LiveBridge, after trigger: () -> Void) -> Duration {
            let start = ContinuousClock.now
            trigger()
            bridge.process.waitUntilExit()
            return ContinuousClock.now - start
        }

        /// A modern `tools/list`.
        private static func line(id: Int) -> String {
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
        }

        /// A modern `tools/call` of `echo` with a payload of `payloadBytes` base64 characters.
        private static func call(id: Int, payloadBytes: Int) -> String {
            let payload = String(repeating: "QUJD", count: payloadBytes / 4)
            return #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"echo","arguments":{"payload":"\#(payload)"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
        }

        /// A modern `resources/read` of a blob of `blobBytes`.
        private static func read(id: Int, blobBytes: Int) -> String {
            #"{"jsonrpc":"2.0","id":\#(id),"method":"resources/read","params":{"uri":"fabric://protocol/blob/\#(blobBytes)","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
        }
    }
}
