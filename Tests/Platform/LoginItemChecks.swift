import FabricTestChannel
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
        @Test(.opensSystemSettingsOrControlCenter, .registersABackgroundItem, .takesFocus) func backgroundItemIsListedAndItsSwitchTurnsOffAndOnAgain() async throws {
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
        /// design handles (PN 1.2.4). While the UI role still runs, its Dock tile and regular process must be seen, so
        /// the driver demonstrably observes this bundle's tile and processes before it reports none. Weaker oracle: the
        /// Dock's own click is not performed, because keeping a tile in the Dock would change the owner's Dock; a Dock
        /// click opens through the same LaunchServices call.
        @Test(.registersABackgroundItem, .takesFocus) func headlessRoleStaysInvisibleAndAFinderOpenReachesTheInterface() async throws {
            // Arrange
            let facts = try FactRecord("PN-M3-invisibility")
            let roles = try await bundle.startBothRoles()
            let withInterface = try facts.note("withInterface", driver.presence(of: bundle.presenceTarget))
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))
            try facts.note("dockSettledAfterQuit", Self.dockSettles(bundle, using: driver, within: .seconds(5)))

            // Act
            let watched = try facts.note("headlessOnly", driver.watchPresence(of: bundle.presenceTarget, for: .seconds(3)))
            let report = try driver.presence(of: bundle.presenceTarget)
            try facts.note("headless", report.processes.first { $0.pid == roles.agent.pid })
            let mark = try bundle.records().count
            try facts.note("finderOpenPid", driver.open(bundle.app.path(percentEncoded: false), mode: .likeFinder))
            let reaction = try await bundle.optionalRecord(within: .seconds(20)) { record in
                (record.kind == .launched && record.role == .app && record.pid != roles.interface.pid)
                    || record.kind == .reopened
            }
            try facts.note("finderOpen", FinderOpen(reaction))
            let later = try bundle.records().dropFirst(mark)
            try facts.note("interfaceLaunches", later.filter { $0.kind == .launched && $0.role == .app }.map(\.pid))
            try facts.finish()

            // Assert
            #expect(withInterface.dockTiles.showsAtLeastOneTile)
            #expect(withInterface.processes.contains { $0.pid == roles.interface.pid && $0.policy == .regular })
            #expect(watched.maxSwitcherEntries == 0)
            #expect(watched.maxWindows == 0)
            #expect(watched.menuBarOwners.isEmpty)
            #expect(watched.maxDockTiles == .observed(count: 0))
            #expect(report.processes.contains { $0.pid == roles.agent.pid })
            #expect(FinderOpen(reaction) != .nothingReached)
        }

        /// Whether the Dock shows no running tile of the bundle within `timeout`, polled every 250 ms: the Dock keeps a
        /// quit application's tile, still marked running, for a moment after the process ended, so the headless-only
        /// samples start once it has gone. A tile the headless role itself causes never goes, and the samples then see
        /// it.
        private static func dockSettles(
            _ bundle: ScratchBundle, using driver: TestDriver, within timeout: Duration
        ) throws(PlatformCheckError) -> Bool {
            let deadline = ContinuousClock.now + timeout
            while ContinuousClock.now < deadline {
                if try driver.presence(of: bundle.presenceTarget).dockTiles == .observed(count: 0) {
                    return true
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
            return false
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
    /// Neither role saw the open within 20 s: the owner's open would be lost, which the design does not handle.
    case nothingReached

    /// The outcome `reaction` shows: a reopen record, a new UI role's launch record, or none (any other record is
    /// no reaction to the open).
    init(_ reaction: ProbeRecord?) {
        self = switch reaction?.kind {
        case .reopened: .reopenedHeadless
        case .launched: .startedInterface
        case nil, .commandResult, .commandRefused, .notificationResponse, .activatorYielded, .activated, .oneShotResult, .signalReceived,
            .glassShellShown, .glassShellChanged, .glassShellLocked:
            .nothingReached
        }
    }
}

/// Reading a Dock observation as a positive control.
extension DockTileObservation {
    /// Whether the Dock was read and showed at least one running tile of the bundle (a stale tile of an earlier copy
    /// at the same path may make it more than one).
    var showsAtLeastOneTile: Bool {
        switch self {
        case .observed(let count): count >= 1
        case .notObservable: false
        }
    }
}
