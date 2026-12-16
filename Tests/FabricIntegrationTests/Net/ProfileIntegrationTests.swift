import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricSearch
import FabricStore
import FabricTestHarness
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// `profile.yaml` against tuwunel through the real coordinator, and DC 14.6's people search over the account runtime's
/// production server side (`ServerPeopleDirectory`): a pasted user ID always yields that user, even one who shares no
/// room with the account (SEARCH-06).
@Suite(.scratchDirectory)
struct ProfileIntegrationTests {
    /// People search for Bob's pasted user ID returns Bob with his profile's display name although Alice shares no
    /// room with him, and a user the server does not know is `notFound`, the second time from the coordinator's
    /// negative cache without a request.
    @Test
    func profileBehavesAgainstTuwunel() async throws {
        try await NetFixture.with { fixture in
            let bob = try await fixture.server.registerUser(prefix: "bob")
            let executor = try EndpointExecutor(server: fixture.server)
            _ = try await executor.expect(
                SetProfileField(
                    userId: bob.userID, keyName: "displayname", content: JSONObject(members: [JSONObject.Member(key: "displayname", value: "Bob Builder")])),
                as: bob)
            let nobody = try UserId("@nobody-\(UInt32.random(in: 1...UInt32.max)):\(fixture.server.serverName)")
            let store = try await HistoryParts.make(net: fixture)
            let server = ServerPeopleDirectory(account: fixture.account, user: fixture.alice.userID, sender: fixture.coordinator)
            let search = PeopleSearch(directory: DirectorySearch(readers: store.readers, damage: IgnoredDamage()), server: server)
            let read = ReadOptions(base: fixture.options())

            let profile = try await fixture.coordinator.read(GetUserProfile(userId: bob.userID), scope: fixture.scope, options: read)
            let people = try await search.people(matching: UserText(bob.userID.rawValue))
            let unknown = await server.profile(of: nobody)
            let requestsAfterFirst = Self.profileRequests(of: "nobody", in: try await fixture.proxy.counters().requests)
            let unknownAgain = await server.profile(of: nobody)
            let requestsAfterSecond = Self.profileRequests(of: "nobody", in: try await fixture.proxy.counters().requests)
            await store.writer.release()

            #expect(profile.value.displayname == "Bob Builder")
            #expect(people.people == [PersonResult(user: bob.userID, displayName: UserText("Bob Builder"), source: .profile)])
            #expect(people.serverFailure == nil)
            #expect(unknown == .notFound)
            #expect(unknownAgain == .notFound)
            #expect(requestsAfterFirst == 1)
            #expect(requestsAfterSecond == 1)
        }
    }

    /// The number of profile reads of users whose ID contains `name` the proxy forwarded.
    private static func profileRequests(of name: String, in requests: [String: Int]) -> Int {
        requests.filter { $0.key.hasPrefix("GET /_matrix/client/v3/profile/") && $0.key.contains(name) }.values.reduce(0, +)
    }
}
