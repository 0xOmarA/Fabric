import FabricCore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// Token refresh through the app as it ships, on each server. Fabric asks for a refresh token when it signs in with a
/// password; Synapse then issues access tokens that live five minutes, so on a Synapse the refresh is what keeps the
/// account signed in from the sixth minute on.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct TokenRefreshCapabilityTests {
    /// Alice is signed in when her access token expires (the app's listener answers it 401 `M_UNKNOWN_TOKEN` with
    /// `soft_logout`, as a server answers a token past its lifetime): the app refreshes at the server's own `/refresh`,
    /// and the message she sends afterwards reaches the server and Bob's nio under a new token, with no sign-in asked.
    @Test(arguments: HomeserverKind.allCases) func expiredAccessTokenIsRefreshedAndTheSendGoesThrough(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await bob.createRoom(named: "Plans", members: [alice])
            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            let mark = try await app.listener.logMark()
            let before = try await app.listener.log().compactMap(\.accessToken).last { $0 != alice.accessToken }
            let expired = try #require(before)

            // Act
            try await app.listener.expireAccessToken(expired, logout: .soft)
            try await app.send("After the refresh")
            try await app.settle("the message placed in Alice's timeline") {
                (try? app.shownMessages().contains { $0.sender == alice.userID && $0.text == "After the refresh" }) == true
            }

            // Assert
            let entries = try await app.listener.finishedLog(since: mark) { $0.path != "/_matrix/client/v3/sync" }
            let refreshes = entries.filter { $0.path == "/_matrix/client/v3/refresh" }
            let sends = entries.filter { $0.method == "PUT" && $0.path.contains("/send/m.room.message/") && $0.status == 200 }
            let atServer = try await scenario.server.history(of: room, as: bob.account)
                .filter { $0.sender == alice.userID && $0.type == "m.room.message" }
            let atNio = try await bob.messages(in: room).filter { $0.sender == alice.userID }
            #expect(refreshes.map(\.status) == [200])
            #expect(sends.count == 1)
            #expect(sends.allSatisfy { $0.accessToken != nil && $0.accessToken != expired })
            #expect(atServer.map(\.body) == ["After the refresh"])
            #expect(atNio.map(\.body) == ["After the refresh"])
        }
    }
}
