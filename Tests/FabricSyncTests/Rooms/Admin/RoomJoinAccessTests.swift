import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// A room's join rule read and written whole (W12.2, R052; `_index.md` "Join rules", `rooms/_index.md` feature matrix):
/// restricted rooms keep their allow list, conditions of an unknown type and the event's other members survive a
/// rewrite, a rule this build does not know is read as written, and only the rules the room's version has are offered or
/// written.
@Suite(.scratchDirectory)
struct RoomJoinAccessTests {
    /// The space a restricted room's members come from.
    static let space = try! RoomId("!space:example.org")
    /// A second room in an allow list.
    static let lobby = try! RoomId("!lobby:example.org")

    /// The join access of `room` once the harness holds it.
    static func access(of room: RoomId, in harness: AdminHarness) async throws -> Knowledge<RoomJoinAccess> {
        try await harness.read { snapshot throws(StoreFailure) in try RoomFacts(account: AdminHarness.me).joinAccess(of: room, in: snapshot) }
    }

    /// A room whose rule is `restricted` reads as restricted with every `m.room_membership` room of its allow list, in
    /// order, and keeps an allow entry of another type aside; a `knock_restricted` room reads as such.
    @Test func restrictedRoomReadsAsRestrictedWithItsAllowList() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let allow =
            #"[{"type":"m.room_membership","room_id":"!space:example.org"},{"type":"org.example.badge","badge":"gold"},{"type":"m.room_membership","room_id":"!lobby:example.org"}]"#
        try await AdminRooms.join(
            harness, AdminHarness.room, extra: [try AdminRooms.state("m.room.join_rules", #"{"join_rule":"restricted","allow":\#(allow)}"#, in: AdminHarness.room)])
        try await AdminRooms.join(
            harness, AdminHarness.other,
            extra: [try AdminRooms.state("m.room.join_rules", #"{"join_rule":"knock_restricted","allow":\#(allow)}"#, in: AdminHarness.other)])

        // Act
        let restricted = try await Self.access(of: AdminHarness.room, in: harness)
        let knockRestricted = try await Self.access(of: AdminHarness.other, in: harness)

        // Assert
        guard case .known(let first) = restricted, case .known(let second) = knockRestricted else {
            Issue.record("the join access was not read")
            return
        }
        #expect(first.rule == .restricted([Self.space, Self.lobby]))
        #expect(second.rule == .knockRestricted([Self.space, Self.lobby]))
        #expect(first.foreignConditions == [.object(["type": "org.example.badge", "badge": "gold"])])
        #expect(first.version == .known(.v11))
    }

    /// Choosing invite in a restricted room writes `invite` without `allow`; switching it to `knock_restricted` keeps
    /// its rooms and the condition of an unknown type, and keeps the event's unknown members.
    @Test func switchingRestrictedToKnockRestrictedKeepsTheAllowListAndUnknownConditions() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let content = #"{"join_rule":"restricted","allow":[{"type":"m.room_membership","room_id":"!space:example.org"},{"type":"org.example.badge"}],"org.example.note":"keep"}"#
        try await AdminRooms.join(harness, AdminHarness.room, extra: [try AdminRooms.state("m.room.join_rules", content, in: AdminHarness.room)])
        guard case .known(let access) = try await Self.access(of: AdminHarness.room, in: harness) else {
            Issue.record("the join access was not read")
            return
        }

        // Act
        let invite = try access.content(setting: .invite)
        let knockRestricted = try access.content(setting: .knockRestricted(access.rule.allowedRooms))

        // Assert
        #expect(invite == ["join_rule": "invite", "org.example.note": "keep"])
        #expect(
            knockRestricted
                == [
                    "join_rule": "knock_restricted",
                    "allow": [["type": "m.room_membership", "room_id": "!space:example.org"], ["type": "org.example.badge"]],
                    "org.example.note": "keep",
                ])
    }

    /// A rule this build does not offer is read as written, never as invite, and writing it again writes the same
    /// name.
    @Test func unrecognisedJoinRuleIsReadAndRewrittenAsItWas() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await AdminRooms.join(
            harness, AdminHarness.room, extra: [try AdminRooms.state("m.room.join_rules", #"{"join_rule":"org.example.vouched"}"#, in: AdminHarness.room)])

        // Act
        let read = try await Self.access(of: AdminHarness.room, in: harness)
        guard case .known(let access) = read else {
            Issue.record("the join access was not read")
            return
        }
        let rewritten = try access.content(setting: access.rule)

        // Assert
        #expect(access.rule == .unrecognised("org.example.vouched"))
        #expect(rewritten == ["join_rule": "org.example.vouched"])
    }

    /// The offered rules follow the version feature matrix: knock from 7, restricted from 8, knock_restricted from 10;
    /// invite and public in every version, and only those in a version this build does not know.
    @Test(arguments: Array(1...12))
    func offeredJoinRulesFollowTheVersionFeatureMatrix(_ number: Int) throws {
        // Arrange
        let version = RoomVersion(try RoomVersionId(String(number)))
        var expected: [JoinRuleKind] = [.invite, .publicRoom]
        if number >= 7 {
            expected.append(.knock)
        }
        if number >= 8 {
            expected.append(.restricted)
        }
        if number >= 10 {
            expected.append(.knockRestricted)
        }

        // Act
        let offered = JoinRuleKind.offered(in: version)
        let unknown = JoinRuleKind.offered(in: RoomVersion(try RoomVersionId("org.example.\(number)")))

        // Assert
        #expect(offered == expected)
        #expect(unknown == [.invite, .publicRoom])
    }

    /// In a version 6 room, writing knock or restricted is refused before any command is built, while invite is
    /// written; a room without a join rules event reads as invite-only.
    @Test func aRuleTheVersionLacksIsRefusedBeforeQueueing() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await AdminRooms.join(harness, AdminHarness.room, version: "6")
        guard case .known(let access) = try await Self.access(of: AdminHarness.room, in: harness) else {
            Issue.record("the join access was not read")
            return
        }

        // Act
        let knock = Result { () throws(JoinRuleRefusal) in try access.command(setting: .knock, in: AdminHarness.room) }
        let restricted = Result { () throws(JoinRuleRefusal) in try access.command(setting: .restricted([Self.space]), in: AdminHarness.room) }
        let invite = try access.command(setting: .publicRoom, in: AdminHarness.room)

        // Assert
        #expect(access.rule == .invite)
        #expect(knock.failure == .notSupportedByVersion(.knock, .known(.v6)))
        #expect(restricted.failure == .notSupportedByVersion(.restricted, .known(.v6)))
        #expect(invite.content == ["join_rule": "public"])
        #expect(invite.eventType.rawValue == "m.room.join_rules")
    }
}

extension Result {
    /// The failure, nil on success.
    var failure: Failure? {
        guard case .failure(let failure) = self else {
            return nil
        }
        return failure
    }
}
