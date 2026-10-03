import Foundation
import Testing

extension PlatformChecks {
    /// Activation from the headless role and process signals reaching it (PN-P3, PN-P4; W0-3 automated part).
    @Suite final class Activation {
        /// The scratch bundle of this check.
        let bundle: ScratchBundle

        /// Assembles a fresh scratch bundle.
        init() throws {
            bundle = try ScratchBundle.assemble()
        }

        /// Unregisters and cleans up whatever the check left behind; `SettingsGuard` restores the "Allow notifications"
        /// switch `startBothRoles` may have turned on.
        deinit {
            bundle.tearDown()
        }

        /// PN-P3 (F-PN5, W0-3): `openFreshInstance` from the headless role starts a UI-role process with the
        /// activation argument when no UI runs (cold); with a UI running (warm) the fresh instance stays
        /// `.accessory`, yields activation to the running UI, which activates for that sequence, and exits without
        /// a window. Whether the UI actually came to the front is observed by `FabricTestDriver` in PN-M1 and
        /// PN-M2 (`NotificationResponseChecks`).
        @Test func activationReachesTheUIColdAndWarm() async throws {
            // Arrange
            let facts = try FactRecord("PN-P3")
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
            #expect(cold.values["launchedPid"] == String(coldInterface.pid))
            #expect(try coldInterface.value("policy") == "regular")
            #expect(warm.values["launchedPid"] == String(activator.pid))
            #expect(try activator.value("target") == String(coldInterface.pid))
            #expect(try activator.value("policy") == "accessory")
            #expect(activation.pid == coldInterface.pid)
            #expect(activatorExited)
        }

        /// PN-P4 (F-PN6 for the headless role): a distributed notification posted by another process reaches the
        /// launchd-spawned headless role in `.prohibited` at once.
        @Test func headlessRoleReceivesProcessSignals() async throws {
            // Arrange
            let facts = try FactRecord("PN-P4")
            let roles = try await bundle.startBothRoles()

            // Act
            let postedAt = ContinuousClock.now
            let answer = try await bundle.perform("ping", on: .agent, timeout: .seconds(5))
            let latency = ContinuousClock.now - postedAt
            try facts.note("latency", "\(latency)")
            try facts.finish()

            // Assert
            #expect(answer.pid == roles.agent.pid)
            #expect(try answer.value("ppid") == "1")
            #expect(try answer.value("policy") == "prohibited")
            #expect(latency < .seconds(2))
        }
    }
}
