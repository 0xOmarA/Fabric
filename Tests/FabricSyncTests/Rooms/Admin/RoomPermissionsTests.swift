import FabricCore
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Power-level edits within the account's own power (W12.2, W14.10; R053; `_index.md` "up to their own power level",
/// `rooms/v12.md` rules 10.4 to 10.10), table-driven over versions 1, 10 and 12: grants above the own level, changes to
/// someone at or above it and to actions above it are refused before anything is queued, and version 12 creators come
/// from the create event and are never written.
@Suite(.scratchDirectory)
struct RoomPermissionsTests {
    /// Bob, an ordinary member.
    static let bob = try! UserId("@bob:example.org")
    /// Carol, a version 12 co-creator.
    static let carol = try! UserId("@carol:example.org")
    /// Dave, an admin at 100.
    static let dave = try! UserId("@dave:example.org")

    /// The versions every rule is checked in.
    static let versions = ["1", "10", "12"]

    /// The account's permissions in `room` of the harness.
    static func permissions(of room: RoomId, in harness: AdminHarness) async throws -> RoomPermissions? {
        let read = try await harness.read { snapshot throws(StoreFailure) in try RoomPermissions.read(of: room, for: AdminHarness.me, in: snapshot) }
        guard case .known(let permissions) = read else {
            return nil
        }
        return permissions
    }

    /// Joins a room of `version` created by Alice where the account is a moderator at 50, Dave an admin at 100 and Bob
    /// a member at 0, and banning needs 100.
    static func moderatorRoom(_ version: String, in harness: AdminHarness) async throws {
        try await AdminRooms.join(
            harness, AdminHarness.room, version: version, power: #"{"users":{"@dave:example.org":100,"@me:example.org":50},"ban":100,"kick":50}"#,
            others: [bob, dave])
    }

    /// The creators an edit in a moderator room of `version` carries: Alice, its creator, in version 12; none before.
    static func creators(_ version: String) -> ElevatedCreators {
        version == "12" ? ElevatedCreators(users: [UnreadFixture.alice]) : .none
    }

    /// A moderator at 50 may give Bob 50 but not 51, whatever the version.
    @Test(arguments: versions)
    func grantAboveOwnLevelIsRefusedBeforeQueueing(_ version: String) async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await Self.moderatorRoom(version, in: harness)
        let permissions = try #require(try await Self.permissions(of: AdminHarness.room, in: harness))

        // Act
        let atOwn = permissions.setting(.user(Self.bob), to: try PowerLevel(50))
        let above = permissions.setting(.user(Self.bob), to: try PowerLevel(51))

        // Assert
        #expect(permissions.grantCeiling == 50)
        #expect(atOwn == .edit(.powerLevels(AdminHarness.room, .setUser(Self.bob, try PowerLevel(50)), Self.creators(version))))
        #expect(above == .refused(.aboveGrantCeiling(50)))
    }

    /// Dave at 100 cannot be changed by a moderator at 50.
    @Test(arguments: versions)
    func changingAPeerAtOrAboveOwnLevelIsRefused(_ version: String) async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await Self.moderatorRoom(version, in: harness)
        let permissions = try #require(try await Self.permissions(of: AdminHarness.room, in: harness))

        // Act
        let lowerDave = permissions.setting(.user(Self.dave), to: try PowerLevel(10))

        // Assert
        #expect(lowerDave == .refused(.denied(.powerLevelChange(.userAtOrAboveOwn(Self.dave)))))
    }

    /// A moderator at 50 may move `kick` (50) to 40 but not `ban` (100) to 40, nor `kick` to 60.
    @Test(arguments: versions)
    func actionLevelAboveOwnIsRefused(_ version: String) async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await Self.moderatorRoom(version, in: harness)
        let permissions = try #require(try await Self.permissions(of: AdminHarness.room, in: harness))

        // Act
        let kickDown = permissions.setting(.action(.scalar(.kick)), to: try PowerLevel(40))
        let banDown = permissions.setting(.action(.scalar(.ban)), to: try PowerLevel(40))
        let kickUp = permissions.setting(.action(.scalar(.kick)), to: try PowerLevel(60))

        // Assert
        #expect(kickDown == .edit(.powerLevels(AdminHarness.room, .setDefault(.kick, try PowerLevel(40)), Self.creators(version))))
        #expect(banDown == .refused(.denied(.powerLevelChange(.levelAboveOwn(.ban)))))
        #expect(kickUp == .refused(.denied(.powerLevelChange(.levelAboveOwn(.kick)))))
    }

    /// In version 12 the creators are the create event's sender and its `additional_creators`: an edit carries them, a
    /// level for one is refused, and a creator's grants reach the room's largest integer. In version 10 the same create
    /// event raises nobody, so the same edit carries none.
    @Test func creatorsComeFromTheCreateEventAndAreNeverWrittenInVersion12() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        let creation = #","additional_creators":["@carol:example.org"]"#
        try await AdminRooms.join(
            harness, AdminHarness.room, version: "12", creator: AdminHarness.me.rawValue, creation: creation, power: #"{"users":{"@alice:example.org":100}}"#,
            others: [Self.bob, Self.carol])
        try await AdminRooms.join(
            harness, AdminHarness.other, version: "10", creator: AdminHarness.me.rawValue, creation: creation,
            power: #"{"users":{"@me:example.org":100,"@alice:example.org":100}}"#, others: [Self.bob, Self.carol])
        let twelve = try #require(try await Self.permissions(of: AdminHarness.room, in: harness))
        let ten = try #require(try await Self.permissions(of: AdminHarness.other, in: harness))

        // Act
        let toCarol = twelve.setting(.user(Self.carol), to: try PowerLevel(50))
        let toBob = twelve.setting(.user(Self.bob), to: try PowerLevel(RoomPermissions.roomMaximum))
        let inTen = ten.setting(.user(Self.bob), to: try PowerLevel(50))

        // Assert
        let creators = ElevatedCreators(users: [AdminHarness.me, Self.carol])
        #expect(twelve.ownPower == .creator)
        #expect(twelve.grantCeiling == 9_007_199_254_740_991)
        #expect(toCarol == .refused(.creatorNotListed(Self.carol)))
        #expect(toBob == .edit(.powerLevels(AdminHarness.room, .setUser(Self.bob, try PowerLevel(RoomPermissions.roomMaximum)), creators)))
        #expect(inTen == .edit(.powerLevels(AdminHarness.other, .setUser(Self.bob, try PowerLevel(50)), .none)))
        #expect(ten.grantCeiling == 100)
    }

    /// An ordinary member, below the power-levels event's state level, may change nothing.
    @Test func memberBelowThePowerLevelsLevelIsRefused() async throws {
        // Arrange
        let harness = try await AdminHarness.make()
        try await AdminRooms.join(harness, AdminHarness.room, others: [Self.bob])
        let permissions = try #require(try await Self.permissions(of: AdminHarness.room, in: harness))

        // Act
        let member = permissions.setting(.user(Self.bob), to: try PowerLevel(0))

        // Assert
        guard case .refused(.denied(.belowLevel(let required))) = member else {
            Issue.record("an ordinary member's edit was \(member)")
            return
        }
        #expect(required.level == 50)
    }
}
