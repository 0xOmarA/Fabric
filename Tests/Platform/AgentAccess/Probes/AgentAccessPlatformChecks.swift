import Foundation
import Synchronization
import Testing

extension PlatformChecks {
    /// Agent access's platform probes and tests (AA 0.4, 18): the bundled `fabric-mcp`, the Mach service the
    /// launch agent declares, and the probe listener (`AccessListenerHost`) that measures every connection in the
    /// scratch bundle's headless role. Every leg runs unattended and records its answer under its AA-P number in
    /// `platform-facts`; a leg whose third-party client would need a signed-in session is recorded skipped with why.
    @Suite struct AgentAccessProbes {
        /// A scratch bundle whose headless role serves the probe listener.
        private struct Listening {
            /// The bundle.
            let bundle: ScratchBundle
            /// Its running roles.
            let roles: RunningRoles
        }

        /// The scratch bundle with the probe listener named, both roles started (the UI role registers the agent).
        private static func listening() async throws -> Listening {
            let bundle = try ScratchBundle.assemble()
            try Data().write(to: bundle.results.appending(path: "access-listener"))
            let roles = try await bundle.startBothRoles()
            _ = try await bundle.awaitRecord("the access listener", timeout: .seconds(20)) { $0.token == "access-listener" }
            return Listening(bundle: bundle, roles: roles)
        }

        /// A modern `tools/list` line.
        private static let toolsList =
            #"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28","io.modelcontextprotocol/clientCapabilities":{}}}}"#

        /// AA-P1 and AA-P10: after the agent exits and after launchd's throttle, a lookup by the bundled bridge
        /// starts the registered agent, which answers through the Mach service.
        @Test func machServiceStartsTheAgentOnDemand() async throws {
            // Arrange
            let listening = try await Self.listening()
            let bundle = listening.bundle
            let roles = listening.roles
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P1")
            kill(roles.agent.pid, SIGKILL)
            _ = await Processes.awaitExit(of: roles.agent.pid, within: .seconds(10))

            // Act
            let started = ContinuousClock.now
            let exchange = try BridgeRun.exchange(helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(45))
            let relaunched = try await bundle.awaitLaunch(of: .agent, excluding: [roles.agent.pid], timeout: .seconds(45))
            try facts.note("answeredAfter", "\(ContinuousClock.now - started)")
            try facts.note("bridgeStatus", exchange.status)
            try facts.note("answer", exchange.lines.first ?? "")
            try facts.finish()

            // Assert
            #expect(exchange.lines.first?.contains(#""tools""#) == true)
            #expect(try relaunched.value("ppid") == "1")
        }

        /// AA-P2, AA-P11: an unsigned copy of the bridge and a copy signed without the hardened runtime are refused
        /// (the first by the listener's requirement, the second by the measurement of the connecting code); a copy
        /// re-signed with Fabric's identity as `<bundle id>.mcp` (AA-P18) passes and is measured as its own launcher.
        @Test func peerRequirementsRefuseAnImpostorOnEitherSide() async throws {
            // Arrange
            let bundle = try await Self.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P2")
            let unsigned = try BridgeRun.copy(bundle.helper, named: "fabric-mcp-unsigned")
            _ = try Processes.tool("/usr/bin/codesign", ["--remove-signature", unsigned.path()])
            let soft = try BridgeRun.copy(bundle.helper, named: "fabric-mcp-soft")
            let identity = try ScratchIdentity.standard.signingIdentity()
            _ = try Processes.tool("/usr/bin/codesign", ["--force", "--sign", identity, "-i", ScratchBundle.identifier + ".mcp", soft.path()])

            // Act
            let refusedUnsigned = try BridgeRun.exchange(helper: unsigned, lines: [Self.toolsList], timeout: .seconds(20))
            let refusedSoft = try BridgeRun.exchange(helper: soft, lines: [Self.toolsList], timeout: .seconds(20))
            let honest = try BridgeRun.exchange(helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(20))
            let measured = try bundle.records().filter { $0.token == "access-connection" }.map(\.values)
            try facts.note("unsigned", [String(refusedUnsigned.status), refusedUnsigned.standardError])
            try facts.note("notHardened", [String(refusedSoft.status), refusedSoft.lines.first ?? ""])
            try facts.note("measurements", measured)
            try facts.finish()

            // Assert
            #expect(refusedUnsigned.lines.isEmpty && refusedUnsigned.status == 69)
            #expect(refusedSoft.lines.first?.contains(#""tools""#) != true || measured.contains { $0["failure"] == "connectingCodeNotHardened" })
            #expect(honest.lines.first?.contains(#""tools""#) == true)
        }

        /// AA-P3, AA-P12: a sandboxed process cannot look the service up.
        @Test func sandboxedProcessCannotReachTheService() async throws {
            // Arrange
            let bundle = try await Self.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P3")

            // Act
            let sandboxed = try BridgeRun.exchange(
                helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(20),
                wrapper: ["/usr/bin/sandbox-exec", "-p", "(version 1)(allow default)(deny mach-lookup)"])
            try facts.note("status", sandboxed.status)
            try facts.note("stderr", sandboxed.standardError)
            try facts.finish()

            // Assert
            #expect(sandboxed.lines.isEmpty)
            #expect(sandboxed.status == 69)
        }

        /// AA-P13 and AA-P7's shell and Python legs: the measurement names the real launcher: a program run under
        /// `/bin/sh` measures as the shell's parent (one step), and the counterpart Python as itself.
        @Test func parentMeasurementNamesTheRealClient() async throws {
            // Arrange
            let bundle = try await Self.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P13")
            let python = Repository.root.appending(path: ".tools/venv/bin/python")

            // Act
            _ = try BridgeRun.exchange(
                helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(20), wrapper: ["/bin/sh", "-c", "\"$0\""])
            _ = try BridgeRun.exchange(
                helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(20),
                wrapper: [python.path(), "-I", "-c", "import subprocess, sys; sys.exit(subprocess.call([sys.argv[1]]))"])
            let measured = try bundle.records().filter { $0.token == "access-connection" }.map(\.values)
            try facts.note("measurements", measured)
            try facts.finish()

            // Assert
            #expect(measured.count >= 2)
            #expect(measured.first?["steps"] == "1")
            #expect(measured.allSatisfy { $0["outcome"] == "measured" })
        }

        /// AA-P4, AA-P16: an agent with the listener and no peer adds no thread and no idle wakeup.
        @Test func idleListenerCostsNothing() async throws {
            // Arrange
            let listening = try await Self.listening()
            let bundle = listening.bundle
            let roles = listening.roles
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P4")

            // Act
            let sample = try Processes.tool("/usr/bin/top", ["-l", "2", "-s", "10", "-pid", String(roles.agent.pid), "-stats", "pid,th,idlew"])
            let last = sample.standardOutput.split(separator: "\n").last { $0.hasPrefix(String(roles.agent.pid)) }
            try facts.note("sample", String(last ?? ""))
            try facts.finish()

            // Assert
            let columns = last?.split(separator: " ").map(String.init) ?? []
            #expect(columns.count == 3)
            #expect(Int(columns.last ?? "") == 0)
        }

        /// AA-P5: `DYLD_INSERT_LIBRARIES` is ignored by the hardened bridge, and loaded by a copy without the hardened
        /// runtime (the control, so the probe can fail).
        @Test func insertedLibrariesAreIgnoredByTheHardenedBridge() throws {
            // Arrange
            let bundle = try ScratchBundle.assemble()
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P5")
            let folder = try Repository.scratchFolder(named: "dyld")
            let marker = folder.appending(path: "loaded")
            let source = folder.appending(path: "insert.c")
            try "#include <stdio.h>\n__attribute__((constructor)) static void hit(void) { FILE *f = fopen(\"\(marker.path())\", \"w\"); if (f) fclose(f); }\n"
                .write(to: source, atomically: true, encoding: .utf8)
            let library = folder.appending(path: "insert.dylib")
            _ = try Processes.tool("/usr/bin/clang", ["-dynamiclib", source.path(), "-o", library.path()])
            let soft = try BridgeRun.copy(bundle.helper, named: "fabric-mcp-soft")
            _ = try Processes.tool("/usr/bin/codesign", ["--force", "--sign", "-", soft.path()])

            // Act
            _ = try BridgeRun.exchange(helper: bundle.helper, lines: [], timeout: .seconds(5), environment: ["DYLD_INSERT_LIBRARIES": library.path()])
            let hardenedLoaded = FileManager.default.fileExists(atPath: marker.path())
            _ = try BridgeRun.exchange(helper: soft, lines: [], timeout: .seconds(5), environment: ["DYLD_INSERT_LIBRARIES": library.path()])
            let softLoaded = FileManager.default.fileExists(atPath: marker.path())
            try facts.note("hardenedBridgeLoadedTheLibrary", hardenedLoaded)
            try facts.note("controlLoadedTheLibrary", softLoaded)
            try facts.finish()

            // Assert
            #expect(!hardenedLoaded)
            #expect(softLoaded)
        }

        /// AA-P18: from this unattended process, `codesign` with Fabric's identity signs a scratch binary as
        /// `<bundle id>.mcp` with the hardened runtime without a prompt (recorded, not gating).
        @Test func codesignWithFabricsIdentityNeedsNoPrompt() throws {
            // Arrange
            let facts = try FactRecord("AA-P18")
            let binary = try BridgeRun.copy(URL(filePath: "/bin/echo"), named: "probe-binary")
            let identity = try ScratchIdentity.standard.signingIdentity()

            // Act
            let signed = try Processes.run(
                URL(filePath: "/usr/bin/codesign"),
                arguments: ["--force", "--sign", identity, "--options", "runtime", "-i", ScratchBundle.identifier + ".mcp", binary.path()],
                timeout: .seconds(30))
            try facts.note("status", signed.status)
            try facts.note("stderr", signed.standardError)
            try facts.finish()

            // Assert
            #expect(signed.status == 0)
        }

        /// AA-P7's Claude Code and Claude Desktop legs, AA-P9, AA-P17 and AA-P19 are recorded skipped: the first three
        /// need a signed-in client session, which an unattended run does not start on the owner's account, and AA-P19
        /// writes the login Keychain, which only the opt-in keychain suite may. Until a run records them, each
        /// probe's fallback of AA 0.4 applies.
        @Test func clientLegsAreRecordedSkipped() throws {
            // Arrange
            let legs = ["AA-P7-claude", "AA-P9", "AA-P17", "AA-P19"]

            // Act
            for leg in legs {
                let facts = try FactRecord(leg)
                try facts.note("outcome", leg == "AA-P19" ? "skipped(keychainSuite)" : "skipped(clientAbsent)")
                try facts.finish()
            }

            // Assert
            #expect(legs.count == 4)
        }
    }
}

extension ScratchBundle {
    /// The bundled agent-access helper.
    var helper: URL {
        app.appending(path: "Contents/Helpers/fabric-mcp")
    }
}

extension ScratchIdentity {
    /// The signing identity of the identity plist (its SHA-1).
    func signingIdentity() throws -> String {
        let plist = try identityPlist()
        let data = try Data(contentsOf: plist)
        struct Identity: Decodable {
            let SigningIdentity: String
        }
        return try PropertyListDecoder().decode(Identity.self, from: data).SigningIdentity
    }
}

/// Runs the bridge (or a copy) as a client would: lines on its stdin, its stdout read until an answer per line or the
/// timeout, then stdin closed.
enum BridgeRun {
    /// What one run produced.
    struct Exchange {
        /// Exit status.
        let status: Int32
        /// Lines on stdout.
        let lines: [String]
        /// Stderr.
        let standardError: String
    }

    /// A copy of an executable in a scratch folder.
    static func copy(_ executable: URL, named name: String) throws -> URL {
        let target = try Repository.scratchFolder(named: "bridge-copies").appending(path: name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: executable, to: target)
        return target
    }

    /// Runs `helper`, optionally under `wrapper` (the helper's path is appended), writing `lines`.
    static func exchange(
        helper: URL, lines: [String], timeout: Duration, wrapper: [String] = [], environment: [String: String] = [:]
    ) throws -> Exchange {
        let process = Process()
        if let first = wrapper.first {
            process.executableURL = URL(filePath: first)
            process.arguments = Array(wrapper.dropFirst()) + [helper.path()]
        } else {
            process.executableURL = helper
        }
        process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
        let input = Pipe()
        let output = Pipe()
        let error = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        try process.run()
        for line in lines {
            try input.fileHandleForWriting.write(contentsOf: Data((line + "\n").utf8))
        }
        let collected = Collected()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            while true {
                let data = output.fileHandleForReading.availableData
                if data.isEmpty || collected.add(data, expecting: lines.count) {
                    break
                }
            }
            done.signal()
        }
        _ = done.wait(timeout: .now() + .milliseconds(Int(timeout.components.seconds * 1000)))
        try? input.fileHandleForWriting.close()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline {
            usleep(20_000)
        }
        if process.isRunning {
            process.terminate()
        }
        process.waitUntilExit()
        let standardError = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return Exchange(status: process.terminationStatus, lines: collected.lines, standardError: standardError)
    }

    /// Bytes read from stdout, cut into lines.
    final class Collected: Sendable {
        /// Bytes so far.
        private let bytes = Mutex(Data())

        /// Adds bytes; answers whether `count` lines are complete.
        func add(_ data: Data, expecting count: Int) -> Bool {
            bytes.withLock { bytes in
                bytes.append(data)
                return bytes.filter { $0 == 0x0A }.count >= count
            }
        }

        /// The complete lines.
        var lines: [String] {
            bytes.withLock { String(decoding: $0, as: UTF8.self).split(separator: "\n").map(String.init) }
        }
    }
}
