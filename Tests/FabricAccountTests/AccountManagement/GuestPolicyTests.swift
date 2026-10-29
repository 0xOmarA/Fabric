import FabricAPI
import FabricAccount
import FabricCore
import Testing

/// The account policy as a guest's token reads it (EI 1.36): `guest_access.md` lists no `GET /capabilities`, so a
/// capability the store never read is absent and the specification's defaults apply, while an answer already known
/// stays.
@Suite
struct GuestPolicyTests {
    /// Unread capabilities on a v1.16 server: the guest may set and remove its display name, and the capabilities are
    /// not left for the server to answer.
    @Test func guestReadsUnreadCapabilitiesAsAbsent() {
        // Arrange
        let policy = AccountManagementPolicy(
            versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .unknown(.notYetLoaded), authMetadata: .confirmedAbsent)

        // Act
        let guest = policy.readByGuest()

        // Assert
        #expect(policy.profileField("displayname") == .unknown)
        #expect(guest.profileField("displayname") == .editable(.offered))
        #expect(guest.unansweredFacts.isEmpty)
    }

    /// A stored answer that manages `displayname` stays as it is for a guest.
    @Test func guestKeepsAStoredCapabilityAnswer() {
        // Arrange
        let managed = ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["displayname"]))
        let policy = AccountManagementPolicy(
            versions: .known(SupportedVersions(versions: ["v1.16"])), capabilities: .known(managed), authMetadata: .confirmedAbsent)

        // Act
        let guest = policy.readByGuest()

        // Assert
        #expect(guest == policy)
        #expect(guest.profileField("displayname") == .managedByServer(.capability(.profileFields)))
    }
}
