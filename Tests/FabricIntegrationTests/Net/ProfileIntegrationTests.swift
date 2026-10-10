import FabricAPI
import FabricCore
import FabricJSON
import FabricNet
import FabricRuntime
import FabricSearch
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
    /// Bob sets a display name; reading it field by field and as a whole profile returns it, a field Bob never set is a
    /// typed `M_NOT_FOUND`, people search for Bob's pasted user ID returns Bob with that name although Alice shares no
    /// room with him, and a user the server does not know is `notFound`, the second time from the coordinator's
    /// negative cache without a request.
    @Test(.reservedServerSlots(1), .timeLimit(.minutes(3)))
    func profileBehavesAgainstTuwunel() async throws {
        try await NetFixture.with(variant: InstanceVariant(suite: "net-profile")) { fixture in
            // Arrange
            let bob = try await fixture.instance.registerUser(prefix: "bob")
            let executor = try EndpointExecutor(instance: fixture.instance)
            _ = try await executor.expect(
                SetProfileField(
                    userId: bob.userID, keyName: "displayname", content: JSONObject(members: [JSONObject.Member(key: "displayname", value: "Bob Builder")])),
                as: bob)
            let nobody = try UserId("@nobody-\(UInt32.random(in: 1...UInt32.max)):\(fixture.instance.serverName)")
            let store = try await LocalSearchStore.make(owner: fixture.alice.userID)
            let server = ServerPeopleDirectory(account: fixture.account, user: fixture.alice.userID, sender: fixture.coordinator)
            let search = PeopleSearch(directory: DirectorySearch(readers: store.readers, damage: IgnoredDamage()), server: server)
            let read = ReadOptions(base: fixture.options())

            // Act
            let field = try await fixture.coordinator.read(GetProfileField(userId: bob.userID, keyName: "displayname"), scope: fixture.scope, options: read)
            let profile = try await fixture.coordinator.read(GetUserProfile(userId: bob.userID), scope: fixture.scope, options: read)
            let missing = await netOutcome { () throws(NetworkFailure) in
                try await fixture.coordinator.read(GetProfileField(userId: bob.userID, keyName: "org.fabric.never_set"), scope: fixture.scope, options: read)
            }
            let people = try await search.people(matching: UserText(bob.userID.rawValue))
            let unknown = await server.profile(of: nobody)
            let requestsAfterFirst = Self.profileRequests(of: "nobody", in: try await fixture.proxy.counters().requests)
            let unknownAgain = await server.profile(of: nobody)
            let requestsAfterSecond = Self.profileRequests(of: "nobody", in: try await fixture.proxy.counters().requests)
            await store.close()

            // Assert
            #expect(field.value[JSONKey("displayname")] == .string("Bob Builder"))
            #expect(profile.value.displayname == "Bob Builder")
            #expect(missing.networkFailure == .rejected(.notFound, status: 404))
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
