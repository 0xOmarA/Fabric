import Foundation
import Testing

extension PlatformChecks {
    /// Registration and launchd behaviour of the headless role (PN-P1, PN-P2; W0-7), once through the direct calls of
    /// the wave-0 checks and once through FabricPlatform's `ServiceManagementRegistration` and `RunningProcessProbe`
    /// (W10.1), which must reproduce what the direct calls recorded.
    @Suite struct AgentJob {
        /// PN-P1: registered from the UI role, launchd starts the main executable with the agent argument (ppid
        /// 1, activation policy `.prohibited`, the main bundle identifier), the UI role confirms that pid as the
        /// headless role (W0-12, backbone 3.3), launchd restarts it after `SIGKILL` and after a clean exit (F-PN4,
        /// re-measured), and the UI role's `unregister()` stops it.
        @Test(.registersABackgroundItem, arguments: ProbeBackend.allCases)
        func registeredHeadlessRoleLaunchesRestartsAndUnregisters(backend: ProbeBackend) async throws {
            // Arrange
            let bundle = try ScratchBundle.assemble(backend: backend)
            defer { bundle.tearDown() }
            let facts = try FactRecord(backend.factName("PN-P1"))
            let roles = try await bundle.startBothRoles()
            try facts.note("agentPpid", roles.agent.values["ppid"])
            try facts.note("agentPolicy", roles.agent.values["policy"])

            // Act
            let agentSeenByApp = try await bundle.perform("resolveApplication", on: .app, argument: String(roles.agent.pid))
            try facts.note("agentSeenByApp", agentSeenByApp.values)
            let killedAt = ContinuousClock.now
            kill(roles.agent.pid, SIGKILL)
            let afterKill = try await bundle.awaitLaunch(of: .agent, excluding: [roles.agent.pid], timeout: .seconds(20))
            try facts.note("restartAfterSigkill", "\(ContinuousClock.now - killedAt)")
            let quitAt = ContinuousClock.now
            _ = try await bundle.perform("quit", on: .agent)
            let afterQuit = try await bundle.awaitLaunch(
                of: .agent, excluding: [roles.agent.pid, afterKill.pid], timeout: .seconds(20))
            try facts.note("restartAfterCleanExit", "\(ContinuousClock.now - quitAt)")
            let unregistration = try await bundle.perform("unregister", on: .app, timeout: .seconds(20))
            try facts.note("unregisterOutcome", unregistration.values["outcome"])
            let stopped = try facts.note("agentStoppedByUnregister", await Processes.awaitExit(of: afterQuit.pid, within: .seconds(10)))
            try facts.finish()

            // Assert
            #expect(try roles.agent.value("backend") == backend.rawValue)
            #expect(try roles.interface.value("backend") == backend.rawValue)
            #expect(try roles.agent.value("ppid") == "1")
            #expect(try roles.agent.value("policy") == "prohibited")
            #expect(try roles.agent.value("bundleIdentifier") == ScratchBundle.identifier)
            #expect(try roles.agent.value("executablePath") == bundle.executable.resolvingSymlinksInPath().path())
            #expect(try roles.agent.value("arguments") == "--fabric-role=agent")
            #expect(Self.confirmsHeadlessRole(agentSeenByApp, of: bundle))
            #expect(try afterKill.value("ppid") == "1")
            #expect(try afterQuit.value("ppid") == "1")
            #expect(try unregistration.value("outcome") == "unregistered")
            #expect(stopped)
        }

        /// PN-P2 (W0-7): after an in-place rebuild and re-sign with the Apple Development identity, records
        /// whether launchd's `KeepAlive` restart starts the new executable without re-registration; an
        /// unregister-register pair then always yields an agent of the new build (PN-D2).
        @Test(.registersABackgroundItem, arguments: ProbeBackend.allCases)
        func rebuiltExecutableIsStartedOrRefusedAndReRegistrationRecovers(backend: ProbeBackend) async throws {
            // Arrange
            let bundle = try ScratchBundle.assemble(backend: backend)
            defer { bundle.tearDown() }
            let facts = try FactRecord(backend.factName("W0-7"))
            let roles = try await bundle.startBothRoles()
            let firstBuild = try facts.note("firstBuild", roles.agent.value("buildID"))
            _ = try await bundle.perform("quit", on: .app)
            try bundle.rebuild()
            let secondBuild = try facts.note("secondBuild", bundle.buildID())

            // Act
            kill(roles.agent.pid, SIGKILL)
            try await facts.note(
                "keepAliveStartedNewBuildWithoutReRegistration",
                bundle.recordAppears(within: .seconds(20)) {
                    $0.kind == .launched && $0.role == .agent && $0.values["buildID"] == secondBuild
                })
            try bundle.openInterface()
            let interface = try await bundle.awaitLaunch(of: .app, excluding: [roles.interface.pid])
            _ = try await bundle.perform("unregister", on: .app, timeout: .seconds(20))
            let earlier = Set(try bundle.records().filter { $0.kind == .launched && $0.role == .agent }.map(\.pid))
            let reRegistration = try await bundle.perform("register", on: .app)
            let recovered = try await bundle.awaitLaunch(of: .agent, excluding: earlier, timeout: .seconds(30))
            try facts.note("recoveredBuild", recovered.values["buildID"])
            try facts.finish()

            // Assert
            #expect(firstBuild != secondBuild)
            #expect(try interface.value("backend") == backend.rawValue)
            #expect(try interface.value("buildID") == secondBuild)
            #expect(try reRegistration.value("outcome") == "registered")
            #expect(try recovered.value("buildID") == secondBuild)
            #expect(try recovered.value("ppid") == "1")
        }

        /// Whether `answer`, the UI role's `resolveApplication` of the launchd-spawned headless role, shows that role.
        /// The direct calls may leave the pid unresolved (W0-12 records which branch holds, PN 0.3), or resolve it with
        /// the bundle's executable, policy `.prohibited` and identifier. `RunningProcessProbe` must classify it as
        /// `headlessRole`: the app confirms the agent that way before `SIGTERM` (backbone 3.3), on the resolved
        /// branch F-PN27 recorded.
        private static func confirmsHeadlessRole(_ answer: ProbeRecord, of bundle: ScratchBundle) -> Bool {
            switch bundle.backend {
            case .platformCalls:
                answer.values["resolution"] == "unresolved"
                    || (answer.values["executablePath"] == bundle.executable.resolvingSymlinksInPath().path()
                        && answer.values["policy"] == "prohibited"
                        && answer.values["bundleIdentifier"] == ScratchBundle.identifier)
            case .productionAdapters:
                answer.values["classification"] == "headlessRole"
            }
        }
    }
}
