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

        /// Restores the Login Items switch if the check left it changed, then unregisters and cleans up.
        deinit {
            _ = try? driver.restoreAll()
            bundle.tearDown()
        }

        /// PN-M3 (W0-4): the registered job appears under "Allow in the Background"; records the name and icon it shows
        /// and the status `SMAppService` reports while it is switched off (designed: `requiresApproval`, rendered
        /// `needsApproval`; another code maps to the same state), whether launchd stopped the headless role meanwhile,
        /// and whether switching it on again starts it.
        @Test func backgroundItemShowsTheAppAndItsSwitchReachesTheJob() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()
            let names = [bundle.identity.displayName, bundle.identity.bundleName]

            // Act
            let shown = try driver.readLoginItem(names: names)
            let switchedOff = try driver.setLoginItem(names: [shown.matchedName], to: .off)
            let statusWhenOff = try await bundle.perform("registrationStatus", on: .app).value("status")
            let stoppedWhenOff = await Processes.awaitExit(of: roles.agent.pid, within: .seconds(10))
            let switchedOn = try driver.setLoginItem(names: [shown.matchedName], to: .on)
            let statusWhenOn = try await bundle.perform("registrationStatus", on: .app).value("status")
            let restarted = try await bundle.recordAppears(within: .seconds(20)) {
                $0.kind == .launched && $0.role == .agent && $0.pid != roles.agent.pid
            }
            let facts = LoginItemFacts(
                shown: shown, statusWhenOff: statusWhenOff,
                agentWhenOff: stoppedWhenOff ? .stopped : .stillRunning, statusWhenOn: statusWhenOn,
                agentAfterOn: restarted ? .restarted : (Processes.isAlive(roles.agent.pid) ? .stillRunning : .stopped))
            try PlatformSuite.recordFacts("PN-M3-login-items", facts)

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
            let roles = try await bundle.startBothRoles()
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))

            // Act
            let watched = try driver.watchPresence(of: bundle.presenceTarget, for: .seconds(3))
            let report = try driver.presence(of: bundle.presenceTarget)
            let mark = try bundle.records().count
            let openedPid = try driver.open(bundle.app.path(percentEncoded: false), mode: .likeFinder)
            let reaction = try await bundle.awaitRecord("the reaction to a Finder open", timeout: .seconds(20)) { record in
                (record.kind == .launched && record.role == .app) || record.kind == .reopened
            }
            let later = try bundle.records().dropFirst(mark)
            let facts = InvisibilityFacts(
                headlessOnly: watched, headless: report.processes.first { $0.pid == roles.agent.pid },
                finderOpenPid: openedPid,
                finderOpen: reaction.kind == .reopened ? .reopenedHeadless : .startedInterface,
                interfaceLaunches: later.filter { $0.kind == .launched && $0.role == .app }.map(\.pid))
            try PlatformSuite.recordFacts("PN-M3-invisibility", facts)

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

/// PN-M3's Login Items facts (W0-4).
struct LoginItemFacts: Encodable {
    /// The row as System Settings shows it.
    let shown: LoginItemObservation
    /// `SMAppService.status` while switched off.
    let statusWhenOff: String
    /// The headless role while switched off.
    let agentWhenOff: AgentReaction
    /// `SMAppService.status` after switching on.
    let statusWhenOn: String
    /// The headless role after switching on.
    let agentAfterOn: AgentReaction
}

/// How LaunchServices answered a Finder-style open while only the headless role ran.
enum FinderOpen: String, Encodable {
    /// A UI-role process started.
    case startedInterface
    /// The headless role received a reopen or open request.
    case reopenedHeadless
}

/// PN-M3's invisibility facts (W0-8).
struct InvisibilityFacts: Encodable {
    /// Presence maxima over three seconds with only the headless role running.
    let headlessOnly: PresenceSummary
    /// The headless process as the driver saw it.
    let headless: ProcessPresence?
    /// The pid LaunchServices reported for the open.
    let finderOpenPid: Int32
    /// What the open did.
    let finderOpen: FinderOpen
    /// UI-role processes started after the open.
    let interfaceLaunches: [Int32]
}
