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

        /// Unregisters and cleans up whatever the check left behind; `SettingsGuard` restores the "Allow notifications"
        /// switch `startBothRoles` may have turned on.
        deinit {
            bundle.tearDown()
        }

        /// PN-P1: registered from the UI role, launchd starts the main executable with the agent argument (ppid
        /// 1, activation policy `.prohibited`, the main bundle identifier), restarts it after `SIGKILL` and after a
        /// clean exit (F-PN4, re-measured), and the UI role's `unregister()` stops it.
        @Test func registeredHeadlessRoleLaunchesRestartsAndUnregisters() async throws {
            // Arrange
            let facts = try FactRecord("PN-P1")
            let roles = try await bundle.startBothRoles()
            try facts.note("agentPpid", roles.agent.values["ppid"])
            try facts.note("agentPolicy", roles.agent.values["policy"])

            // Act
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
        /// loop (PN 1.2.4). The call may never answer, because removing the job ends the calling process before the
        /// completion handler runs; that is the first branch, so the answer is waited for 20 s and its absence
        /// recorded. A ping answered by the same agent first proves the command channel reaches it, so a missing
        /// answer cannot hide a command that never arrived. Without an answer the agent must have ended and the job
        /// must read `notRegistered`: an `unregister()` that neither answers nor does anything fails the check. The
        /// branch is recorded.
        @Test func headlessRoleOwnUnregisterRemovesTheJobOrLeavesItIdle() async throws {
            // Arrange
            let facts = try FactRecord("W0-9")
            let roles = try await bundle.startBothRoles()
            let ping = try await bundle.perform("ping", on: .agent)

            // Act
            let token = bundle.send("unregister", to: .agent)
            let own = try await bundle.optionalRecord(within: .seconds(20)) {
                $0.token == token && $0.kind == .commandResult
            }
            try facts.note("ownUnregisterOutcome", own?.values["outcome"] ?? OwnUnregister.noAnswer.rawValue)
            let agentEnded = try await facts.note(
                "agentEndedAfterOwnUnregister", Processes.awaitExit(of: roles.agent.pid, within: .seconds(5)))
            let relaunched = try await facts.note(
                "restartedByKeepAlive",
                bundle.recordAppears(within: .seconds(15)) {
                    $0.kind == .launched && $0.role == .agent && $0.pid != roles.agent.pid
                })
            let stillRunning = try facts.note("agentStillRunning", Processes.isAlive(roles.agent.pid))
            let status = try await bundle.perform("registrationStatus", on: .app)
            try facts.note("statusAfter", status.values["status"])
            try facts.finish()

            // Assert
            #expect(ping.pid == roles.agent.pid)
            #expect(own != nil || agentEnded)
            #expect(own != nil || status.values["status"] == "notRegistered")
            #expect(own.map { ["unregistered", "failed"].contains($0.values["outcome"] ?? "") } ?? true)
            #expect(!relaunched)
            #expect(try status.value("status") == "notRegistered" || stillRunning)
        }

        /// W0-12 (backbone F24): whether `NSRunningApplication(processIdentifier:)` resolves the launchd-spawned
        /// headless role with this bundle's executable and policy `.prohibited`; the UI role is resolved with
        /// policy `.regular` in either branch (PN 0.3). The branch is recorded.
        @Test func runningApplicationResolvesTheHeadlessPid() async throws {
            // Arrange
            let facts = try FactRecord("W0-12")
            let roles = try await bundle.startBothRoles()

            // Act
            let agentSeenByApp = try await bundle.perform("resolveApplication", on: .app, argument: String(roles.agent.pid))
            try facts.note("agentSeenByApp", agentSeenByApp.values)
            let appSeenByAgent = try await bundle.perform(
                "resolveApplication", on: .agent, argument: String(roles.interface.pid))
            try facts.note("appSeenByAgent", appSeenByAgent.values)
            try facts.finish()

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
            let facts = try FactRecord("W0-7")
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
            #expect(try interface.value("buildID") == secondBuild)
            #expect(try reRegistration.value("outcome") == "registered")
            #expect(try recovered.value("buildID") == secondBuild)
            #expect(try recovered.value("ppid") == "1")
        }
    }
}

/// The recorded outcome of the headless role's own `unregister()` when its completion handler never ran.
enum OwnUnregister: String {
    /// No answer within 20 s, which passes only when `agentEndedAfterOwnUnregister` holds and the job reads
    /// `notRegistered`, so removing the job ended the caller.
    case noAnswer
}
