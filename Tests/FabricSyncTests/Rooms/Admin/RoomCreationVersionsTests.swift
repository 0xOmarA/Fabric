import FabricAPI
import FabricCore
import FabricJSON
import FabricProtocol
import FabricSync
import Testing

/// The room version New Room creates in (W12.1, W12.2; R052, owner decisions 3 and 15; `_index.md` "`m.room_versions`
/// capability"): the server's default when it has what the room needs, else the newest stable version that does, else
/// nothing is offered; a server without the capability creates in version 1 only, and unread capabilities offer
/// nothing beyond a plain room.
struct RoomCreationVersionsTests {
    /// Capabilities whose `m.room_versions` has `defaultVersion` and `available`.
    static func capabilities(default defaultVersion: String, available: [String: RoomVersionStability]) throws -> Knowledge<ServerCapabilities> {
        let map = JSONMap(Dictionary(uniqueKeysWithValues: available.map { (JSONKey($0.key), $0.value) }))
        return .known(ServerCapabilities(roomVersions: RoomVersionsCapability(defaultVersion: try RoomVersionId(defaultVersion), available: map)))
    }

    /// A plain room is created in the server's default whatever is known; a space-members room in the default when it
    /// has `restricted`, otherwise the newest stable version with it (never an unstable one); co-creators need version
    /// 12, which only the server listing it as stable offers.
    @Test func creationPicksTheDefaultOrTheNewestStableVersionWithTheFeatures() throws {
        // Arrange
        let modern = RoomCreationVersions(capabilities: try Self.capabilities(default: "10", available: ["9": .stable, "10": .stable, "12": .unstable]))
        let old = RoomCreationVersions(capabilities: try Self.capabilities(default: "6", available: ["6": .stable, "8": .stable, "9": .stable, "11": .unstable]))
        let current = RoomCreationVersions(capabilities: try Self.capabilities(default: "11", available: ["11": .stable, "12": .stable]))

        // Act
        let choices = [
            modern.choice(needing: []), modern.choice(needing: [.restrictedJoinRule]), modern.choice(needing: [.additionalCreators]),
            old.choice(needing: [.restrictedJoinRule]), old.choice(needing: [.knockRestrictedJoinRule]),
            current.choice(needing: [.restrictedJoinRule, .additionalCreators]),
        ]

        // Assert
        #expect(choices == [.serverDefault, .serverDefault, .notOffered, .explicit(.v9), .notOffered, .explicit(.v12)])
        #expect(current.offers([.additionalCreators]))
        #expect(!modern.offers([.additionalCreators]))
    }

    /// A server without `m.room_versions` creates in version 1 only, so a restricted room is not offered; capabilities
    /// not read yet offer nothing beyond a plain room.
    @Test func withoutTheCapabilityOnlyVersionOneIsAssumedAndUnreadFactsOfferNothing() {
        // Arrange
        let unlisted = RoomCreationVersions(capabilities: .known(ServerCapabilities()))
        let unread = RoomCreationVersions(capabilities: .unknown(.notYetLoaded))

        // Act
        let choices = [unlisted.choice(needing: []), unlisted.choice(needing: [.restrictedJoinRule]), unread.choice(needing: []), unread.choice(needing: [.knocking])]

        // Assert
        #expect(choices == [.serverDefault, .notOffered, .serverDefault, .notOffered])
    }
}
