import AppKit
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSearch
import FabricTestHarness
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Exercise the window's on-device search with a known result beyond the initial sync.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct MessageSearchCapabilityTests {
    @Test(arguments: HomeserverKind.allCases, [false, true])
    func searchAfterReadingOlderHistory(on server: HomeserverKind, ignoreBob: Bool) async throws {
        try await CapabilityScenario.run(on: server) { scenario in
            let bob = try await scenario.server.counterpart(prefix: "bob")
            let carol = try await scenario.server.counterpart(prefix: "carol")
            let alice = try await scenario.server.registerUser(prefix: "alice")
            try await bob.setDisplayName("Robert Ross")
            let room = try await carol.createRoom(named: "Harbour", members: [alice, bob.account])
            let bobs = try await bob.sendText("Bob: the ferry leaves at nine", to: room)
            let old = try await carol.sendText("Carol: the ferry is late today", to: room)
            for number in 1...24 {
                _ = try await carol.sendText("Note \(number)", to: room)
            }
            let recent = try await carol.sendText("Carol: the ferry is back on time", to: room)
            if ignoreBob { try await Self.ignore([bob.user], as: alice, on: scenario) }

            let app = try await scenario.launchApp()
            _ = try await app.signIn(alice)
            try await app.open(room)
            try await app.settle("older history in the conversation", untilAsync: { try app.shownItem(old) != nil })
            try await app.searchMessages(for: "ferry")
            let listed = try app.searchResults()
            let expected = ignoreBob ? [old, recent] : [bobs, old, recent]
            #expect(Set(listed.map(\.record.event)) == Set(expected))
            #expect(listed.count == expected.count)
            #expect(listed.allSatisfy { $0.record.room == room })
            if !ignoreBob {
                #expect(listed.first(where: { $0.record.event == bobs })?.senderName == "Robert Ross")
            }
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
