import Foundation
import Testing

extension PlatformChecks {
    /// AA-B9's checks (agent access 3.2, 14): the bundled bridge against the probe listener relays every request to
    /// its own answer, a 3 MiB upload and a 4 MiB read included, and exits once stdin ends, on `SIGINT` and `SIGTERM`,
    /// and when its parent exits. Each check counts answers and exits and gates on no figure: the bridge's footprint,
    /// its round trip and the time it takes to exit are `AgentAccessBridgeReportTests`' (docs/TESTING.md rules 3 and
    /// 4, CR-W12-110).
    @Suite struct AgentAccessBridgeChecks {
        /// Two hundred round trips each answered with their own id, the upload and the read answered whole, and the
        /// bridge gone with status 0 after stdin's end.
        @Test(.registersABackgroundItem) func bridgeRelaysEveryRequestAndExitsOnStdinEnd() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9")
            let bridge = try LiveBridge(helper: bundle.helper)
            defer { bridge.stop() }
            _ = try Self.answer(bridge, to: Self.line(id: 0))

            // Act
            var answeredOwnID = 0
            for id in 1...200 {
                let answer = try Self.answer(bridge, to: Self.line(id: id))
                if Self.id(of: answer) == id {
                    answeredOwnID += 1
                }
            }
            let upload = try Self.answer(bridge, to: Self.call(id: 300, payloadBytes: 3 * 1024 * 1024))
            let read = try Self.answer(bridge, to: Self.read(id: 301, blobBytes: 4 * 1024 * 1024))
            bridge.closeInput()
            bridge.process.waitUntilExit()
            try facts.note("answeredOwnID", answeredOwnID)
            try facts.note("uploadAnswerBytes", upload.count)
            try facts.note("readAnswerBytes", read.count)
            try facts.note("exitStatus", Int(bridge.process.terminationStatus))
            try facts.finish()

            // Assert
            #expect(answeredOwnID == 200)
            #expect(String(decoding: upload.prefix(200), as: UTF8.self).contains(#""id":300"#))
            #expect(read.count > 4 * 1024 * 1024)
            #expect(bridge.process.terminationReason == .exit)
            #expect(bridge.process.terminationStatus == 0)
        }

        /// `SIGINT` and `SIGTERM` each end a connected bridge.
        @Test(.registersABackgroundItem) func bridgeExitsOnASignal() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9-signals")
            let interrupted = try LiveBridge(helper: bundle.helper)
            defer { interrupted.stop() }
            let terminated = try LiveBridge(helper: bundle.helper)
            defer { terminated.stop() }
            _ = try Self.answer(interrupted, to: Self.line(id: 1))
            _ = try Self.answer(terminated, to: Self.line(id: 1))

            // Act
            kill(interrupted.pid, SIGINT)
            interrupted.process.waitUntilExit()
            kill(terminated.pid, SIGTERM)
            terminated.process.waitUntilExit()
            try facts.note("exitedAfterSIGINT", !interrupted.process.isRunning)
            try facts.note("exitedAfterSIGTERM", !terminated.process.isRunning)
            try facts.finish()

            // Assert
            #expect(!interrupted.process.isRunning)
            #expect(!terminated.process.isRunning)
        }

        /// The parent watch (3.2 step 4): a bridge whose launcher exits while the client's stdin stays open exits too.
        ///
        /// Every wait is an event, never a deadline polled: the launcher (`wait` mode, so it stays until it is ended)
        /// names its child on stderr and the bridge answers on stdout, each awaited on its file's writes
        /// (`SignalWait`); the test then ends the launcher with `SIGKILL`, observes that exit, and awaits the bridge's
        /// own exit as a kernel event (`ProcessExit`), so the check passes when that wait ends. A bridge that ignores
        /// its parent's exit never ends, which is the hang the runner's watchdog names.
        @Test(.registersABackgroundItem) func bridgeExitsOnceItsParentHasExited() async throws {
            // Arrange
            let bundle = try await AgentAccessProbes.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-B9-parent")
            let launcher = try AccessProbePrograms.launcher()
            let run = try WatchedRun.start(launcher, arguments: ["wait", bundle.helper.path()])
            defer { run.stop() }
            let parent = run.process.processIdentifier
            guard let child = try await SignalWait.until(run.error, orExitOf: parent, { run.launchedChild }) else {
                Issue.record("the launcher named no child: \(run.standardError)")
                return
            }
            try run.input.fileHandleForWriting.write(contentsOf: Data((Self.line(id: 1) + "\n").utf8))
            let answered = try await run.line(startingWith: [#"{"jsonrpc""#], whileRuns: child)

            // Act
            kill(parent, SIGKILL)
            await ProcessExit.of(parent)
            await ProcessExit.of(child)
            try facts.note("answered", answered ?? "none")
            try facts.note("exitedAfterParent", true)
            try facts.finish()

            // Assert
            #expect(answered != nil)
        }

        /// Sends `request` and answers the next line, which is its answer (requests go one at a time).
        static func answer(_ bridge: LiveBridge, to request: String) throws(PlatformCheckError) -> Data {
            try bridge.send(request)
            guard let answer = bridge.nextLine(timeout: .seconds(30)) else {
                throw .timedOut("the bridge's answer to \(request.prefix(80))")
            }
            return answer
        }

        /// The `id` of a JSON-RPC answer line, or `nil` when the line is no object with an integer id.
        private static func id(of answer: Data) -> Int? {
            guard let object = try? JSONSerialization.jsonObject(with: answer) as? [String: Any] else {
                return nil
            }
            return object["id"] as? Int
        }

        /// A modern `tools/list`.
        static func line(id: Int) -> String {
            #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
        }

        /// A modern `tools/call` of `echo` with a payload of `payloadBytes` base64 characters.
        static func call(id: Int, payloadBytes: Int) -> String {
            let payload = String(repeating: "QUJD", count: payloadBytes / 4)
            return #"{"jsonrpc":"2.0","id":\#(id),"method":"tools/call","params":{"name":"echo","arguments":{"payload":"\#(payload)"},"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
        }

        /// A modern `resources/read` of a blob of `blobBytes`.
        static func read(id: Int, blobBytes: Int) -> String {
            #"{"jsonrpc":"2.0","id":\#(id),"method":"resources/read","params":{"uri":"fabric://protocol/blob/\#(blobBytes)","_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#
        }
    }
}
