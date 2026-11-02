import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// Room version advice from `m.room_versions` (client-server `_index.md` "Room versions", `capabilities.yaml`; the A31
/// repair R039): a version not labelled `stable` is unstable, a missing capability means version 1 only, and an
/// upgrade is suggested only for an unstable room whose user may send its tombstone.
struct RoomVersionAdviceTests {
    /// A server whose default is `default` and whose versions are labelled as `available` says.
    static func offered(default version: String, _ available: [String: String]) throws -> ServerRoomVersions {
        var entries: [JSONKey: RoomVersionStability] = [:]
        for (key, label) in available {
            entries[JSONKey(key)] = RoomVersionStability(wireValue: label)
        }
        return .advertised(RoomVersionsCapability(defaultVersion: try RoomVersionId(version), available: JSONMap(entries)))
    }

    /// The version named `text`.
    static func version(_ text: String) throws -> RoomVersion {
        RoomVersion(try RoomVersionId(text))
    }

    /// Only a version labelled `stable` is stable: an `unstable` label, a label this build does not know, a version the
    /// server does not list and a later version it does not list all read as unstable.
    @Test func unlistedOrFutureStableVersionIsUnstable() throws {
        // Arrange
        let offered = try Self.offered(default: "11", ["10": "stable", "11": "stable", "12": "unstable", "org.example.v13": "experimental"])
        let rooms = try ["10", "11", "12", "org.example.v13", "13", "9"].map(Self.version)

        // Act
        let standings = rooms.map { RoomVersionAdvice(current: $0, versions: offered, tombstone: .allowed).standing }

        // Assert
        #expect(standings == [.stable, .stable, .unstable, .unstable, .unstable, .unstable])
    }

    /// Capabilities without `m.room_versions`, and a server that serves no `/capabilities`, offer version 1 alone as the
    /// default and only stable version; capabilities never read leave the offer unknown.
    @Test func missingCapabilityMeansVersionOneOnly() throws {
        // Arrange
        let answered = Knowledge<ServerCapabilities>.known(ServerCapabilities())
        let absent = Knowledge<ServerCapabilities>.confirmedAbsent
        let unread = Knowledge<ServerCapabilities>.unknown(.notYetLoaded)

        // Act
        let offers = [answered, absent, unread].map(ServerRoomVersions.from)
        let advice = try ["1", "2"].map { RoomVersionAdvice(current: try Self.version($0), versions: .specDefault, tombstone: .allowed) }

        // Assert
        #expect(offers == [.known(.specDefault), .known(.specDefault), .unknown(.notYetLoaded)])
        #expect(ServerRoomVersions.specDefault.listed == [RoomVersion.known(.v1)])
        #expect(advice.map(\.standing) == [.stable, .unstable])
        #expect(advice.map(\.target) == [.known(.v1), .known(.v1)])
    }

    /// An upgrade is suggested for an unstable room whose user may send the tombstone and whose version is not the
    /// default; a stable room, a room on the default, a user below the level and a user whose level is not known yet get
    /// none, each for its own reason.
    @Test func upgradeSuggestedOnlyForUnstableRoomAndUsersWhoCanTombstone() throws {
        // Arrange
        let offered = try Self.offered(default: "11", ["11": "stable", "12": "unstable", "9": "unstable"])
        let below = CapabilityDenial.belowLevel(RequiredLevel(source: .send(wireType: "m.room.tombstone"), level: 100))
        let cases: [(String, CapabilityVerdict)] = [
            ("9", .allowed), ("11", .allowed), ("12", .allowed), ("9", .denied(below)), ("9", .unknown(.power(.notYetLoaded))),
        ]

        // Act
        let suggestions = try cases.map { RoomVersionAdvice(current: try Self.version($0.0), versions: offered, tombstone: $0.1).suggestion }

        // Assert
        #expect(
            suggestions == [
                .suggested(to: .known(.v11)), .withheld(.versionStable), .suggested(to: .known(.v11)), .withheld(.cannotUpgrade(below)),
                .withheld(.permissionUnknown(.power(.notYetLoaded))),
            ])
    }

    /// The server marking a room's version unstable recommends an upgrade whoever may perform it; a stable room, and an
    /// unstable room already on an unstable default, recommend none.
    @Test func unstableRoomVersionRecommendsAnUpgrade() throws {
        // Arrange
        let offered = try Self.offered(default: "11", ["11": "stable", "6": "unstable"])
        let onUnstableDefault = try Self.offered(default: "12", ["12": "unstable"])
        let below = CapabilityDenial.belowLevel(RequiredLevel(source: .send(wireType: "m.room.tombstone"), level: 100))

        // Act
        let unstable = RoomVersionAdvice(current: .known(.v6), versions: offered, tombstone: .denied(below))
        let stable = RoomVersionAdvice(current: .known(.v11), versions: offered, tombstone: .allowed)
        let onDefault = RoomVersionAdvice(current: .known(.v12), versions: onUnstableDefault, tombstone: .allowed)

        // Assert
        #expect(unstable.isUpgradeRecommended)
        #expect(!stable.isUpgradeRecommended)
        #expect(!onDefault.isUpgradeRecommended)
        #expect(onDefault.suggestion == .withheld(.alreadyTheDefault))
    }
}
