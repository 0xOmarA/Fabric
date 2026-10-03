import Foundation
import Testing

extension PlatformChecks {
    /// What System Settings shows for the headless role and what the user's switch does, and whether the headless role
    /// stays invisible (PN-M3; W0-4, W0-8), read and toggled by `FabricTestDriver`.
    @Suite final class LoginItems {
        /// The scratch bundle of this check.
        let bundle: ScratchBundle
        /// The interface driver.
        let driver: TestDriver

        /// Assembles a fresh scratch bundle and connects to the run's driver.
        init() throws {
            bundle = try ScratchBundle.assemble()
            driver = try TestDriver.connect()
        }

        /// Restores the Login Items switch if the check left it changed, while the job and so its row still exist, then
        /// unregisters and cleans up.
        deinit {
            PlatformSuite.restoreSettings(using: driver)
            bundle.tearDown()
        }

        /// PN-M3 (W0-4): the registered job appears under "Allow in the Background" and its switch turns off and on
        /// again; records the name and icon the row shows, the status `SMAppService` reports while it is switched off
        /// (designed: `requiresApproval`, rendered `needsApproval`; another code maps to the same state), whether
        /// launchd stopped the headless role meanwhile, and whether switching it on again started it. Only the switch's
        /// states and the status after switching on are asserted; the job's reaction is recorded.
        @Test func backgroundItemIsListedAndItsSwitchTurnsOffAndOnAgain() async throws {
            // Arrange
            let facts = try FactRecord("PN-M3-login-items")
            let roles = try await bundle.startBothRoles()
            let names = [bundle.identity.displayName, bundle.identity.bundleName]

            // Act
            let shown = try facts.note("shown", driver.readLoginItem(names: names))
            let switchedOff = try driver.setLoginItem(names: [shown.matchedName], to: .off)
            try await facts.note("statusWhenOff", bundle.perform("registrationStatus", on: .app).value("status"))
            let stoppedWhenOff = await Processes.awaitExit(of: roles.agent.pid, within: .seconds(10))
            try facts.note("agentWhenOff", stoppedWhenOff ? AgentReaction.stopped : .stillRunning)
            let switchedOn = try driver.setLoginItem(names: [shown.matchedName], to: .on)
            let statusWhenOn = try await facts.note("statusWhenOn", bundle.perform("registrationStatus", on: .app).value("status"))
            let restarted = try await bundle.recordAppears(within: .seconds(20)) {
                $0.kind == .launched && $0.role == .agent && $0.pid != roles.agent.pid
            }
            try facts.note(
                "agentAfterOn",
                restarted ? AgentReaction.restarted : (Processes.isAlive(roles.agent.pid) ? .stillRunning : .stopped))
            try facts.finish()

            // Assert
            #expect(shown.state == .on)
            #expect(switchedOff.state == .off)
            #expect(switchedOn.state == .on)
            #expect(statusWhenOn == "enabled")
        }

        /// PN-M3 (W0-8): with only the headless role running, the bundle has no Dock tile, no switcher entry, no window
        /// and never owns the menu bar; opening the bundle as Finder and the Dock do (LaunchServices without a
        /// new-instance request) either starts a UI-role process or hands the headless role a reopen, both of which the
        /// design handles (PN 1.2.4). Weaker oracle: the Dock's own click is not performed, because keeping a tile in
        /// the Dock would change the owner's Dock; a Dock click opens through the same LaunchServices call.
        @Test func headlessRoleStaysInvisibleAndAFinderOpenReachesTheInterface() async throws {
            // Arrange
            let facts = try FactRecord("PN-M3-invisibility")
            let roles = try await bundle.startBothRoles()
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))

            // Act
            let watched = try facts.note("headlessOnly", driver.watchPresence(of: bundle.presenceTarget, for: .seconds(3)))
            let report = try driver.presence(of: bundle.presenceTarget)
            try facts.note("headless", report.processes.first { $0.pid == roles.agent.pid })
            let mark = try bundle.records().count
            try facts.note("finderOpenPid", driver.open(bundle.app.path(percentEncoded: false), mode: .likeFinder))
            let reaction = try await bundle.awaitRecord("the reaction to a Finder open", timeout: .seconds(20)) { record in
                (record.kind == .launched && record.role == .app) || record.kind == .reopened
            }
            try facts.note("finderOpen", reaction.kind == .reopened ? FinderOpen.reopenedHeadless : .startedInterface)
            let later = try bundle.records().dropFirst(mark)
            try facts.note("interfaceLaunches", later.filter { $0.kind == .launched && $0.role == .app }.map(\.pid))
            try facts.finish()

            // Assert
            #expect(watched.maxSwitcherEntries == 0)
            #expect(watched.maxWindows == 0)
            #expect(watched.menuBarOwners.isEmpty)
            #expect(watched.maxDockTiles == .observed(count: 0))
            #expect(report.processes.contains { $0.pid == roles.agent.pid })
            #expect(reaction.kind == .reopened || reaction.role == .app)
        }
    }
}

/// What a process did while a setting changed.
enum AgentReaction: String, Encodable {
    /// It ended.
    case stopped
    /// It kept running.
    case stillRunning
    /// A new headless process started.
    case restarted
}

/// How LaunchServices answered a Finder-style open while only the headless role ran.
enum FinderOpen: String, Encodable {
    /// A UI-role process started.
    case startedInterface
    /// The headless role received a reopen or open request.
    case reopenedHeadless
}
