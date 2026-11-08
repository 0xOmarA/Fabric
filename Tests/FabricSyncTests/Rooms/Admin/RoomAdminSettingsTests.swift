import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The room settings reads and checks of W12.2 and W14.10 over a real store (R003, R041, R059, owner decision 2): a
/// mistyped server ACL reads with the schema's defaults rather than as no ACL, ACL edits are refused below the state
/// level or when they would shut out the own server, addresses read from `m.room.canonical_alias`, and a policy server
/// is in use only while one of its users is in the room.
@Suite(.scratchDirectory)
struct RoomAdminSettingsTests {
    /// Power levels where the account is an admin.
    static let admin = AdminRooms.bothAdmin

    /// The ACL of `room` in the harness.
    static func acl(of room: RoomId, in harness: AdminHarness) async throws -> Knowledge<ServerACLDisplay> {
        try await harness.read { snapshot throws(StoreFailure) in try ServerACLDisplay.read(of: room, in: snapshot) }
    }

    /// What editing `room`'s ACL with `patch` decides.
    static func edit(_ patch: ServerACLPatch, in room: RoomId, _ harness: AdminHarness) async throws -> ServerACLDecision {
        try await harness.read { snapshot throws(StoreFailure) in try ServerACLEditing.edit(patch, in: room, by: AdminHarness.me, in: snapshot) }
    }

    /// An ACL whose `allow_ip_literals` is a string reads as an ACL allowing only good.org, with the flag at its default
    /// (true), not as no ACL that allows every server; one whose `deny` is a number reads with an empty deny list.
    @Test func mistypedServerACLReadsWithItsDefaults() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await AdminRooms.join(
            harness, AdminHarness.room,
            extra: [try AdminRooms.state("m.room.server_acl", #"{"allow":["good.org"],"allow_ip_literals":"false"}"#, in: AdminHarness.room)])
        try await AdminRooms.join(harness, AdminHarness.other, extra: [try AdminRooms.state("m.room.server_acl", #"{"allow":["*"],"deny":7}"#, in: AdminHarness.other)])

        // Act
        let mistyped = try await Self.acl(of: AdminHarness.room, in: harness)
        let numbered = try await Self.acl(of: AdminHarness.other, in: harness)

        // Assert
        let expected = ServerACLDisplay(allow: ["good.org"], deny: [], allowsIPLiterals: true)
        #expect(mistyped == .known(expected))
        #expect(numbered == .known(ServerACLDisplay(allow: ["*"], deny: [], allowsIPLiterals: true)))
        #expect(try ["good.org", "1.2.3.4", "evil.org"].map { expected.permits(try ServerName($0)) } == [true, false, false])
    }

    /// Below the `m.room.server_acl` level nothing is edited; an admin's deny of another server is a guarded edit, while
    /// one that matches the own server or removes the last `allow` is refused.
    @Test func aclEditsBelowTheStateLevelOrShuttingOutTheOwnServerAreRefused() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await AdminRooms.join(harness, AdminHarness.room)
        try await AdminRooms.join(
            harness, AdminHarness.other, power: Self.admin,
            extra: [try AdminRooms.state("m.room.server_acl", #"{"allow":["*"],"deny":[]}"#, in: AdminHarness.other)])
        let evil = try ACLPattern("evil.example")

        // Act
        let member = try await Self.edit(.add(.deny, evil), in: AdminHarness.room, harness)
        let blocked = try await Self.edit(.add(.deny, evil), in: AdminHarness.other, harness)
        let own = try await Self.edit(.add(.deny, try ACLPattern("example.org")), in: AdminHarness.other, harness)
        let last = try await Self.edit(.remove(.allow, try ACLPattern("*")), in: AdminHarness.other, harness)

        // Assert
        guard case .refused(.denied(.belowLevel(let required))) = member else {
            Issue.record("a member's ACL edit was \(member)")
            return
        }
        #expect(required.level == 50)
        #expect(blocked == .edit(.serverACL(AdminHarness.other, .add(.deny, evil), ServerACLGuard(keeping: try ServerName("example.org")))))
        #expect(own == .refused(.wouldShutOutOwnServer(try ServerName("example.org"))))
        #expect(last == .refused(.wouldShutOutOwnServer(try ServerName("example.org"))))
    }

    /// The addresses read the main address and the alternatives in order, a room without the event has none, and a
    /// text that is not an alias is refused locally.
    @Test func addressesReadFromTheCanonicalAliasEvent() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let content = ##"{"alias":"#main:example.org","alt_aliases":["#b:example.org","#a:example.org"]}"##
        try await AdminRooms.join(harness, AdminHarness.room, extra: [try AdminRooms.state("m.room.canonical_alias", content, in: AdminHarness.room)])
        try await AdminRooms.join(harness, AdminHarness.other)

        // Act
        let read = try await harness.read { snapshot throws(StoreFailure) in
            [try RoomAddresses.read(of: AdminHarness.room, for: AdminHarness.me, in: snapshot), try RoomAddresses.read(of: AdminHarness.other, for: AdminHarness.me, in: snapshot)]
        }

        // Assert
        guard case .known(let addresses) = read[0], case .known(let none) = read[1] else {
            Issue.record("the addresses were not read")
            return
        }
        #expect(addresses == RoomAddresses(main: try RoomAlias("#main:example.org"), alternatives: [try RoomAlias("#b:example.org"), try RoomAlias("#a:example.org")]))
        #expect(none == RoomAddresses(main: nil, alternatives: []))
        #expect(RoomAddresses.alias(from: "main:example.org") == .failure(.invalidAlias))
        #expect(RoomAddresses.alias(from: " #ok:example.org ") == .success(try RoomAlias("#ok:example.org")))
    }

    /// A room naming a policy server reads it with its key, in use only once a user of that server has joined; an
    /// emptied event names none.
    @Test func policyServerIsInUseOnlyWithAJoinedUserOfItsServer() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let policy = #"{"via":"policy.example","public_keys":{"ed25519":"KEY"}}"#
        try await AdminRooms.join(harness, AdminHarness.room, extra: [try AdminRooms.state("m.room.policy", policy, in: AdminHarness.room)])
        try await AdminRooms.join(
            harness, AdminHarness.other, extra: [try AdminRooms.state("m.room.policy", policy, in: AdminHarness.other)],
            others: [try UserId("@judge:policy.example")])
        try await AdminRooms.join(harness, AdminHarness.swiftRoom, extra: [try AdminRooms.state("m.room.policy", "{}", in: AdminHarness.swiftRoom)])

        // Act
        let read = try await harness.read { snapshot throws(StoreFailure) in
            try [AdminHarness.room, AdminHarness.other, AdminHarness.swiftRoom].map { room throws(StoreFailure) in
                try RoomPolicyServer.read(of: room, for: AdminHarness.me, in: snapshot)
            }
        }

        // Assert
        let server = try ServerName("policy.example")
        #expect(read[0] == .known(.named(PolicyServerNaming(server: server, ed25519Key: "KEY", usage: .notInUse))))
        #expect(read[1] == .known(.named(PolicyServerNaming(server: server, ed25519Key: "KEY", usage: .inUse))))
        #expect(read[2] == .known(.none))
    }
}
