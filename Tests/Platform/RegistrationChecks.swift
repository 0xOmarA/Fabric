import Foundation
import Testing

extension PlatformChecks {
    /// Registration and launchd behaviour of the headless role (PN-P1, PN-P2; W0-7, W0-9, W0-12; backbone F24).
    @Suite final class Registration {
        /// The scratch bundle of this check.
        let bundle: ScratchBundle

        /// Assembles a fresh scratch bundle.
        init() throws {
            bundle = try ScratchBundle.assemble()
        }

        /// Unregisters and cleans up whatever the check left behind.
        deinit {
            bundle.tearDown()
        }

        /// PN-P1: registered from the UI role, launchd starts the main executable with the agent argument (ppid
        /// 1, activation policy `.prohibited`, the main bundle identifier), restarts it after `SIGKILL` and after a
        /// clean exit (F-PN4, re-measured), and the UI role's `unregister()` stops it.
        @Test func registeredHeadlessRoleLaunchesRestartsAndUnregisters() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()

            // Act
            let killedAt = ContinuousClock.now
            kill(roles.agent.pid, SIGKILL)
            let afterKill = try await bundle.awaitLaunch(of: .agent, excluding: [roles.agent.pid], timeout: .seconds(20))
            let restartAfterKill = ContinuousClock.now - killedAt
            let quitAt = ContinuousClock.now
            _ = try await bundle.perform("quit", on: .agent)
            let afterQuit = try await bundle.awaitLaunch(
                of: .agent, excluding: [roles.agent.pid, afterKill.pid], timeout: .seconds(20))
            let restartAfterQuit = ContinuousClock.now - quitAt
            let unregistration = try await bundle.perform("unregister", on: .app, timeout: .seconds(20))
            let stopped = await Processes.awaitExit(of: afterQuit.pid, within: .seconds(10))
            try PlatformSuite.recordFacts(
                "PN-P1",
                [
                    "agentPpid": try roles.agent.value("ppid"), "agentPolicy": try roles.agent.value("policy"),
                    "restartAfterSigkill": "\(restartAfterKill)", "restartAfterCleanExit": "\(restartAfterQuit)",
                    "unregisterOutcome": try unregistration.value("outcome"), "agentStoppedByUnregister": "\(stopped)",
                ])

            // Assert
            #expect(try roles.agent.value("ppid") == "1")
            #expect(try roles.agent.value("policy") == "prohibited")
            #expect(try roles.agent.value("bundleIdentifier") == ScratchBundle.identifier)
            #expect(try roles.agent.value("executablePath") == bundle.executable.resolvingSymlinksInPath().path())
            #expect(try roles.agent.value("arguments") == "--fabric-role=agent")
            #expect(try afterKill.value("ppid") == "1")
            #expect(try afterQuit.value("ppid") == "1")
            #expect(try unregistration.value("outcome") == "unregistered")
            #expect(stopped)
        }

        /// W0-9: the headless role's own `unregister()` either removes the job (the agent ends and is not
        /// restarted) or is refused and the agent stays idle; in neither branch does `KeepAlive` restart it in a
        /// loop (PN 1.2.4). The branch is recorded.
        @Test func headlessRoleOwnUnregisterRemovesTheJobOrLeavesItIdle() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()

            // Act
            let own = try await bundle.perform("unregister", on: .agent, timeout: .seconds(20))
            let relaunched = try await bundle.recordAppears(within: .seconds(15)) {
                $0.kind == .launched && $0.role == .agent && $0.pid != roles.agent.pid
            }
            let stillRunning = Processes.isAlive(roles.agent.pid)
            let status = try await bundle.perform("registrationStatus", on: .app)
            try PlatformSuite.recordFacts(
                "W0-9",
                [
                    "ownUnregisterOutcome": try own.value("outcome"), "statusAfter": try status.value("status"),
                    "agentStillRunning": "\(stillRunning)", "restartedByKeepAlive": "\(relaunched)",
                ])

            // Assert
            #expect(["unregistered", "failed"].contains(try own.value("outcome")))
            #expect(!relaunched)
            #expect(try status.value("status") == "notRegistered" || stillRunning)
        }

        /// W0-12 (backbone F24): whether `NSRunningApplication(processIdentifier:)` resolves the launchd-spawned
        /// headless role with this bundle's executable and policy `.prohibited`; the UI role is resolved with
        /// policy `.regular` in either branch (PN 0.3). The branch is recorded.
        @Test func runningApplicationResolvesTheHeadlessPid() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()

            // Act
            let agentSeenByApp = try await bundle.perform("resolveApplication", on: .app, argument: String(roles.agent.pid))
            let appSeenByAgent = try await bundle.perform(
                "resolveApplication", on: .agent, argument: String(roles.interface.pid))
            try PlatformSuite.recordFacts("W0-12", agentSeenByApp.values)

            // Assert
            let executable = bundle.executable.resolvingSymlinksInPath().path()
            #expect(try appSeenByAgent.value("resolution") == "resolved")
            #expect(try appSeenByAgent.value("policy") == "regular")
            #expect(
                agentSeenByApp.values["resolution"] == "unresolved"
                    || (agentSeenByApp.values["executablePath"] == executable
                        && agentSeenByApp.values["policy"] == "prohibited"
                        && agentSeenByApp.values["bundleIdentifier"] == ScratchBundle.identifier))
        }

        /// PN-P2 (W0-7): after an in-place rebuild and re-sign with the Apple Development identity, records
        /// whether launchd's `KeepAlive` restart starts the new executable without re-registration; an
        /// unregister-register pair then always yields an agent of the new build (PN-D2).
        @Test func rebuiltExecutableIsStartedOrRefusedAndReRegistrationRecovers() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()
            let firstBuild = try roles.agent.value("buildID")
            _ = try await bundle.perform("quit", on: .app)
            try bundle.rebuild()
            let secondBuild = try bundle.buildID()

            // Act
            kill(roles.agent.pid, SIGKILL)
            let startedWithoutReRegistration = try await bundle.recordAppears(within: .seconds(20)) {
                $0.kind == .launched && $0.role == .agent && $0.values["buildID"] == secondBuild
            }
            try bundle.openInterface()
            let interface = try await bundle.awaitLaunch(of: .app, excluding: [roles.interface.pid])
            _ = try await bundle.perform("unregister", on: .app, timeout: .seconds(20))
            let earlier = Set(try bundle.records().filter { $0.kind == .launched && $0.role == .agent }.map(\.pid))
            let reRegistration = try await bundle.perform("register", on: .app)
            let recovered = try await bundle.awaitLaunch(of: .agent, excluding: earlier, timeout: .seconds(30))
            try PlatformSuite.recordFacts(
                "W0-7",
                [
                    "firstBuild": firstBuild, "secondBuild": secondBuild,
                    "keepAliveStartedNewBuildWithoutReRegistration": "\(startedWithoutReRegistration)",
                ])

            // Assert
            #expect(firstBuild != secondBuild)
            #expect(try interface.value("buildID") == secondBuild)
            #expect(try reRegistration.value("outcome") == "registered")
            #expect(try recovered.value("buildID") == secondBuild)
            #expect(try recovered.value("ppid") == "1")
        }
    }
}
