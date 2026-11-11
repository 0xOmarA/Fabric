import Foundation
import Testing

extension PlatformChecks {
    /// One delivered-notification list for both roles of the one bundle identifier (PN-P6, W0-6), once through the
    /// direct calls of the wave-0 checks and once through FabricPlatform's `UserNotificationPresenter` (W10.1), which
    /// must reproduce what the direct calls recorded.
    @Suite struct DeliveredList {
        /// PN-P6: a notification posted by either role is listed and removable by the other (W0-6 a, which must
        /// hold, PN 0.3); whether the rebuilt bundle lists the previous build's notification is recorded (W0-6 b,
        /// either branch is designed, PN 1.8.5).
        @Test(.showsSystemNotificationUI, .registersABackgroundItem, arguments: ProbeBackend.allCases)
        func deliveredListIsSharedByBothRolesAndSurvivesRebuild(backend: ProbeBackend) async throws {
            // Arrange
            let bundle = try ScratchBundle.assemble(backend: backend)
            defer { bundle.tearDown() }
            let facts = try FactRecord(backend.factName("W0-6"))
            let roles = try await bundle.startBothRoles()
            let fromAgent = bundle.notification("pn-p6-agent")
            let fromApp = bundle.notification("pn-p6-app")
            let survivor = bundle.notification("pn-p6-survivor")

            // Act
            let agentPost = try await bundle.perform("post", on: .agent, argument: fromAgent)
            let appPost = try await bundle.perform("post", on: .app, argument: fromApp)
            let both: Set = [fromAgent, fromApp]
            let listedByApp = try await Self.delivered(bundle, by: .app) { $0.isSuperset(of: both) }
            let listedByAgent = try await Self.delivered(bundle, by: .agent) { $0.isSuperset(of: both) }
            _ = try await bundle.perform("remove", on: .app, argument: fromAgent)
            _ = try await bundle.perform("remove", on: .agent, argument: fromApp)
            let afterRemoval = try await Self.delivered(bundle, by: .app) { $0.isDisjoint(with: both) }
            let sharedAndRemovable = listedByApp.isSuperset(of: [fromAgent, fromApp])
                && listedByAgent.isSuperset(of: [fromAgent, fromApp]) && afterRemoval.isDisjoint(with: [fromAgent, fromApp])
            try facts.note("sharedAndRemovable", sharedAndRemovable)
            _ = try await bundle.perform("post", on: .agent, argument: survivor)
            _ = try await bundle.rebuildAndRestart(after: roles)
            let afterRebuild = try await Self.delivered(bundle, by: .app) { $0.contains(survivor) }
            try facts.note("survivesRebuild", afterRebuild.contains(survivor))
            _ = try await bundle.perform("remove", on: .app, argument: survivor)
            try facts.finish()

            // Assert
            #expect(try roles.agent.value("backend") == backend.rawValue)
            #expect(try roles.interface.value("backend") == backend.rawValue)
            #expect(try agentPost.value("outcome") == "posted")
            #expect(try appPost.value("outcome") == "posted")
            #expect(listedByApp.isSuperset(of: [fromAgent, fromApp]))
            #expect(listedByAgent.isSuperset(of: [fromAgent, fromApp]))
            #expect(afterRemoval.isDisjoint(with: [fromAgent, fromApp]))
        }

        /// The delivered identifiers as listed by `role`, listed again every 250 ms for up to five seconds until
        /// `settled` holds: `add`'s completion handler can run before the delivered list shows the notification, and a
        /// removal reaches it a moment later too. The last listing is returned either way, so a list that never settles
        /// fails the assertions.
        private static func delivered(
            _ bundle: ScratchBundle, by role: ProbeRole, until settled: (Set<String>) -> Bool
        ) async throws(PlatformCheckError) -> Set<String> {
            let deadline = ContinuousClock.now + .seconds(5)
            while true {
                let listing = try await bundle.perform("listDelivered", on: role)
                let delivered = Set(try listing.value("delivered").split(separator: ",").map(String.init))
                guard !settled(delivered), ContinuousClock.now < deadline else {
                    return delivered
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
    }
}
