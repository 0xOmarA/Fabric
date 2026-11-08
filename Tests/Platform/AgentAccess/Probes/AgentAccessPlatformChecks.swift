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
        struct Listening {
            /// The bundle.
            let bundle: ScratchBundle
            /// Its running roles.
            let roles: RunningRoles
        }

        /// The scratch bundle with the probe listener named, both roles started (the UI role registers the agent).
        /// The notification permission is left as it is: no agent-access leg posts a notification, so no leg's answer
        /// may depend on the driver switching notifications on in System Settings.
        static func listening() async throws -> Listening {
            let bundle = try ScratchBundle.assemble()
            try Data().write(to: bundle.results.appending(path: "access-listener"))
            let roles = try await bundle.startBothRoles(authorization: .leaveUndecided)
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

        /// AA-P2, AA-P11: the probe listener requires the helper's identifier and the probe's own team. An unsigned
        /// copy of the bridge and an ad-hoc copy signed as `<bundle id>.mcp` are refused by that requirement (no
        /// connection, the bridge says unavailable); a copy signed by the team without the hardened runtime passes it
        /// and is refused by the measurement of the connecting code, which the bridge sees as the agent closing it as
        /// unidentifiable; a copy re-signed with Fabric's identity as `<bundle id>.mcp` (AA-P18) is served. Each copy
        /// sits in a scratch bundle's `Contents/Helpers` beside the scratch app's own `Info.plist`, so it looks up the
        /// scratch bundle's service as the bundled bridge does (`BridgeMain.enclosingBundleIdentifier`).
        @Test func peerRequirementsRefuseAnImpostorOnEitherSide() async throws {
            // Arrange
            let bundle = try await Self.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P2")
            let identity = try ScratchIdentity.standard.signingIdentity()
            let unsigned = try BridgeRun.copyIntoBundle(bundle.helper, of: bundle, named: "fabric-mcp-unsigned")
            _ = try Processes.tool("/usr/bin/codesign", ["--remove-signature", unsigned.path()])
            let adHoc = try BridgeRun.copyIntoBundle(bundle.helper, of: bundle, named: "fabric-mcp-adhoc")
            _ = try Processes.tool("/usr/bin/codesign", ["--force", "--sign", "-", "--options", "runtime", "-i", ScratchBundle.identifier + ".mcp", adHoc.path()])
            let soft = try BridgeRun.copyIntoBundle(bundle.helper, of: bundle, named: "fabric-mcp-soft")
            _ = try Processes.tool("/usr/bin/codesign", ["--force", "--sign", identity, "-i", ScratchBundle.identifier + ".mcp", soft.path()])
            let resigned = try BridgeRun.copyIntoBundle(bundle.helper, of: bundle, named: "fabric-mcp-resigned")
            _ = try Processes.tool(
                "/usr/bin/codesign", ["--force", "--sign", identity, "--options", "runtime", "-i", ScratchBundle.identifier + ".mcp", resigned.path()])

            // Act
            let refusedUnsigned = try BridgeRun.exchange(helper: unsigned, lines: [Self.toolsList], timeout: .seconds(20))
            let refusedAdHoc = try BridgeRun.exchange(helper: adHoc, lines: [Self.toolsList], timeout: .seconds(20))
            let measuredBeforeSoft = try bundle.records().filter { $0.token == "access-connection" }.count
            let refusedSoft = try BridgeRun.exchange(helper: soft, lines: [Self.toolsList], timeout: .seconds(20))
            let honest = try BridgeRun.exchange(helper: resigned, lines: [Self.toolsList], timeout: .seconds(20))
            let measured = try bundle.records().filter { $0.token == "access-connection" }.map(\.values)
            try facts.note("unsigned", [String(refusedUnsigned.status), refusedUnsigned.standardError])
            try facts.note("adHoc", [String(refusedAdHoc.status), refusedAdHoc.standardError])
            try facts.note("notHardened", [String(refusedSoft.status), refusedSoft.standardError])
            try facts.note("measurements", measured)
            try facts.finish()

            // Assert
            #expect(refusedUnsigned.lines.isEmpty && refusedUnsigned.status == 69)
            #expect(refusedAdHoc.lines.isEmpty && refusedAdHoc.status == 69)
            #expect(measuredBeforeSoft == 0, "a copy the requirement refuses was measured")
            #expect(refusedSoft.lines.isEmpty && refusedSoft.status == 69)
            #expect(refusedSoft.standardError.contains("could not identify the app"))
            #expect(measured.first?["failure"] == "connectingCodeNotHardened")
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

        /// AA-P13 and AA-P7's shell and Python legs, and the signed probe client: the measurement names the real
        /// launcher: a program run under `/bin/sh -c` measures as the shell's parent with no step (the shell `exec`s a
        /// single command, so the program's parent is the shell's parent), the counterpart Python
        /// as itself, and the launcher the test compiles and signs (AA-P18) as itself, by its pid.
        @Test func parentMeasurementNamesTheRealClient() async throws {
            // Arrange
            let bundle = try await Self.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P13")
            let python = Repository.root.appending(path: ".tools/venv/bin/python")
            let launcher = try AccessProbePrograms.launcher()

            // Act
            _ = try BridgeRun.exchange(
                helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(20), wrapper: ["/bin/sh", "-c", "\"$0\""])
            _ = try BridgeRun.exchange(
                helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(20),
                wrapper: [python.path(), "-I", "-c", "import subprocess, sys; sys.exit(subprocess.call([sys.argv[1]]))"])
            let probeClient = try BridgeRun.exchange(
                helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(20), wrapper: [launcher.path(), "wait"])
            let measured = try bundle.records().filter { $0.token == "access-connection" }.map(\.values)
            try facts.note("measurements", measured)
            try facts.finish()

            // Assert
            #expect(measured.count == 3)
            #expect(measured.first?["steps"] == "0")
            #expect(measured.allSatisfy { $0["outcome"] == "measured" })
            #expect(measured.last?["code"]?.contains(launcher.lastPathComponent) == true)
            #expect(probeClient.lines.first?.contains(#""tools""#) == true)
        }

        /// AA-P13's parent legs with the real listener: a client whose parent exited before it was measured (it
        /// declares the parent it had) is closed as unidentifiable; when the measured parent exits while the client
        /// stays connected, the listener closes the connection with `clientExited`; a process that spawns the client
        /// and then `exec`s a signed command-line binary is measured as that binary (the documented limit of 3.5,
        /// recorded, not a failure); the same with a platform application binary started outside launchd is closed as
        /// unidentifiable, because an application's parent must be launchd. The client waits for its parent's exec on
        /// the kernel's exec event, and the command-line binary is `cat` reading the launcher's open stdin, so the
        /// parent stays alive until the leg ends it and no wait races a sleep.
        @Test func listenerFollowsTheMeasuredParent() async throws {
            // Arrange
            let bundle = try await Self.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P13-parent")
            let service = ScratchBundle.identifier + ".mcp"
            let forger = try AccessProbePrograms.forgingClient(signedAs: service)
            let launcher = try AccessProbePrograms.launcher()
            let ending = ["close ", "ended", "unavailable", "unverified"]

            // Act
            let orphan = try WatchedRun.start(launcher, arguments: ["leave:200", forger.path(), "--service", service, "--parent", "orphaned"])
            let orphanLine = await orphan.awaitLine(startingWith: ending, timeout: .seconds(30))
            orphan.stop()
            let staying = try WatchedRun.start(launcher, arguments: ["leave:3000", forger.path(), "--service", service, "--stay"])
            let stayingAnswer = await staying.awaitLine(startingWith: ["answer "], timeout: .seconds(30))
            let stayingClose = await staying.awaitLine(startingWith: ending, timeout: .seconds(30))
            staying.stop()
            let commandLine = try WatchedRun.start(
                launcher, arguments: ["exec", forger.path(), "--service", service, "--after-parent-exec", "/bin/cat", "--", "/bin/cat"])
            let commandLineLine = await commandLine.awaitLine(startingWith: ["answer "] + ending, timeout: .seconds(30))
            commandLine.stop()
            let application = try WatchedRun.start(
                launcher,
                arguments: [
                    "exec", forger.path(), "--service", service, "--after-parent-exec", AccessProbePrograms.platformApplication.path(), "--",
                    AccessProbePrograms.platformApplication.path(),
                ])
            let applicationLine = await application.awaitLine(startingWith: ["answer "] + ending, timeout: .seconds(30))
            application.stop()
            let measured = try bundle.records().filter { $0.token == "access-connection" }.map(\.values)
            try facts.note("orphan", orphanLine ?? "none")
            try facts.note("stayingClose", stayingClose ?? "none")
            try facts.note("execCommandLine", commandLineLine ?? "none")
            try facts.note("execApplication", applicationLine ?? "none")
            try facts.note("measurements", measured)
            try facts.finish()

            // Assert
            #expect(orphanLine == "close unidentifiable")
            #expect(stayingAnswer?.contains(#""tools""#) == true)
            #expect(stayingClose == "close clientExited")
            #expect(commandLineLine?.hasPrefix("answer ") == true)
            #expect(measured.contains { $0["outcome"] == "measured" && $0["code"]?.contains("com.apple.cat") == true })
            #expect(applicationLine == "close unidentifiable")
            #expect(measured.contains { $0["failure"] == "applicationNotLaunchedByLaunchd" })
        }

        /// AA-P11's forged hellos through the real XPC listener, from a probe the test signs with Fabric's identity as
        /// `<bundle id>.mcp` (AA-P18): claiming the pid of another live process (the parent of a second, honest
        /// connection) as its parent closes it for the mismatch; with its honest parent it is measured as its own
        /// launcher, never as the process it claimed; a hello with extra members claiming a test identity is measured
        /// from the kernel only.
        @Test func forgedHellosAreMeasuredFromTheKernelOnly() async throws {
            // Arrange
            let bundle = try await Self.listening().bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P11-forged")
            let service = ScratchBundle.identifier + ".mcp"
            let forger = try AccessProbePrograms.forgingClient(signedAs: service)
            let launcher = try AccessProbePrograms.launcher()
            let honest = try WatchedRun.start(launcher, arguments: ["wait", bundle.helper.path()])
            defer { honest.stop() }
            try honest.input.fileHandleForWriting.write(contentsOf: Data((Self.toolsList + "\n").utf8))
            let honestAnswer = await honest.awaitLine(startingWith: [#"{"jsonrpc""#], timeout: .seconds(30))
            let claimed = honest.process.processIdentifier
            let ownPID = ProcessInfo.processInfo.processIdentifier

            // Act
            let claiming = try Processes.run(forger, arguments: ["--service", service, "--parent", "pid:\(claimed)"], timeout: .seconds(40))
            let truthful = try Processes.run(forger, arguments: ["--service", service], timeout: .seconds(40))
            let decorated = try Processes.run(forger, arguments: ["--service", service, "--extra"], timeout: .seconds(40))
            let measured = try bundle.records().filter { $0.token == "access-connection" }.map(\.values)
            try facts.note("claiming", claiming.standardOutput)
            try facts.note("truthful", truthful.standardOutput)
            try facts.note("decorated", decorated.standardOutput)
            try facts.note("measurements", measured)
            try facts.finish()

            // Assert
            #expect(honestAnswer != nil)
            #expect(measured.first?["pid"] == String(claimed))
            #expect(claiming.standardOutput.contains("close unidentifiable"))
            #expect(measured.contains { $0["failure"] == "parentMismatch" })
            #expect(truthful.standardOutput.contains("answer "))
            #expect(decorated.standardOutput.contains("answer "))
            let forgedMeasurements = measured.dropFirst().filter { $0["outcome"] == "measured" }
            #expect(forgedMeasurements.count == 2)
            #expect(forgedMeasurements.allSatisfy { $0["pid"] == String(ownPID) })
            #expect(measured.allSatisfy { $0["code"]?.contains("TESTTEAM01") != true && $0["code"]?.contains("forged-identity") != true })
        }

        /// AA-P11's last leg: a listener of another identity on the service is refused by the bridge's requirement on
        /// Fabric. The scratch app is re-signed under another identifier with the same team and its agent stopped; a
        /// probe client signed as `<bundle id>.mcp` without any requirement on the listener then starts the re-signed
        /// agent and is answered (so a listener of another identity is there), the same probe with the bridge's own
        /// requirement on Fabric (identifier, Apple's anchor, the team) reads `unverified` (so the requirement is what
        /// refuses it), and the bundled bridge forwards nothing and exits 69 with its fixed line.
        @Test func bridgeRefusesAListenerOfAnotherIdentity() async throws {
            // Arrange
            let listening = try await Self.listening()
            let bundle = listening.bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P11-listener")
            let identity = try ScratchIdentity.standard.signingIdentity()
            let service = ScratchBundle.identifier + ".mcp"
            let forger = try AccessProbePrograms.forgingClient(signedAs: service)
            let team = try Self.team(of: bundle.helper)
            let requirement = "identifier \"\(ScratchBundle.identifier)\" and anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
            _ = try Processes.tool("/usr/bin/codesign", ["--force", "--sign", identity, "-i", ScratchBundle.identifier + ".impostor", bundle.app.path()])
            kill(listening.roles.agent.pid, SIGKILL)
            _ = await Processes.awaitExit(of: listening.roles.agent.pid, within: .seconds(10))

            // Act
            let unrequired = try Processes.run(forger, arguments: ["--service", service], timeout: .seconds(45))
            let required = try Processes.run(forger, arguments: ["--service", service, "--require", requirement], timeout: .seconds(45))
            let refused = try BridgeRun.exchange(helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(45))
            try facts.note("withoutRequirement", unrequired.standardOutput)
            try facts.note("withRequirement", required.standardOutput)
            try facts.note("status", refused.status)
            try facts.note("stderr", refused.standardError)
            try facts.finish()

            // Assert
            #expect(unrequired.standardOutput.contains("answer "))
            #expect(required.standardOutput.contains("unverified"))
            #expect(refused.lines.isEmpty)
            #expect(refused.status == 69)
            #expect(refused.standardError.hasPrefix("fabric-mcp: "))
        }

        /// AA-P3's name-claim half: while the agent is down, another same-user process cannot check in for the
        /// service's name (launchd gives it only to the job whose plist declares it), and the bundled bridge's next
        /// lookup is answered by the relaunched agent, never by the claimer.
        @Test func anotherProcessCannotClaimTheNameWhileTheAgentIsDown() async throws {
            // Arrange
            let listening = try await Self.listening()
            let bundle = listening.bundle
            defer { bundle.tearDown() }
            let facts = try FactRecord("AA-P3-claim")
            let claimer = try AccessProbePrograms.nameClaimer()
            kill(listening.roles.agent.pid, SIGKILL)
            _ = await Processes.awaitExit(of: listening.roles.agent.pid, within: .seconds(10))

            // Act
            let claim = try Processes.run(claimer, arguments: [ScratchBundle.identifier + ".mcp"], timeout: .seconds(10))
            let exchange = try BridgeRun.exchange(helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(45))
            let relaunched = try await bundle.awaitLaunch(of: .agent, excluding: [listening.roles.agent.pid], timeout: .seconds(45))
            try facts.note("claim", claim.standardOutput)
            try facts.note("claimStatus", claim.status)
            try facts.note("answer", exchange.lines.first ?? "")
            try facts.finish()

            // Assert
            #expect(claim.status != 0)
            #expect(!claim.standardOutput.contains("claim 0"))
            #expect(exchange.lines.first?.contains(#""tools""#) == true)
            #expect(try relaunched.value("ppid") == "1")
        }

        /// The team of the code at `path`, as `codesign` reads its signature.
        private static func team(of path: URL) throws(PlatformCheckError) -> String {
            let shown = try Processes.tool("/usr/bin/codesign", ["-dv", "--verbose=2", path.path()])
            let line = (shown.standardError + shown.standardOutput).split(separator: "\n").first { $0.hasPrefix("TeamIdentifier=") }
            guard let team = line.map({ String($0.dropFirst("TeamIdentifier=".count)) }), !team.isEmpty, team != "not set" else {
                throw .processFailed("the bridge has no team in its signature")
            }
            return team
        }

        /// AA-P4, AA-P16: an agent with the listener and no peer has no idle wakeup, the same number of threads as the
        /// same agent without the listener, and a footprint within AA-B1's 0.35 MB of it. Both samples come from one
        /// scratch bundle, so no second bundle's launch is waited for: its agent is sampled without the listener, then
        /// the listener is named, the agent stopped, and the bundled bridge's lookup starts it again on demand (AA-P1)
        /// with the listener, which is sampled once it reports listening.
        @Test func idleListenerCostsNothing() async throws {
            // Arrange
            let facts = try FactRecord("AA-P4")
            let bundle = try ScratchBundle.assemble()
            defer { bundle.tearDown() }
            let roles = try await bundle.startBothRoles(authorization: .leaveUndecided)
            let withoutListener = try Self.idleSample(of: roles.agent.pid)
            try Data().write(to: bundle.results.appending(path: "access-listener"))
            kill(roles.agent.pid, SIGKILL)
            _ = await Processes.awaitExit(of: roles.agent.pid, within: .seconds(10))
            _ = try BridgeRun.exchange(helper: bundle.helper, lines: [Self.toolsList], timeout: .seconds(45))
            let relaunched = try await bundle.awaitLaunch(of: .agent, excluding: [roles.agent.pid], timeout: .seconds(45))
            _ = try await bundle.awaitRecord("the access listener", timeout: .seconds(20)) { $0.token == "access-listener" }
            guard let pid = Int32(try relaunched.value("pid")) else {
                throw PlatformCheckError.processFailed("the relaunched agent named no pid")
            }

            // Act
            let withListener = try Self.idleSample(of: pid)
            try facts.note("withListener", withListener)
            try facts.note("withoutListener", withoutListener)
            try facts.finish()

            // Assert
            #expect(withListener.idleWakeups == 0)
            #expect(withListener.threads == withoutListener.threads)
            #expect(abs(withListener.footprintBytes - withoutListener.footprintBytes) <= 350_000)
        }

        /// The last of two `top` samples ten seconds apart: threads, idle wakeups and footprint (`mem`).
        private static func idleSample(of pid: Int32) throws(PlatformCheckError) -> IdleSample {
            let sample = try Processes.tool("/usr/bin/top", ["-l", "2", "-s", "10", "-pid", String(pid), "-stats", "pid,th,idlew,mem"])
            let line = sample.standardOutput.split(separator: "\n").last { $0.hasPrefix(String(pid)) }
            let columns = line?.split(separator: " ").map(String.init) ?? []
            guard columns.count == 4, let threads = Int(columns[1].split(separator: "/").first.map(String.init) ?? ""),
                let wakeups = Int(columns[2]), let footprint = Self.bytes(columns[3])
            else {
                throw .processFailed("top answered an unexpected sample: \(line.map(String.init) ?? sample.standardOutput)")
            }
            return IdleSample(threads: threads, idleWakeups: wakeups, footprintBytes: footprint)
        }

        /// Bytes of a `top` size (`812K`, `12M`, `1.5G`, with an optional `+` or `-`).
        private static func bytes(_ text: String) -> Int64? {
            let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "+-"))
            guard let unit = trimmed.last, let value = Double(trimmed.dropLast()) else {
                return Int64(trimmed)
            }
            switch unit {
            case "B": return Int64(value)
            case "K": return Int64(value * 1_024)
            case "M": return Int64(value * 1_048_576)
            case "G": return Int64(value * 1_073_741_824)
            default: return nil
            }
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

        /// AA-P7's Claude Code and Claude Desktop legs, AA-P13's `claude -p` leg, AA-P9, AA-P17 and AA-P19 are recorded
        /// skipped: the first four need a signed-in client session, which an unattended run does not start on the
        /// owner's account, and AA-P19 writes the login Keychain, which only the opt-in keychain suite may. A client leg
        /// is `skipped(clientAbsent)` only when its client is not installed, and `skipped(needsSignedInSession)` when it
        /// is, with the paths found as evidence. Until a run records them, each probe's fallback of AA 0.4 applies.
        @Test func clientLegsAreRecordedSkipped() throws {
            // Arrange
            let installed = ClientInstallation.current()
            let legs: [String: String] = [
                "AA-P7-claude": installed.reason(needing: [.code, .desktop]),
                "AA-P13-claude": installed.reason(needing: [.code]),
                "AA-P9": installed.reason(needing: [.code]),
                "AA-P17": installed.reason(needing: [.code]),
                "AA-P19": "skipped(keychainSuite)",
            ]

            // Act
            for (leg, outcome) in legs.sorted(by: { $0.key < $1.key }) {
                let facts = try FactRecord(leg)
                try facts.note("outcome", outcome)
                try facts.note("installed", installed.paths)
                try facts.finish()
            }

            // Assert
            #expect(legs.count == 5)
            #expect(legs["AA-P13-claude"] == (installed.paths[.code] == nil ? "skipped(clientAbsent)" : "skipped(needsSignedInSession)"))
        }
    }
}

/// Which of the third-party clients AA-P7, AA-P9, AA-P13 and AA-P17 need are installed on this Mac, found by their
/// files alone (no client is started).
struct ClientInstallation {
    /// A client a leg needs.
    enum Client: String, Hashable, Encodable, CodingKeyRepresentable {
        /// The Claude Code command-line agent.
        case code
        /// The Claude desktop application.
        case desktop
    }

    /// The path each installed client was found at.
    let paths: [Client: String]

    /// The installation now: the desktop application in `/Applications`, the command-line agent in the places its
    /// installers use (the suite's own `PATH` need not include them).
    static func current() -> ClientInstallation {
        let home = FileManager.default.homeDirectoryForCurrentUser.path(percentEncoded: false)
        let code = [home + "/.local/bin/claude", home + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        let desktop = ["/Applications/Claude.app"].first { FileManager.default.fileExists(atPath: $0) }
        var paths: [Client: String] = [:]
        paths[.code] = code
        paths[.desktop] = desktop
        return ClientInstallation(paths: paths)
    }

    /// The skip outcome of a leg that needs `clients`: absent when any of them is missing, otherwise the signed-in
    /// session an unattended run does not start.
    func reason(needing clients: [Client]) -> String {
        clients.allSatisfy { paths[$0] != nil } ? "skipped(needsSignedInSession)" : "skipped(clientAbsent)"
    }
}

/// One idle sample of an agent process.
struct IdleSample: Sendable, Encodable {
    /// Threads.
    let threads: Int
    /// Idle wakeups over the sample.
    let idleWakeups: Int
    /// Footprint in bytes.
    let footprintBytes: Int64
}

extension ScratchBundle {
    /// The bundled agent-access helper.
    var helper: URL {
        app.appending(path: "Contents/Helpers/fabric-mcp")
    }
}

extension ScratchIdentity {
    /// The signing identity of the identity plist (its SHA-1).
    func signingIdentity() throws(PlatformCheckError) -> String {
        let plist = try identityPlist()
        return try Repository.plistString("SigningIdentity", in: plist)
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

    /// A copy of `helper` at `<name>.app/Contents/Helpers/fabric-mcp` in a scratch folder, beside a copy of `bundle`'s
    /// `Info.plist`, so the copy reads the scratch bundle's identifier as the bundled bridge does.
    static func copyIntoBundle(_ helper: URL, of bundle: ScratchBundle, named name: String) throws -> URL {
        let app = try Repository.scratchFolder(named: "bridge-bundles").appending(path: "\(name).app", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: app)
        let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
        let helpers = contents.appending(path: "Helpers", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: bundle.app.appending(path: "Contents/Info.plist"), to: contents.appending(path: "Info.plist"))
        let target = helpers.appending(path: "fabric-mcp")
        try FileManager.default.copyItem(at: helper, to: target)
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
