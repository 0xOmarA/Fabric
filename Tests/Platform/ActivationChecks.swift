import Foundation
import Testing

extension PlatformChecks {
    /// Activation from the headless role and process signals reaching it (PN-P3, PN-P4; W0-3 automated part), once
    /// through the direct calls of the wave-0 checks and once through FabricPlatform's `ApplicationLauncher`,
    /// `RunningProcessProbe` and `DistributedProcessSignals` (W10.1), which must reproduce what the direct calls
    /// recorded.
    @Suite struct Activation {
        /// PN-P3 (F-PN5, W0-3): `openFreshInstance` from the headless role starts a UI-role process with the
        /// activation argument when no UI runs (cold); with a UI running (warm) the fresh instance stays
        /// `.accessory`, yields activation to the running UI, which activates for that sequence, and exits without
        /// a window. Whether the UI actually came to the front is observed by `FabricTestDriver` in PN-M1 and
        /// PN-M2 (`NotificationResponseChecks`). The direct calls report the launched pid; the adapter reports only
        /// the outcome, so its launches are known by the sequence the launched process records.
        @Test(.registersABackgroundItem, .takesFocus, arguments: ProbeBackend.allCases)
        func activationReachesTheUIColdAndWarm(backend: ProbeBackend) async throws {
            // Arrange
            let bundle = try ScratchBundle.assemble(backend: backend)
            defer { bundle.tearDown() }
            let facts = try FactRecord(backend.factName("PN-P3"))
            let roles = try await bundle.startBothRoles()
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))

            // Act
            let cold = try await bundle.perform("openFreshInstance", on: .agent, argument: "7", timeout: .seconds(20))
            try facts.note("coldLaunchedPid", cold.values["launchedPid"])
            let coldInterface = try await bundle.awaitRecord("the cold UI launch", timeout: .seconds(20)) {
                $0.kind == .launched && $0.role == .app && $0.values["sequence"] == "7"
            }
            let warm = try await bundle.perform("openFreshInstance", on: .agent, argument: "8", timeout: .seconds(20))
            let activator = try await bundle.awaitRecord("the activator", timeout: .seconds(20)) {
                $0.kind == .activatorYielded && $0.values["sequence"] == "8"
            }
            try facts.note("activatorTarget", activator.values["target"])
            let activation = try await bundle.awaitRecord("the warm activation", timeout: .seconds(20)) {
                $0.kind == .activated && $0.values["sequence"] == "8"
            }
            let activatorExited = try facts.note("activatorExited", await Processes.awaitExit(of: activator.pid, within: .seconds(10)))
            try facts.finish()

            // Assert
            #expect(try cold.value("outcome") == "launched")
            #expect(try warm.value("outcome") == "launched")
            #expect(Self.launchNames(cold, coldInterface, in: backend))
            #expect(Self.launchNames(warm, activator, in: backend))
            #expect(try coldInterface.value("backend") == backend.rawValue)
            #expect(try coldInterface.value("policy") == "regular")
            #expect(try activator.value("backend") == backend.rawValue)
            #expect(try activator.value("target") == String(coldInterface.pid))
            #expect(try activator.value("policy") == "accessory")
            #expect(activation.pid == coldInterface.pid)
            #expect(activatorExited)
        }

        /// PN-P4 (F-PN6 for the headless role): a distributed notification posted by another process reaches the
        /// launchd-spawned headless role in `.prohibited` at once, and so does a process signal the UI role posts
        /// through the backend (`postSignal`), which the headless role records when it arrives.
        @Test(.registersABackgroundItem, arguments: ProbeBackend.allCases)
        func headlessRoleReceivesProcessSignals(backend: ProbeBackend) async throws {
            // Arrange
            let bundle = try ScratchBundle.assemble(backend: backend)
            defer { bundle.tearDown() }
            let facts = try FactRecord(backend.factName("PN-P4"))
            let roles = try await bundle.startBothRoles()

            // Act
            let postedAt = ContinuousClock.now
            let answer = try await bundle.perform("ping", on: .agent, timeout: .seconds(5))
            let latency = ContinuousClock.now - postedAt
            try facts.note("latency", "\(latency)")
            let signalledAt = ContinuousClock.now
            let posted = try await bundle.perform("postSignal", on: .app)
            let received = try await bundle.awaitRecord("the signal in the headless role", timeout: .seconds(5)) {
                $0.kind == .signalReceived && $0.role == .agent
            }
            try facts.note("signalLatency", "\(ContinuousClock.now - signalledAt)")
            try facts.finish()

            // Assert
            #expect(answer.pid == roles.agent.pid)
            #expect(try answer.value("backend") == backend.rawValue)
            #expect(try answer.value("ppid") == "1")
            #expect(try answer.value("policy") == "prohibited")
            #expect(latency < .seconds(2))
            #expect(posted.pid == roles.interface.pid)
            #expect(try posted.value("posted") == "accountsChanged")
            #expect(received.pid == roles.agent.pid)
            #expect(try received.value("signal") == "accountsChanged")
        }

        /// Whether `launch`, an `openFreshInstance` answer, names `launched`, the record of the process it started: the
        /// direct calls report its pid; the adapter reports none, and the sequence `launched` recorded is the link.
        private static func launchNames(_ launch: ProbeRecord, _ launched: ProbeRecord, in backend: ProbeBackend) -> Bool {
            switch backend {
            case .platformCalls: launch.values["launchedPid"] == String(launched.pid)
            case .productionAdapters: launch.values["launchedPid"] == nil && launch.values["sequence"] == launched.values["sequence"]
            }
        }
    }
}
