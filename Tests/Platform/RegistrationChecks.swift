import Foundation
import Testing

extension PlatformChecks {
    /// The headless role's own unregistration and how `NSRunningApplication` sees it (W0-9, W0-12; backbone F24);
    /// PN-P1 and PN-P2 run once per backend in `AgentJob`.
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

        /// W0-9: the headless role's own `unregister()` either removes the job (the agent ends and is not
        /// restarted) or is refused and the agent stays idle; in neither branch does `KeepAlive` restart it in a
        /// loop (PN 1.2.4). The call may never answer, because removing the job ends the calling process before the
        /// completion handler runs; that is the first branch, so the answer is waited for 20 s and its absence
        /// recorded. A ping answered by the same agent first proves the command channel reaches it, so a missing
        /// answer cannot hide a command that never arrived. Without an answer the agent must have ended and the job
        /// must read `notRegistered`: an `unregister()` that neither answers nor does anything fails the check. The
        /// branch is recorded.
        @Test(.registersABackgroundItem) func headlessRoleOwnUnregisterRemovesTheJobOrLeavesItIdle() async throws {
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
        @Test(.registersABackgroundItem) func runningApplicationResolvesTheHeadlessPid() async throws {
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
    }
}

/// The recorded outcome of the headless role's own `unregister()` when its completion handler never ran.
enum OwnUnregister: String {
    /// No answer within 20 s, which passes only when `agentEndedAfterOwnUnregister` holds and the job reads
    /// `notRegistered`, so removing the job ended the caller.
    case noAnswer
}
