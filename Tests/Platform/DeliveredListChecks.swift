import Foundation
import Testing

extension PlatformChecks {
    /// One delivered-notification list for both roles of the one bundle identifier (PN-P6, W0-6).
    @Suite final class DeliveredList {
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

        /// PN-P6: a notification posted by either role is listed and removable by the other (W0-6 a, which must
        /// hold, PN 0.3); whether the rebuilt bundle lists the previous build's notification is recorded (W0-6 b,
        /// either branch is designed, PN 1.8.5).
        @Test func deliveredListIsSharedByBothRolesAndSurvivesRebuild() async throws {
            // Arrange
            let roles = try await bundle.startBothRoles()

            // Act
            let agentPost = try await bundle.perform("post", on: .agent, argument: "pn-p6-agent")
            let appPost = try await bundle.perform("post", on: .app, argument: "pn-p6-app")
            let listedByApp = try await Self.delivered(bundle, by: .app)
            let listedByAgent = try await Self.delivered(bundle, by: .agent)
            _ = try await bundle.perform("remove", on: .app, argument: "pn-p6-agent")
            _ = try await bundle.perform("remove", on: .agent, argument: "pn-p6-app")
            let afterRemoval = try await Self.delivered(bundle, by: .app)
            _ = try await bundle.perform("post", on: .agent, argument: "pn-p6-survivor")
            _ = try await bundle.rebuildAndRestart(after: roles)
            let afterRebuild = try await Self.delivered(bundle, by: .app)
            _ = try await bundle.perform("remove", on: .app, argument: "pn-p6-survivor")
            try PlatformSuite.recordFacts(
                "W0-6", ["sharedAndRemovable": "true", "survivesRebuild": "\(afterRebuild.contains("pn-p6-survivor"))"])

            // Assert
            #expect(try agentPost.value("outcome") == "posted")
            #expect(try appPost.value("outcome") == "posted")
            #expect(listedByApp.isSuperset(of: ["pn-p6-agent", "pn-p6-app"]))
            #expect(listedByAgent.isSuperset(of: ["pn-p6-agent", "pn-p6-app"]))
            #expect(afterRemoval.isDisjoint(with: ["pn-p6-agent", "pn-p6-app"]))
        }

        /// The delivered identifiers as listed by `role`.
        private static func delivered(_ bundle: ScratchBundle, by role: ProbeRole) async throws -> Set<String> {
            let listing = try await bundle.perform("listDelivered", on: role)
            return Set(try listing.value("delivered").split(separator: ",").map(String.init))
        }
    }
}
