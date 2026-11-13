import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Search older messages on the server while Alice ignores Bob (DC 9.9, `ignore_users.md`): the results card lists
/// what the server found less Bob's messages, and counts exactly what it lists, whatever the server does with an ignored
/// sender (tuwunel's `/search` returns his messages, Synapse's leaves them out).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct BlockedSearchCapabilityTests {
    /// Messages Carol sends after the old ones, so the old ones lie before the history the app stores.
    static let fillers = 24

    /// Bob and Carol each wrote an old message with "ferry" in Harbour; Alice blocked Bob on another device before she
    /// signed in, and Carol wrote a new one the app holds. The card lists Carol's two messages (the new one from the app's
    /// index, the old one from the server's page) and not Bob's, its count is the rows it shows, and the server's own answer
    /// is read too: on a server that returns Bob's message the app is what leaves it out.
    @Test(arguments: HomeserverKind.allCases) func serverResultsLeaveOutABlockedPersonsMessages(on server: HomeserverKind) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            // Arrange
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            let room = try await carol.createRoom(named: "Harbour", members: [alice, bob.account])
            let bobs = try await bob.sendText("Bob: the ferry leaves at nine", to: room)
            let carols = try await carol.sendText("Carol: the ferry is late today", to: room)
            for number in 1...Self.fillers {
                _ = try await carol.sendText("Note \(number)", to: room)
            }
            let carolsNew = try await carol.sendText("Carol: the ferry is back on time", to: room)
            try await Self.ignore([bob.user], as: alice, on: scenario)
            let app = try await scenario.launchApp()
            let session = try await app.signIn(alice)
            try await app.settle("the room in the list, never opened") { session.listModel.content.items.contains { $0.id == room } }
            let atServer = try await scenario.server.searchMessages(for: "ferry", as: alice)

            // Act
            try await app.searchMessages(for: "ferry")
            let window = try app.window
            await app.act { window.search?.results.serverButton.performClick(nil) }
            try await app.settle("the server's page in the results") {
                (try? app.searchResults().contains { $0.event == carols }) == true
            }
            try await app.settle("the app at rest") { true }
            let listed = try app.searchResults()
            let counted = window.search?.results.content?.counts[.all]

            // Assert
            #expect(atServer.contains(carols))
            #expect(listed.map(\.event) == [carolsNew, carols])
            #expect(counted == listed.count)
            print("server search on \(server): the server returned Bob's message: \(atServer.contains(bobs))")
        }
    }

    /// Writes Alice's `m.ignored_user_list` with `users`, straight at the server, as another device of hers does.
    static func ignore(_ users: [UserId], as account: TestAccount, on scenario: CapabilityScenario) async throws {
        let user = account.userID.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? account.userID.rawValue
        let path = "/_matrix/client/v3/user/\(user)/account_data/m.ignored_user_list"
        let members = users.map { JSONObject.Member(key: JSONKey($0.rawValue), value: [:]) }
        _ = try await scenario.server.tenant.request(
            RawAdminRequest(method: .put, path: path, body: ["ignored_users": .object(JSONObject(members: members))]), as: account
        ).requiring(status: 200..<300, path: path)
    }
}
