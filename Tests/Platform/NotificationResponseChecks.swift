import FabricTestChannel
import Foundation
import Testing

extension PlatformChecks {
    /// Which process receives clicks, replies and action buttons, and whether the UI comes to the front (PN-M1, PN-M2,
    /// PN-M4; W0-1 to W0-3), with every gesture performed by `FabricTestDriver` on real banners.
    ///
    /// Both routings are designed (PN 1.8.7), so the receiver is recorded, not asserted; what is asserted is that some
    /// probe process receives every response, that a reply arrives as a text reply carrying the typed text's action,
    /// and that the UI role ends up running in every routing.
    @Suite final class NotificationResponses {
        /// The scratch bundle of this check.
        let bundle: ScratchBundle
        /// The interface driver.
        let driver: TestDriver

        /// Assembles a fresh scratch bundle and connects to the run's driver.
        init() throws {
            bundle = try ScratchBundle.assemble()
            driver = try TestDriver.connect()
        }

        /// Restores any setting the check changed (`ensureNotificationsAuthorized` may switch "Allow notifications"
        /// on), then unregisters and cleans up.
        deinit {
            PlatformSuite.restoreSettings(using: driver)
            bundle.tearDown()
        }

        /// PN-M1 (W0-1, W0-3 warm): with both roles running, a click, a Reply and "Mark as Read" on a notification
        /// posted by each role. Records which process received each response, whether the UI role was frontmost
        /// afterwards, and the most Dock tiles and app-switcher entries of the bundle while any activator ran.
        @Test(.showsSystemNotificationUI, .registersABackgroundItem, .takesFocus) func responsesWithBothRolesRunningReachARole() async throws {
            // Arrange
            let facts = try FactRecord("PN-M1")
            let roles = try await bundle.startBothRoles()
            try facts.note("interfacePid", roles.interface.pid)
            try facts.note("agentPid", roles.agent.pid)
            let trials = NotificationGesture.allCases.flatMap { gesture in
                [ProbeRole.agent, .app].map { TrialPlan(gesture: gesture, poster: $0) }
            }

            // Act
            let observations = try await trials.sequentialMap { plan throws(PlatformCheckError) in
                try facts.append(
                    "observations",
                    await ResponseTrial.run(
                        plan.gesture, postedBy: plan.poster,
                        notification: bundle.notification("pn-m1-\(plan.gesture.rawValue)-\(plan.poster.rawValue)"),
                        interface: roles.interface.pid, bundle: bundle, driver: driver))
            }
            try facts.finish()

            // Assert
            #expect(observations.allSatisfy { $0.receiver == .runningInterface || $0.receiver == .headless })
            #expect(observations.filter { $0.gesture == .reply }.allSatisfy { $0.responseKind == "textReply" })
            #expect(observations.filter { $0.gesture == .markAsRead }.allSatisfy { $0.actionIdentifier == "markRead" })
            #expect(Processes.isAlive(roles.interface.pid))
        }

        /// PN-M2 (W0-2, W0-3 cold): with only the headless role running, a click on its notification. Records whether
        /// the headless role received it (and relayed a fresh UI-role launch) or macOS launched the UI role itself, and
        /// whether that UI role came to the front.
        @Test(.showsSystemNotificationUI, .registersABackgroundItem, .takesFocus) func clickWithOnlyTheHeadlessRoleRunningStartsTheInterface() async throws {
            // Arrange
            let facts = try FactRecord("PN-M2")
            let roles = try await bundle.startBothRoles()
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))

            // Act
            let click = try await facts.note(
                "observation",
                ResponseTrial.run(
                    .click, postedBy: .agent, notification: bundle.notification("pn-m2-click"), interface: nil,
                    bundle: bundle, driver: driver))
            let opened = try await bundle.awaitRecord("a UI role started by the click", timeout: .seconds(20)) {
                $0.kind == .launched && $0.role == .app && $0.pid != roles.interface.pid
            }
            try facts.note("openedInterfacePid", opened.pid)
            try facts.note("openedWithRelaySequence", opened.values["sequence"])
            let front = try facts.note("frontmostAfterLaunch", Self.frontmost(awaiting: opened.pid, bundle, driver))
            try facts.note("interfaceFrontmost", front?.pid == opened.pid ? Frontmost.frontmost : .notFrontmost)
            try facts.finish()

            // Assert
            #expect(click.receiver == .headless || click.receiver == .newInterface)
            #expect(opened.values["policy"] == "regular")
            #expect(Processes.isAlive(roles.agent.pid))
        }

        /// The frontmost application once `pid` is frontmost, or after five seconds of polling every 250 ms: a UI role
        /// launched by the relay activates itself while it finishes launching, a moment after its launch record.
        private static func frontmost(
            awaiting pid: Int32, _ bundle: ScratchBundle, _ driver: TestDriver
        ) throws(PlatformCheckError) -> RunningIdentity? {
            let deadline = ContinuousClock.now + .seconds(5)
            var front = try driver.presence(of: bundle.presenceTarget).frontmost
            while front?.pid != pid, ContinuousClock.now < deadline {
                Thread.sleep(forTimeInterval: 0.25)
                front = try driver.presence(of: bundle.presenceTarget).frontmost
            }
            return front
        }

        /// PN-M4: a Reply typed through the notification's own field is recorded as a text reply both with the UI role
        /// running (as in PN-M1) and with only the headless role running.
        @Test(.showsSystemNotificationUI, .registersABackgroundItem, .takesFocus) func replyIsRecordedInEitherRouting() async throws {
            // Arrange
            let facts = try FactRecord("PN-M4")
            let roles = try await bundle.startBothRoles()

            // Act
            let withInterface = try await facts.note(
                "withInterface",
                ResponseTrial.run(
                    .reply, postedBy: .agent, notification: bundle.notification("pn-m4-both"),
                    interface: roles.interface.pid, bundle: bundle, driver: driver))
            let interfaces = Set(try bundle.records().filter { $0.kind == .launched && $0.role == .app }.map(\.pid))
            _ = try await bundle.perform("quit", on: .app)
            _ = await Processes.awaitExit(of: roles.interface.pid, within: .seconds(10))
            let headlessOnly = try await facts.note(
                "headlessOnly",
                ResponseTrial.run(
                    .reply, postedBy: .agent, notification: bundle.notification("pn-m4-headless"), interface: nil,
                    bundle: bundle, driver: driver))
            try facts.finish()

            // Assert
            #expect(withInterface.responseKind == "textReply")
            #expect(headlessOnly.responseKind == "textReply")
            #expect(withInterface.actionIdentifier == "reply")
            #expect(headlessOnly.receiverPid.map { !interfaces.contains($0) } == true)
        }
    }
}

/// One gesture on a notification of one poster.
struct TrialPlan {
    /// The gesture.
    let gesture: NotificationGesture
    /// The posting role.
    let poster: ProbeRole
}

/// Whether a process was frontmost.
enum Frontmost: String, Encodable {
    /// It was.
    case frontmost
    /// Another application was.
    case notFrontmost
}
