import FabricAppRole
import FabricCore
import FabricJSON
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// The account's "Show when I'm online" setting follows the server once, however many surfaces ask for it (the rail's
/// own avatar and the profile menu from launch, Settings' account panes when they open), through the app as it ships
/// against tuwunel. The app's listener answers every presence read `offline` (as a server that has not seen the account
/// online yet), so no judgement of the server ends the reads early: a second follower would read the account's own
/// presence again when it starts and again once it sees the session's sync live.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct PresenceFollowCapabilityTests {
    /// Alice signs in and the app settles; opening Account Information then adds no read of her own presence beyond the
    /// ones the account's one follower made, as the listener's record of every request shows.
    @Test func openingSettingsStartsNoSecondPresenceFollower() async throws {
        try await CapabilityScenario.run { scenario in
            // Arrange
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let app = try await scenario.launchApp()
            _ = try await app.listener.addRule(
                ProxyMatch(method: .get, path: "^/_matrix/client/v3/presence/"),
                .replace(ReplacementResponse(status: 200, body: .json(["presence": "offline"])), forward: .never))
            let session = try await app.signIn(alice)
            _ = session.settings.presence
            try await app.settle("the app at rest") { true }
            let before = try await Self.presenceReads(app.listener)

            // Act
            _ = try await app.openAccountInformation()
            try await app.settle("Account Information at rest") { true }
            let after = try await Self.presenceReads(app.listener)

            // Assert
            #expect(before > 0)
            #expect(after == before, "opening Settings read the account's own presence \(after - before) more times")
        }
    }

    /// The presence reads the listener passed on so far.
    static func presenceReads(_ listener: FaultProxy) async throws -> Int {
        try await listener.log().filter { $0.method == "GET" && $0.path.hasPrefix("/_matrix/client/v3/presence/") }.count
    }
}
