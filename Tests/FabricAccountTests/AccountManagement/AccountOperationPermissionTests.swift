import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricTestScratchTesting
import FabricWork
import Testing

/// The account operations enforce the account-management policy before every request (owner decision 15, EI 1.34):
/// driven through their intent kind as the engine drives them, an operation the server's facts withhold sends nothing
/// and ends `notPermittedByServer`, one they allow goes out, and facts never stored are read from the server once
/// before the request, never guessed.
@Suite(.scratchDirectory)
struct AccountOperationPermissionTests {
    /// Every withheld request ends the intent `notPermittedByServer` with nothing sent: the password with
    /// `m.change_password: false`, adding and removing a contact with `m.3pid_changes: false`, a field `m.profile_fields`
    /// manages, a removal before v1.16, a lock without `m.account_moderation` and a suspension the capability does not
    /// grant.
    @Test func withheldOperationsSendNothingAndFailNotPermittedByServer() async throws {
        // Arrange
        let password = try await OperationKindFixture.make(
            facts: FixedServerFacts(ServerFactsExamples.policy(capabilities: ServerCapabilities(changePassword: BooleanCapability(enabled: false)))))
        let contacts = try await OperationKindFixture.make(
            facts: FixedServerFacts(ServerFactsExamples.policy(capabilities: ServerCapabilities(threePidChanges: BooleanCapability(enabled: false)))))
        let profile = try await OperationKindFixture.make(
            facts: FixedServerFacts(
                ServerFactsExamples.policy(
                    versions: ["v1.15"], capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["avatar_url"])))))
        let moderation = try await OperationKindFixture.make(
            facts: FixedServerFacts(ServerFactsExamples.policy(capabilities: ServerCapabilities(accountModeration: AccountModerationCapability(lock: true)))))
        let none = try await OperationKindFixture.make()
        let bob = try UserId("@bob:example.org")

        // Act
        let ends = [
            try await password.sendToEnd(
                AccountOperationPayload(ChangePasswordOperation(newPassword: Passphrase("new"), otherSessions: .keep)),
                through: AccountOperationKind(context: password.context)),
            try await contacts.sendToEnd(
                AccountOperationPayload(AdministrativeContactOperation.add(ValidatedContact(sid: "s", clientSecret: "c"))),
                through: AccountOperationKind(context: contacts.context)),
            try await contacts.sendToEnd(
                AccountOperationPayload(AdministrativeContactOperation.remove(medium: .email, address: "alice@example.org")),
                through: AccountOperationKind(context: contacts.context)),
            try await profile.sendToEnd(
                AccountOperationPayload(ProfileEditOperation.set(field: "avatar_url", value: "mxc://example.org/a")),
                through: AccountOperationKind(context: profile.context)),
            try await profile.sendToEnd(
                AccountOperationPayload(ProfileEditOperation.remove(field: "displayname")), through: AccountOperationKind(context: profile.context)),
            try await moderation.sendToEnd(
                AccountOperationPayload(AdminModerationOperation(user: bob, action: .suspend(.on))), through: AccountOperationKind(context: moderation.context)),
            try await none.sendToEnd(
                AccountOperationPayload(AdminModerationOperation(user: bob, action: .lock(.on))), through: AccountOperationKind(context: none.context)),
        ]

        // Assert
        let sent = [password, contacts, profile, moderation, none].flatMap(\.sender.requests)
        #expect(ends == Array(repeating: .failed(.notPermittedByServer), count: 7))
        #expect(sent.isEmpty)
    }

    /// What the facts allow is sent: a lock `m.account_moderation` grants, a display name next to a managed avatar, and
    /// binding a contact to an identity server on a server with `m.3pid_changes: false`, which changes no contact of the
    /// account.
    @Test func allowedOperationsAreSentNextToWithheldOnes() async throws {
        // Arrange
        let fixture = try await OperationKindFixture.make(
            facts: FixedServerFacts(
                ServerFactsExamples.policy(
                    capabilities: ServerCapabilities(
                        threePidChanges: BooleanCapability(enabled: false),
                        profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["avatar_url"]),
                        accountModeration: AccountModerationCapability(lock: true)))))
        fixture.sender.script(.setAdminLockUser, .value(SetAdminLockUserResponse(locked: true)))
        fixture.sender.script(.setProfileField, .value(JSONObject()))
        fixture.sender.script(.bind3PID, .value(JSONObject()))

        // Act
        let lock = try await fixture.sendToEnd(
            AccountOperationPayload(AdminModerationOperation(user: try UserId("@bob:example.org"), action: .lock(.on))),
            through: AccountOperationKind(context: fixture.context))
        let name = try await fixture.sendToEnd(
            AccountOperationPayload(ProfileEditOperation.set(field: "displayname", value: "Alice")), through: AccountOperationKind(context: fixture.context))
        let bind = try await fixture.sendToEnd(
            AccountOperationPayload(AdministrativeContactOperation.bind(OperationKindFixture.specBinding)), through: AccountOperationKind(context: fixture.context))

        // Assert
        #expect([lock, name, bind] == [.succeeded, .succeeded, .succeeded])
        #expect(fixture.sender.requests.map(\.operation) == [.setAdminLockUser, .setProfileField, .bind3PID])
    }

    /// An OAuth server's account actions belong on its account page: deactivation, signing out everywhere and deleting
    /// another device end `notPermittedByServer` without a request, while renaming a device still goes out.
    @Test func oauthServerWithholdsTheNativeAccountActions() async throws {
        // Arrange
        let metadata = try ServerFactsExamples.oauth(page: "https://account.example.org/", actions: [.accountDeactivate, .deviceDelete])
        let fixture = try await OperationKindFixture.make(facts: FixedServerFacts(ServerFactsExamples.policy(metadata: metadata)))
        fixture.sender.script(.updateDevice, .value(JSONObject()))
        let old = try DeviceId("OLDLAPTOP")

        // Act
        let ends = [
            try await fixture.sendToEnd(
                AccountOperationPayload(DeactivateAccountOperation(erasure: .keepContent)), through: AccountOperationKind(context: fixture.context)),
            try await fixture.sendToEnd(AccountOperationPayload(LogoutAllOperation()), through: AccountOperationKind(context: fixture.context)),
            try await fixture.sendToEnd(AccountOperationPayload(DeleteDevicesOperation(devices: [old])), through: AccountOperationKind(context: fixture.context)),
        ]
        let rename = try await fixture.sendToEnd(
            AccountOperationPayload(RenameDeviceOperation(device: old, name: "Old laptop")), through: AccountOperationKind(context: fixture.context))

        // Assert
        #expect(ends == Array(repeating: .failed(.notPermittedByServer), count: 3))
        #expect(rename == .succeeded)
        #expect(fixture.sender.requests.map(\.operation) == [.updateDevice])
    }

    /// A store that never recorded facts reads what decides the request once before it, and nothing more: the
    /// `/auth_metadata` 404 `M_UNRECOGNIZED` makes it a legacy server, `/capabilities` then says `m.change_password: false`,
    /// which withholds the change, so `/versions` is never needed and `POST /account/password` never goes out.
    @Test func unrecordedFactsAreReadOnceBeforeTheRequest() async throws {
        // Arrange
        let fixture = try await OperationKindFixture.make(facts: FixedServerFacts.neverRecorded)
        fixture.sender.script(.getVersions, .value(SupportedVersions(versions: ["v1.16"])))
        fixture.sender.script(.getCapabilities, .value(ServerCapabilities(changePassword: BooleanCapability(enabled: false))))
        fixture.sender.script(.getAuthMetadata, .failure(.rejected(.unrecognized, status: 404)))
        let kind = AccountOperationKind<ChangePasswordOperation>(context: fixture.context)

        // Act
        let end = try await fixture.sendToEnd(
            AccountOperationPayload(ChangePasswordOperation(newPassword: Passphrase("new"), otherSessions: .keep)), through: kind)

        // Assert
        #expect(end == .failed(.notPermittedByServer))
        #expect(fixture.sender.requests.map(\.operation) == [.getAuthMetadata, .getCapabilities])
    }

    /// A fact that cannot be read leaves the question open: the step fails with the read's failure (retried by the
    /// engine as the request would be) and the request is not sent on a guess.
    @Test func unreadableFactsFailTheStepWithoutSending() async throws {
        // Arrange
        let fixture = try await OperationKindFixture.make(facts: FixedServerFacts.neverRecorded)
        fixture.sender.script(.getAuthMetadata, .failure(.connectivity(.noPath)))
        let kind = AccountOperationKind<AdministrativeContactOperation>(context: fixture.context)

        // Act
        let failure = await fixture.failure(of: AccountOperationPayload(.remove(medium: .email, address: "alice@example.org")), through: kind)

        // Assert
        #expect(failure == .classified(.connectivity))
        #expect(fixture.sender.requests.map(\.operation) == [.getAuthMetadata])
    }

    /// The new terminal reason survives the intent row: its stored JSON form reads back as itself.
    @Test func notPermittedByServerRoundTripsThroughItsStoredForm() throws {
        // Arrange
        let reason = TerminalReason.notPermittedByServer

        // Act
        let decoded = try TerminalReason(json: try JSONDocument.parse(reason.jsonValue().encoded()).root)

        // Assert
        #expect(decoded == .notPermittedByServer)
        #expect(String(decoding: reason.jsonValue().encoded(), as: UTF8.self) == #"["notPermittedByServer"]"#)
    }
}
