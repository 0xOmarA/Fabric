import FabricAPI
import FabricCore
import FabricJSON
import Foundation
import Testing

/// The room summary gate (DESIGN 3.15, CR-W14-26): the stable endpoint from v1.15, MSC3266's unstable path on a server
/// that lists only `im.nheko.summary`, nothing elsewhere; and the unstable request's address.
struct RoomSummaryRouteTests {
    /// The route each `/versions` answer gives.
    @Test func summaryRouteFollowsTheVersionsAndTheUnstableFeature() {
        // Arrange
        let feature = JSONMap<Bool>(["im.nheko.summary": true])
        let answers = [
            SupportedVersions(versions: ["v1.15"]), SupportedVersions(versions: ["r0.6.1", "v1.19"], unstableFeatures: feature),
            SupportedVersions(versions: ["v1.14"], unstableFeatures: feature),
            SupportedVersions(versions: ["v1.14"], unstableFeatures: JSONMap<Bool>(["im.nheko.summary": false])),
            SupportedVersions(versions: ["v1.14"], unstableFeatures: JSONMap<Bool>(["org.matrix.msc3266": true])), SupportedVersions(versions: []),
        ]

        // Act
        let routes = answers.map(RoomSummaryRoute.init)

        // Assert
        #expect(routes == [.stable, .stable, .unstable, .notServed, .notServed, .notServed])
    }

    /// The unstable request goes to `/_matrix/client/unstable/im.nheko.summary/summary/{roomIdOrAlias}` with the
    /// identifier as one encoded segment and one `via` item per server, as the stable one sends them.
    @Test func unstableSummaryRequestUsesTheMSC3266Path() throws {
        // Arrange
        let homeserver = try HomeserverURL(validating: "https://matrix.example.org/")
        let request = GetRoomSummaryUnstable(
            roomIdOrAlias: .alias(try RoomAlias("#swift:example.org")), via: [try ServerName("a.example"), try ServerName("b.example")])

        // Act
        let url = try request.url(on: homeserver)

        // Assert
        #expect(url.absoluteString == "https://matrix.example.org/_matrix/client/unstable/im.nheko.summary/summary/%23swift%3Aexample.org?via=a.example&via=b.example")
        #expect(GetRoomSummaryUnstable.method == GetRoomSummary.method)
        #expect(GetRoomSummaryUnstable.auth == GetRoomSummary.auth)
    }
}
