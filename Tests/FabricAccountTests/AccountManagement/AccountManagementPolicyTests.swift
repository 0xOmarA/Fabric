import FabricAPI
import FabricAccount
import FabricCore
import Foundation
import Testing

/// The account-management policy over the server's facts (owner decision 15, EI 1.34; `_index.md` capabilities
/// `m.change_password`, `m.3pid_changes`, `m.profile_fields`, `m.set_displayname`, `m.set_avatar_url`,
/// `m.account_moderation`, and "OAuth 2.0 aware clients"): each test fails for a policy that ignores the capability,
/// version or metadata it names.
struct AccountManagementPolicyTests {
    /// `m.profile_fields` with `enabled: false` manages every field, even one its `allowed` list names.
    @Test func profileFieldsDisabledManagesEveryField() {
        // Arrange
        let policy = ServerFactsExamples.policy(
            capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: false, allowed: ["displayname"])))

        // Act
        let answers = ["displayname", "avatar_url", "m.tz"].map(policy.profileField)

        // Assert
        #expect(answers == Array(repeating: .managedByServer(.capability(.profileFields)), count: 3))
    }

    /// `allowed` names the only editable fields and `disallowed` is then ignored: `allowed: [avatar_url]` with
    /// `disallowed: [avatar_url]` leaves `avatar_url` editable and manages `displayname`.
    @Test func profileFieldsAllowedListIgnoresDisallowed() {
        // Arrange
        let policy = ServerFactsExamples.policy(
            capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, allowed: ["avatar_url"], disallowed: ["avatar_url"])))

        // Act
        let avatar = policy.profileField("avatar_url")
        let name = policy.profileField("displayname")

        // Assert
        #expect(avatar == .editable(.offered))
        #expect(name == .managedByServer(.capability(.profileFields)))
    }

    /// Without `allowed`, `disallowed` manages exactly the fields it lists.
    @Test func profileFieldsDisallowedListManagesOnlyThoseFields() {
        // Arrange
        let policy = ServerFactsExamples.policy(
            capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["avatar_url"])))

        // Act
        let answers = ["avatar_url", "displayname", "m.tz"].map(policy.profileField)

        // Assert
        #expect(answers == [.managedByServer(.capability(.profileFields)), .editable(.offered), .editable(.offered)])
    }

    /// A v1.16 server that lists no profile capability lets the user change and remove every field, custom ones too.
    @Test func absentProfileFieldsOnV116ServerAllowsEveryFieldAndRemoval() {
        // Arrange
        let policy = ServerFactsExamples.policy(versions: ["v1.15", "v1.16"])

        // Act
        let answers = ["displayname", "avatar_url", "m.tz", "org.example.pronouns"].map(policy.profileField)

        // Assert
        #expect(answers == Array(repeating: .editable(.offered), count: 4))
    }

    /// Before v1.16 and without `m.profile_fields`: `m.set_displayname: false` manages the display name, an absent
    /// `m.set_avatar_url` leaves the avatar editable, `m.tz` has no endpoint (managed, naming v1.16), and nothing can be
    /// removed.
    @Test func absentProfileFieldsBeforeV116FallsBackToLegacyFlags() {
        // Arrange
        let policy = ServerFactsExamples.policy(versions: ["v1.12", "v1.15"], capabilities: ServerCapabilities(setDisplayName: BooleanCapability(enabled: false)))

        // Act
        let name = policy.profileField("displayname")
        let avatar = policy.profileField("avatar_url")
        let zone = policy.profileField("m.tz")

        // Assert
        #expect(name == .managedByServer(.capability(.setDisplayName)))
        #expect(avatar == .editable(.notOffered))
        #expect(zone == .managedByServer(.specVersion(MatrixVersion(major: 1, minor: 16))))
    }

    /// On a v1.16 server that lists the deprecated flags without `m.profile_fields`, they still decide their field:
    /// `m.set_avatar_url: false` manages the avatar while other fields stay editable.
    @Test func legacyAvatarFlagStillDecidesOnAV116ServerWithoutProfileFields() {
        // Arrange
        let policy = ServerFactsExamples.policy(capabilities: ServerCapabilities(setAvatarUrl: BooleanCapability(enabled: false)))

        // Act
        let answers = ["avatar_url", "displayname", "m.tz"].map(policy.profileField)

        // Assert
        #expect(answers == [.managedByServer(.capability(.setAvatarUrl)), .editable(.offered), .editable(.offered)])
    }

    /// `m.profile_fields` wins over the deprecated flags when both are listed and disagree.
    @Test func profileFieldsCapabilityWinsOverLegacyFlags() {
        // Arrange
        let policy = ServerFactsExamples.policy(
            capabilities: ServerCapabilities(
                setDisplayName: BooleanCapability(enabled: false), setAvatarUrl: BooleanCapability(enabled: true),
                profileFields: ProfileFieldsCapability(enabled: true, allowed: ["displayname"])))

        // Act
        let name = policy.profileField("displayname")
        let avatar = policy.profileField("avatar_url")

        // Assert
        #expect(name == .editable(.offered))
        #expect(avatar == .managedByServer(.capability(.profileFields)))
    }

    /// `m.change_password: false` makes the change unavailable with its reason, which the settings say to the user.
    @Test func changePasswordDisabledIsUnavailableWithItsReason() {
        // Arrange
        let policy = ServerFactsExamples.policy(capabilities: ServerCapabilities(changePassword: BooleanCapability(enabled: false)))

        // Act
        let route = policy.passwordChange

        // Assert
        #expect(route == .unavailable(.capability(.changePassword)))
    }

    /// Without `m.change_password` the change is possible (the spec's default), as with `enabled: true`.
    @Test func absentChangePasswordIsNative() {
        // Arrange
        let absent = ServerFactsExamples.policy()
        let enabled = ServerFactsExamples.policy(capabilities: ServerCapabilities(changePassword: BooleanCapability(enabled: true)))

        // Act
        let routes = [absent.passwordChange, enabled.passwordChange]

        // Assert
        #expect(routes == [.native, .native])
    }

    /// `m.3pid_changes: false` offers no adding or removing of contacts; absent, they are native.
    @Test func threePidChangesDisabledOffersNoContactChanges() {
        // Arrange
        let disabled = ServerFactsExamples.policy(capabilities: ServerCapabilities(threePidChanges: BooleanCapability(enabled: false)))
        let absent = ServerFactsExamples.policy()

        // Act
        let routes = [disabled.contactChanges, absent.contactChanges]

        // Assert
        #expect(routes == [.unavailable(.capability(.threePidChanges)), .native])
    }

    /// An OAuth server links deactivation to its page's `org.matrix.account_deactivate` when it lists it, keeping the
    /// page's own query; the password and contacts open its profile; signing out everywhere is withheld, the device list
    /// it lists notwithstanding (CR-W14-25), whatever the legacy capabilities say.
    @Test func oauthServerLinksListedDeactivationAndNeverOffersSignOutEverywhere() throws {
        // Arrange
        let metadata = try ServerFactsExamples.oauth(
            page: "https://account.example.org/manage?client=fabric", actions: [.accountDeactivate, .profile, .devicesList, .deviceDelete])
        let policy = ServerFactsExamples.policy(capabilities: ServerCapabilities(changePassword: BooleanCapability(enabled: true)), metadata: metadata)
        let page = "https://account.example.org/manage?client=fabric&action="

        // Act
        let routes = [policy.deactivation, policy.passwordChange, policy.contactChanges, policy.signOutEverywhere]

        // Assert
        #expect(
            routes == [
                .accountManagement(try #require(URL(string: page + "org.matrix.account_deactivate"))),
                .accountManagement(try #require(URL(string: page + "org.matrix.profile"))),
                .accountManagement(try #require(URL(string: page + "org.matrix.profile"))),
                .unavailable(.accountManagementPage),
            ])
    }

    /// Signing out another device on an OAuth server deep links `org.matrix.device_delete` with the device's ID,
    /// percent-encoded so a `+`, `/`, `&` or `=` in it reaches the page as itself.
    @Test func oauthServerSignsOutAnotherDeviceThroughDeviceDeleteWithItsId() throws {
        // Arrange
        let metadata = try ServerFactsExamples.oauth(page: "https://account.example.org/", actions: [.deviceDelete])
        let policy = ServerFactsExamples.policy(metadata: metadata)
        let device = try DeviceId("AB+C/D&E=F G")

        // Act
        let route = policy.signOut(otherDevice: device)

        // Assert
        let expected = try #require(URL(string: "https://account.example.org/?action=org.matrix.device_delete&device_id=AB%2BC%2FD%26E%3DF%20G"))
        #expect(route == .accountManagement(expected))
    }

    /// An OAuth server without an account page (or with one that is not a web address) offers none of the account
    /// actions, and never the native ones, even when its legacy capabilities allow them; profile edits stay native.
    @Test func oauthServerWithoutAccountPageOffersNoNativeAccountActions() throws {
        // Arrange
        let capabilities = ServerCapabilities(changePassword: BooleanCapability(enabled: true), threePidChanges: BooleanCapability(enabled: true))
        let missing = ServerFactsExamples.policy(capabilities: capabilities, metadata: try ServerFactsExamples.oauth(page: nil))
        let unusable = ServerFactsExamples.policy(capabilities: capabilities, metadata: try ServerFactsExamples.oauth(page: "mailto:admin@example.org"))
        let device = try DeviceId("OLDLAPTOP")

        // Act
        let routes = [missing, unusable].flatMap { policy in
            [policy.passwordChange, policy.contactChanges, policy.deactivation, policy.signOutEverywhere, policy.signOut(otherDevice: device)]
        }
        let name = missing.profileField("displayname")

        // Assert
        #expect(routes == Array(repeating: .unavailable(.noAccountManagementPage), count: 10))
        #expect(name == .editable(.offered))
    }

    /// A profile action the server does not list opens the page itself, without `action`; deactivation and a device's
    /// sign-out it does not list are withheld instead (DESIGN 3.24.3, 3.30.5: Manage Account… is that page), so neither
    /// is offered as a second link to the same page.
    @Test func unlistedProfileActionOpensThePageWhileUnlistedDeviceAndDeactivationActionsAreWithheld() throws {
        // Arrange
        let metadata = try ServerFactsExamples.oauth(page: "https://account.example.org/manage", actions: [.crossSigningReset])
        let policy = ServerFactsExamples.policy(metadata: metadata)
        let base = try #require(URL(string: "https://account.example.org/manage"))
        let device = try DeviceId("OLDLAPTOP")

        // Act
        let password = policy.passwordChange
        let withheld = [policy.deactivation, policy.signOut(otherDevice: device)]
        let deviceRoute = policy.deviceSignOut(of: device)

        // Assert
        #expect(password == .accountManagement(base))
        #expect(withheld == [.unavailable(.accountManagementPage), .unavailable(.accountManagementPage)])
        #expect(deviceRoute == .unavailable(.accountManagementPage))
    }

    /// A device's link on an OAuth server is the first listed of `org.matrix.device_delete`, `org.matrix.device_view`
    /// (both with `device_id`) and `org.matrix.devices_list`, whatever order the server lists them in; with none listed,
    /// or no list at all, there is no link; a legacy server signs out natively.
    @Test(arguments: DeviceLinkCase.table)
    func deviceLinkUsesTheFirstListedDeviceAction(_ example: DeviceLinkCase) throws {
        // Arrange
        let metadata: Knowledge<AuthServerMetadata> =
            switch example.server {
            case .legacy: .confirmedAbsent
            case .oauth(let actions): try ServerFactsExamples.oauth(page: "https://account.example.org/manage", actions: actions)
            }
        let policy = ServerFactsExamples.policy(metadata: metadata)

        // Act
        let route = policy.deviceSignOut(of: try DeviceId("ABC"))

        // Assert
        #expect(route == example.expected)
    }

    /// `erase` is offered only by a server that advertises v1.10 or later (`account_deactivation.yaml`), and is
    /// unknown until the versions were read.
    @Test func contentErasureIsOfferedFromV110() {
        // Arrange
        let modern = ServerFactsExamples.policy(versions: ["v1.9", "v1.10"])
        let older = ServerFactsExamples.policy(versions: ["r0.6.1", "v1.9"])
        let unread = AccountManagementPolicy(versions: .unknown(.notYetLoaded), capabilities: .known(ServerCapabilities()), authMetadata: .confirmedAbsent)

        // Act
        let offers = [modern.deactivationErasure, older.deactivationErasure, unread.deactivationErasure]

        // Assert
        #expect(offers == [.offered, .notOffered(.specVersion(MatrixVersion(major: 1, minor: 10))), .unknown])
    }

    /// Facts never read answer `unknown`, never a guess: everything on a store without facts; on a legacy server whose
    /// capabilities were never read, what they decide (password, contacts, profile, moderation) but not deactivation,
    /// which needs only the authentication API.
    @Test func unknownFactsAnswerUnknown() throws {
        // Arrange
        let nothing = AccountManagementPolicy.unknown
        let legacyOnly = AccountManagementPolicy(
            versions: ServerFactsExamples.versions(["v1.16"]), capabilities: .unknown(.notYetLoaded), authMetadata: .confirmedAbsent)
        let noVersions = AccountManagementPolicy(versions: .unavailable(.denied), capabilities: .known(ServerCapabilities()), authMetadata: .confirmedAbsent)
        let device = try DeviceId("OLDLAPTOP")

        // Act
        let unknownRoutes = [
            nothing.passwordChange, nothing.contactChanges, nothing.deactivation, nothing.signOutEverywhere, nothing.signOut(otherDevice: device),
            nothing.moderation(.lock), legacyOnly.passwordChange, legacyOnly.contactChanges, legacyOnly.moderation(.suspend),
        ]
        let unknownFields = [nothing.profileField("displayname"), legacyOnly.profileField("displayname"), noVersions.profileField("m.tz")]

        // Assert
        #expect(unknownRoutes == Array(repeating: .unknown, count: 9))
        #expect(unknownFields == [.unknown, .unknown, .unknown])
        #expect(legacyOnly.deactivation == .native)
        #expect(nothing.unansweredFacts == [.versions, .capabilities, .authMetadata])
        #expect(legacyOnly.unansweredFacts == [.capabilities])
    }

    /// The spec's defaults for every account capability, as one table (`_index.md` 2828-3051, `capabilities.yaml`,
    /// `admin.yaml`): an absent `m.3pid_changes` or `m.change_password` allows, `enabled: false` refuses; the profile
    /// lists in the spec's order; the deprecated flags only without `m.profile_fields`; everything absent allows
    /// everything; and `m.account_moderation` absent (or a flag absent) refuses, each action on its own flag.
    @Test(arguments: PermissionCase.table)
    func accountPermissionsFollowTheSpecDefaults(_ example: PermissionCase) {
        // Arrange
        let policy = ServerFactsExamples.policy(capabilities: example.capabilities)

        // Act
        let answer = PermissionAnswers(policy)

        // Assert
        #expect(answer == example.expected, "\(example.name)")
    }
}

/// One row of the spec-defaults table: the capabilities and the answers they must give.
struct PermissionCase: Sendable, CustomTestStringConvertible {
    /// The row's name.
    let name: String
    /// The capabilities listed.
    let capabilities: ServerCapabilities
    /// The answers.
    let expected: PermissionAnswers

    /// For the test report.
    var testDescription: String { name }

    /// Every row.
    static let table: [PermissionCase] = [
        PermissionCase(name: "everything absent", capabilities: ServerCapabilities(), expected: .allowingAll),
        PermissionCase(
            name: "3pid_changes disabled", capabilities: ServerCapabilities(threePidChanges: BooleanCapability(enabled: false)),
            expected: PermissionAnswers.allowingAll.with(threePids: .unavailable(.capability(.threePidChanges)))),
        PermissionCase(
            name: "3pid_changes enabled", capabilities: ServerCapabilities(threePidChanges: BooleanCapability(enabled: true)), expected: .allowingAll),
        PermissionCase(
            name: "change_password disabled", capabilities: ServerCapabilities(changePassword: BooleanCapability(enabled: false)),
            expected: PermissionAnswers.allowingAll.with(password: .unavailable(.capability(.changePassword)))),
        PermissionCase(
            name: "profile_fields disabled", capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: false)),
            expected: PermissionAnswers.allowingAll.with(
                name: .managedByServer(.capability(.profileFields)), avatar: .managedByServer(.capability(.profileFields)))),
        PermissionCase(
            name: "profile_fields allowed displayname",
            capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, allowed: ["displayname"])),
            expected: PermissionAnswers.allowingAll.with(avatar: .managedByServer(.capability(.profileFields)))),
        PermissionCase(
            name: "profile_fields disallowed avatar_url",
            capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, disallowed: ["avatar_url"])),
            expected: PermissionAnswers.allowingAll.with(avatar: .managedByServer(.capability(.profileFields)))),
        PermissionCase(
            name: "profile_fields allowed and disallowed",
            capabilities: ServerCapabilities(profileFields: ProfileFieldsCapability(enabled: true, allowed: ["displayname"], disallowed: ["displayname"])),
            expected: PermissionAnswers.allowingAll.with(avatar: .managedByServer(.capability(.profileFields)))),
        PermissionCase(
            name: "profile_fields absent, set_avatar_url disabled", capabilities: ServerCapabilities(setAvatarUrl: BooleanCapability(enabled: false)),
            expected: PermissionAnswers.allowingAll.with(avatar: .managedByServer(.capability(.setAvatarUrl)))),
        PermissionCase(
            name: "account_moderation lock only",
            capabilities: ServerCapabilities(accountModeration: AccountModerationCapability(suspend: false, lock: true)),
            expected: PermissionAnswers.allowingAll.with(lock: .native)),
        PermissionCase(
            name: "account_moderation both", capabilities: ServerCapabilities(accountModeration: AccountModerationCapability(suspend: true, lock: true)),
            expected: PermissionAnswers.allowingAll.with(lock: .native, suspend: .native)),
        PermissionCase(
            name: "account_moderation without flags", capabilities: ServerCapabilities(accountModeration: AccountModerationCapability()),
            expected: .allowingAll),
    ]
}

/// The answers of one policy the table compares.
struct PermissionAnswers: Sendable, Equatable {
    /// `contactChanges`.
    var threePids: AccountActionRoute
    /// `passwordChange`.
    var password: AccountActionRoute
    /// `profileField("displayname")`.
    var name: FieldEditability
    /// `profileField("avatar_url")`.
    var avatar: FieldEditability
    /// `moderation(.lock)`.
    var lock: AccountActionRoute
    /// `moderation(.suspend)`.
    var suspend: AccountActionRoute

    /// The answers of `policy`.
    init(_ policy: AccountManagementPolicy) {
        threePids = policy.contactChanges
        password = policy.passwordChange
        name = policy.profileField("displayname")
        avatar = policy.profileField("avatar_url")
        lock = policy.moderation(.lock)
        suspend = policy.moderation(.suspend)
    }

    /// Answers of the given parts.
    private init(
        threePids: AccountActionRoute, password: AccountActionRoute, name: FieldEditability, avatar: FieldEditability, lock: AccountActionRoute,
        suspend: AccountActionRoute
    ) {
        self.threePids = threePids
        self.password = password
        self.name = name
        self.avatar = avatar
        self.lock = lock
        self.suspend = suspend
    }

    /// What a v1.16 server listing no account capability answers: everything allowed but moderation.
    static let allowingAll = PermissionAnswers(
        threePids: .native, password: .native, name: .editable(.offered), avatar: .editable(.offered),
        lock: .unavailable(.capability(.accountModeration)), suspend: .unavailable(.capability(.accountModeration)))

    /// These answers with the given ones replaced.
    func with(
        threePids: AccountActionRoute? = nil, password: AccountActionRoute? = nil, name: FieldEditability? = nil, avatar: FieldEditability? = nil,
        lock: AccountActionRoute? = nil, suspend: AccountActionRoute? = nil
    ) -> PermissionAnswers {
        PermissionAnswers(
            threePids: threePids ?? self.threePids, password: password ?? self.password, name: name ?? self.name, avatar: avatar ?? self.avatar,
            lock: lock ?? self.lock, suspend: suspend ?? self.suspend)
    }
}

/// One server of `deviceLinkUsesTheFirstListedDeviceAction`: what it is and the route it gives device `ABC`.
struct DeviceLinkCase: Sendable, CustomTestStringConvertible {
    /// A legacy server, or an OAuth one whose page at `https://account.example.org/manage` lists these actions (none:
    /// no `account_management_actions_supported`).
    enum Server: Sendable {
        /// No `/auth_metadata`.
        case legacy
        /// `/auth_metadata` with the account page listing these actions.
        case oauth([AccountManagementAction]?)
    }

    /// The case's name.
    let name: String
    /// The server.
    let server: Server
    /// The route for device `ABC`.
    let expected: DeviceSignOutRoute

    /// The name.
    var testDescription: String { name }

    /// The page's link with `query`.
    private static func link(_ action: DevicePageAction, _ query: String) -> DeviceSignOutRoute {
        guard let url = URL(string: "https://account.example.org/manage?" + query) else {
            return .unknown
        }
        return .accountPage(DevicePageLink(action: action, url: url))
    }

    /// Every case.
    static let table: [DeviceLinkCase] = [
        DeviceLinkCase(name: "legacy", server: .legacy, expected: .native),
        DeviceLinkCase(
            name: "all three, listed last first", server: .oauth([.devicesList, .deviceView, .deviceDelete]),
            expected: link(.signOut, "action=org.matrix.device_delete&device_id=ABC")),
        DeviceLinkCase(
            name: "view and list", server: .oauth([.devicesList, .deviceView]), expected: link(.showDevice, "action=org.matrix.device_view&device_id=ABC")),
        DeviceLinkCase(name: "list only", server: .oauth([.profile, .devicesList]), expected: link(.showDevices, "action=org.matrix.devices_list")),
        DeviceLinkCase(name: "none listed", server: .oauth([.profile, .accountDeactivate]), expected: .unavailable(.accountManagementPage)),
        DeviceLinkCase(name: "no list", server: .oauth(nil), expected: .unavailable(.accountManagementPage)),
    ]
}
