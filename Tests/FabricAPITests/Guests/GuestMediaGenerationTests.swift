import FabricAPI
import FabricCore
import Testing

/// Which media endpoints a guest's token uses (ES 1.2.7, EI S13): `guest_access.md` lists the authenticated
/// `/_matrix/client/v1/media` reads from v1.12, so a guest reads media with its token only on a server advertising
/// v1.12 or later and uses the legacy reads, which carry no token, below it; a member follows the server's generation
/// (authenticated from v1.11). Unread versions leave both unknown.
struct GuestMediaGenerationTests {
    /// Per advertised version: v1.11 is legacy for a guest and authenticated for a member; v1.12 and later are
    /// authenticated for both; a server advertising only v1.10 is legacy for both; versions not read are unknown.
    @Test func aGuestReadsMediaTokenlessBelowVersionOnePointTwelveAndWithItsTokenFromIt() {
        // Arrange
        let advertised: [Knowledge<SupportedVersions>] = [
            .known(SupportedVersions(versions: ["v1.1", "v1.10"])),
            .known(SupportedVersions(versions: ["v1.1", "v1.2", "v1.11"])),
            .known(SupportedVersions(versions: ["v1.1", "v1.2", "v1.12"])),
            .known(SupportedVersions(versions: ["v1.1", "v1.2", "v1.19"])),
            .unknown(.notYetLoaded),
        ]

        // Act
        let guest = advertised.map { MediaEndpointGeneration(versions: $0, access: .guest) }
        let member = advertised.map { MediaEndpointGeneration(versions: $0, access: .member) }

        // Assert
        #expect(guest == [.legacy, .legacy, .authenticated, .authenticated, .unknown])
        #expect(member == [.legacy, .authenticated, .authenticated, .authenticated, .unknown])
    }
}
