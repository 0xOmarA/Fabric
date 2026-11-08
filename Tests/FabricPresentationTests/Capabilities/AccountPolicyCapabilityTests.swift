import FabricAPI
import FabricAccount
import FabricCore
import FabricPresentation
import Testing

/// The account actions follow the server's account-management policy (owner decision 15, ES 1.4.7 "A member's
/// capabilities offer everything the server's facts allow", R092 step 3): a member is not offered a profile field the
/// server manages, a removal before v1.16, or a native account action the server withholds or sends to its OAuth
/// account page; a guest's table is checked against the same policy, so its name and its removal follow the field's
/// editability rather than the version alone.
@Suite
struct AccountPolicyCapabilityTests {
    /// The account actions the policy decides.
    static let policyActions: [AccountAction] = [
        .setDisplayName, .removeDisplayName, .setProfilePhoto, .changePassword, .editContactAddresses, .signOutEverywhere, .deactivate,
    ]

    /// `m.profile_fields` allowing only `avatar_url` on a v1.16 server: the member is offered the photo but neither the
    /// display name nor its removal, each refused by the capability.
    @Test func memberIsNotOfferedADisplayNameTheServerManages() {
        // Arrange
        let capabilities = Self.member(capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, allowed: ["avatar_url"])))

        // Act
        let name = capabilities.availability(of: .setDisplayName)
        let removal = capabilities.availability(of: .removeDisplayName)
        let photo = capabilities.availability(of: .setProfilePhoto)

        // Assert
        #expect(name == .notOfferedByServer(.capability(.profileFields)))
        #expect(removal == .notOfferedByServer(.capability(.profileFields)))
        #expect(photo == .offered)
    }

    /// A server advertising v1.15 without `m.profile_fields`: the name and the photo stay offered through the deprecated
    /// flags, `m.set_avatar_url: false` withholds the photo, and removing the name needs v1.16.
    @Test func memberOnAServerBeforeVersionOneSixteenIsNotOfferedRemoval() {
        // Arrange
        let capabilities = Self.member(versions: ["v1.15"], capabilities: ServerCapabilities(setAvatarUrl: BooleanCapability(enabled: false)))

        // Act
        let name = capabilities.availability(of: .setDisplayName)
        let removal = capabilities.availability(of: .removeDisplayName)
        let photo = capabilities.availability(of: .setProfilePhoto)

        // Assert
        #expect(name == .offered)
        #expect(removal == .notOfferedByServer(.specVersion(MatrixVersion(major: 1, minor: 16))))
        #expect(photo == .notOfferedByServer(.capability(.setAvatarUrl)))
    }

    /// `m.change_password` and `m.3pid_changes` disabled: the member is offered neither the password nor contact
    /// addresses, while signing out everywhere and deactivation stay native.
    @Test func memberIsNotOfferedThePasswordOrContactsTheServerDisables() {
        // Arrange
        let capabilities = Self.member(
            capabilities: ServerCapabilities(changePassword: BooleanCapability(enabled: false), threePidChanges: BooleanCapability(enabled: false)))

        // Act
        let answers = Self.policyActions.map { capabilities.availability(of: $0) }

        // Assert
        #expect(
            answers == [
                .offered, .offered, .offered, .notOfferedByServer(.capability(.changePassword)), .notOfferedByServer(.capability(.threePidChanges)),
                .offered, .offered,
            ])
    }

    /// On an OAuth server the native password, contact, sign-out-everywhere and deactivation controls are left out: they
    /// belong on the account page; the profile fields follow their own capability.
    @Test func memberOnAnOAuthServerIsNotOfferedTheNativeAccountActions() throws {
        // Arrange
        let metadata = AuthServerMetadata(
            issuer: "https://auth.example.org/", authorizationEndpoint: try EndpointURL("https://auth.example.org/authorize"),
            tokenEndpoint: try EndpointURL("https://auth.example.org/token"), accountManagementURI: "https://auth.example.org/account",
            accountManagementActionsSupported: nil)
        let capabilities = Self.member(metadata: .known(metadata))

        // Act
        let answers = Self.policyActions.map { capabilities.availability(of: $0) }

        // Assert
        let page = ActionAvailability.notOfferedByServer(.accountManagementPage)
        #expect(answers == [.offered, .offered, .offered, page, page, page, page])
    }

    /// While the server's facts were not read the policy withholds nothing: a member is offered every action it decides.
    @Test func unreadFactsOfferEveryPolicyActionToAMember() {
        // Arrange
        let capabilities = AccountCapabilities(access: .member, versions: .unknown(.notYetLoaded), policy: .unknown)

        // Act
        let answers = Self.policyActions.map { capabilities.availability(of: $0) }

        // Assert
        #expect(answers == Array(repeating: .offered, count: Self.policyActions.count))
    }

    /// A guest on a v1.16 server that manages `displayname` is offered neither its name nor its removal, although ES
    /// 1.4.7's table offers both on that version; on a v1.16 server that leaves the name editable both are offered.
    @Test func guestNameAndItsRemovalFollowTheFieldNotTheVersionAlone() {
        // Arrange
        let managed = Self.capabilities(
            access: .guest, versions: ["v1.16"], capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["displayname"])))
        let editable = Self.capabilities(access: .guest, versions: ["v1.16"], capabilities: ServerCapabilities())

        // Act
        let managedAnswers = [managed.availability(of: .setDisplayName), managed.availability(of: .removeDisplayName)]
        let editableAnswers = [editable.availability(of: .setDisplayName), editable.availability(of: .removeDisplayName)]
        let photo = editable.availability(of: .setProfilePhoto)

        // Assert
        #expect(managedAnswers == Array(repeating: .notOfferedByServer(.capability(.profileFields)), count: 2))
        #expect(editableAnswers == [.offered, .offered])
        #expect(photo == .needsFullAccount)
    }

    /// A member of a legacy server advertising `versions` with `capabilities`.
    static func member(
        versions: [String] = ["v1.1", "v1.16"], capabilities: ServerCapabilities = ServerCapabilities(),
        metadata: Knowledge<AuthServerMetadata> = .confirmedAbsent
    ) -> AccountCapabilities {
        Self.capabilities(access: .member, versions: versions, capabilities: capabilities, metadata: metadata)
    }

    /// The capabilities of an account of `access` whose stored facts are these.
    static func capabilities(
        access: AccountAccess, versions: [String], capabilities: ServerCapabilities, metadata: Knowledge<AuthServerMetadata> = .confirmedAbsent
    ) -> AccountCapabilities {
        let advertised = Knowledge<SupportedVersions>.known(SupportedVersions(versions: versions))
        return AccountCapabilities(
            access: access, versions: advertised,
            policy: AccountManagementPolicy(versions: advertised, capabilities: .known(capabilities), authMetadata: metadata))
    }
}
