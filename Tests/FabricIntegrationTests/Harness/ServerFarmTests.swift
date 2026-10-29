import FabricCore
import FabricJSON
import Foundation
import Testing

import FabricTestHarness

/// Self-tests of `ServerFarm` and `TestTenant` against tuwunel (ES 1.13.1): one server per configuration however many
/// tenants ask at once, tenants that cost nothing until they register, an operator that no tenant's user displaces,
/// and operator commands confined to the tenant's own users and rooms.
struct ServerFarmTests {
    /// Twenty tenants asking for one configuration at the same moment get one server: the farm launched it once, every
    /// tenant has its own tag, and creating a tenant sent no request, while each registration sent its two UIA steps.
    @Test func twentyConcurrentTenantsOfOneConfigurationLaunchOneServer() async throws {
        // Arrange
        let configuration = ServerConfiguration(serverName: "farm-twenty.test")
        let farm = ServerFarm.shared

        // Act
        let tenants = try await withThrowingTaskGroup(of: TestTenant.self) { group in
            for _ in 0..<20 {
                group.addTask { try await farm.tenant(configuration) }
            }
            return try await group.reduce(into: [TestTenant]()) { $0.append($1) }
        }
        var sentBeforeRegistering: [Int] = []
        var users: [TestAccount] = []
        for tenant in tenants {
            sentBeforeRegistering.append(await tenant.requestsSent)
            users.append(try await tenant.registerUser(prefix: "member"))
        }
        var sentAfterRegistering: [Int] = []
        for tenant in tenants {
            sentAfterRegistering.append(await tenant.requestsSent)
        }
        let launches = await farm.launches(of: configuration)

        // Assert
        #expect(launches == 1)
        #expect(Set(tenants.map(\.serverURL)).count == 1)
        #expect(Set(tenants.map(\.naming.tag)).count == 20)
        #expect(sentBeforeRegistering == Array(repeating: 0, count: 20))
        #expect(sentAfterRegistering == Array(repeating: 2, count: 20))
        #expect(Set(users.map(\.userID)).count == 20)
        #expect(users.allSatisfy { $0.userID.rawValue.hasSuffix(":farm-twenty.test") })
    }

    /// The template's operator is the server's admin, a member of the admin room, while a tenant's user is never the
    /// server's first user and so joins no room by registering.
    @Test func templateOperatorIsTheAdminAndATenantsUserIsNot() async throws {
        // Arrange
        let tenant = try await ServerFarm.shared.tenant()
        let alice = try await tenant.registerUser(prefix: "alice")
        let joinedRooms = RawAdminRequest(method: .get, path: "/_matrix/client/v3/joined_rooms")

        // Act
        let operatorRooms = try await tenant.request(joinedRooms, as: try tenant.operatorAccount())
        let aliceRooms = try await tenant.request(joinedRooms, as: alice)

        // Assert
        #expect(try operatorRooms.document().root.member("joined_rooms").elements().count == 1)
        #expect(try aliceRooms.document().root.member("joined_rooms").elements().isEmpty)
        #expect(try tenant.operatorAccount().userID.rawValue == "@operator:fabric.test")
    }

    /// An operator command naming another tenant's user is refused before anything is sent; one naming the tenant's
    /// own user and claimed room runs, and the server writes the leave it asks for, which is the next thing Bob's sync
    /// delivers (one long poll that the leave itself ends).
    @Test func operatorCommandsActOnlyOnTheTenantsOwnUsersAndRooms() async throws {
        // Arrange
        let owner = try await ServerFarm.shared.tenant()
        let other = try await ServerFarm.shared.tenant()
        let bob = try await owner.registerUser(prefix: "bob")
        let created = try await owner.request(
            RawAdminRequest(method: .post, path: "/_matrix/client/v3/createRoom", body: ["name": .string(owner.name("room"))]), as: bob)
        let room = try RoomId(try created.document().root.decode(String.self, at: "room_id"))
        await owner.claim(room)
        let since = try await owner.request(RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["timeout": "0"]), as: bob)
            .document().root.decode(String.self, at: "next_batch")
        let command = OperatorCommand.forceLeaveRoom(user: bob.userID, room: room)

        // Act
        let refusal = await #expect(throws: HarnessFailure.self) { try await other.operatorCommand(command) }
        let otherSent = await other.requestsSent
        try await owner.operatorCommand(command)
        let next = try await owner.request(
            RawAdminRequest(method: .get, path: "/_matrix/client/v3/sync", query: ["since": since, "timeout": "60000"]), as: bob)

        // Assert
        #expect(refusal == .outsideTenant(identifier: bob.userID.rawValue))
        #expect(otherSent == 0)
        #expect(try next.document().root.member("rooms").member("leave").members().map(\.key) == [JSONKey(room.rawValue)])
    }
}
