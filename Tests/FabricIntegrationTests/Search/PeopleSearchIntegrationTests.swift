import FabricAccount
import FabricCore
import FabricJSON
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestHarness
import FabricTestScratchTesting
import Foundation
import Testing

/// DC 14.6's people search as the window runs it (SEARCH-06): `AccountSearches` over the production app runtime's
/// readers and request coordinator, against tuwunel through the fault proxy, with the runtime's damage sink. The
/// local people come from the runtime's own sync and `searchIndex` job; the oracle of the directory side is tuwunel's
/// own user directory.
@Suite(.serialized, .scratchDirectory)
struct PeopleSearchIntegrationTests {
    /// Bob shares a room with Alice and Carol shares none, but is in a public room, so only the server's user directory
    /// knows her. Once the runtime's sync put Bob in the local people directory, a query matching both display names
    /// lists Bob first as found locally and in the directory, then Carol as found in the directory alone, without a
    /// server failure, after exactly one `POST /user_directory/search` the server answered. The directory is the shared
    /// server's, so both display names start with the tenant's own name for "Pat" and the query asks for it: no other
    /// test's user can match.
    @Test(.engineGate(.shared), .timeLimit(.minutes(3)))
    func localMemberAndDirectoryOnlyUserAreMergedAndLabelled() async throws {
        try await RuntimeScenario.with { scenario in
            // Arrange
            let device = try await scenario.signIn("alice")
            let bob = try await scenario.server.registerUser(prefix: "bob")
            let carol = try await scenario.server.registerUser(prefix: "carol")
            let pat = scenario.server.name("pat")
            try await Self.setDisplayName("\(pat) Lindqvist", of: bob, on: scenario.server)
            try await Self.setDisplayName("\(pat) Okafor", of: carol, on: scenario.server)
            let team = try await Self.createRoom(
                ["name": "Team", "preset": "private_chat", "invite": .array([.string(bob.userID.rawValue)])], as: device.user, on: scenario.server)
            _ = try await scenario.server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/join/\(team.rawValue)", body: [:]), as: bob)
                .requiring(status: 200..<300, path: "join")
            _ = try await Self.createRoom(["name": "Lobby", "preset": "public_chat"], as: carol, on: scenario.server)
            let runtime = try scenario.processRuntime()
            let running = Task { await runtime.run() }
            let owner = try await scenario.owner(of: device, in: runtime)
            let key = device.account.key
            let searches = AccountSearches(
                account: key, user: device.user.userID, readers: owner.readers, sender: scenario.environment.network.sender,
                damage: AccountSearchDamage(account: key, coordinator: runtime.coordinator))
            try await eventually("Bob is in the local people directory", timeout: .seconds(60), interval: .milliseconds(100)) {
                try await searches.directory.people(matching: UserText("lindqvist"), limit: 5).contains { $0.user == bob.userID }
            }
            let mark = try await scenario.proxy.log().count

            // Act
            let result = try await searches.people.people(matching: UserText(pat))
            let searchesSent = try await scenario.proxy.log().filter { $0.index >= mark && $0.path == Self.directoryPath }
            await runtime.quit(.terminating)
            await running.value

            // Assert
            #expect(
                result.people == [
                    PersonResult(user: bob.userID, displayName: UserText("\(pat) Lindqvist"), source: .localAndDirectory),
                    PersonResult(user: carol.userID, displayName: UserText("\(pat) Okafor"), source: .directory),
                ])
            #expect(result.serverFailure == nil)
            #expect(searchesSent.map(\.method) == ["POST"])
            #expect(searchesSent.map(\.status) == [200])
        }
    }

    /// The path of the user directory search.
    private static let directoryPath = "/_matrix/client/v3/user_directory/search"

    /// Sets `user`'s display name directly at the server.
    private static func setDisplayName(_ name: String, of user: TestAccount, on server: ScenarioServer) async throws {
        _ = try await server.request(
            RawAdminRequest(method: .put, path: "/_matrix/client/v3/profile/\(user.userID.rawValue)/displayname", body: ["displayname": .string(name)]),
            as: user
        ).requiring(status: 200..<300, path: "displayname")
    }

    /// Creates a room with `body` as `user` directly at the server; returns its ID.
    private static func createRoom(_ body: JSONValue, as user: TestAccount, on server: ScenarioServer) async throws -> RoomId {
        let response = try await server.request(RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: body), as: user)
            .requiring(status: 200..<300, path: "createRoom")
        return try RoomId(try response.document().root.decode(String.self, at: "room_id"))
    }
}
