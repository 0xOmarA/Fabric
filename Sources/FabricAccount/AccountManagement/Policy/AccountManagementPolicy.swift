package import FabricAPI
package import FabricCore
package import Foundation

/// What the account's server lets the user do with their own account (owner decision 15, EI 1.34 "Account
/// management policy", ES 1.4.5): one pure value over the stored server facts that decides, for each account action,
/// whether Fabric offers it natively, sends the user to the OAuth 2.0 account-management page, or does not offer it, and
/// which profile fields the user may change.
///
/// It reads `/versions`, `/capabilities` (`m.change_password`, `m.3pid_changes`, `m.profile_fields` with the deprecated
/// `m.set_displayname` and `m.set_avatar_url`, `m.account_moderation`) and `/auth_metadata`, as `ServerFactsJob` stored
/// them. A fact that was never read answers `unknown`, never a guess: `ServerAccountPermissions` reads the server once
/// then, and the account operations withhold their request while the answer stays unknown.
///
/// The server uses the OAuth 2.0 API when its `/auth_metadata` is known (an answer, not a 404). Then account
/// management goes to the server's page (`client-server-api/_index.md`, "OAuth 2.0 aware clients"): changing the
/// password and the contact details open `org.matrix.profile`, deactivation `org.matrix.account_deactivate`, signing
/// another device out `org.matrix.device_delete` with its ID, and signing out everywhere `org.matrix.devices_list`; an
/// action the server does not list opens the page itself, and a server that publishes no page offers none of these
/// actions. Profile edits and server administration are not account management and follow their capabilities alone.
///
/// ```swift
/// let policy = AccountManagementPolicy(facts)
/// if case .editable(let removal) = policy.profileField("m.tz") { showTimeZoneToggle(removal) }
/// ```
package struct AccountManagementPolicy: Sendable, Equatable {
    /// `/versions`.
    private let versions: FactReading<SupportedVersions>
    /// `/capabilities`.
    private let capabilities: FactReading<ServerCapabilities>
    /// `/auth_metadata`.
    private let authMetadata: FactReading<AuthServerMetadata>

    /// The first specification version with `m.profile_fields`, custom profile fields and `DELETE /profile/{userId}/{keyName}`.
    package static let profileFieldsVersion = MatrixVersion(major: 1, minor: 16)

    /// The policy of the three facts as the server-facts row holds them.
    package init(versions: Knowledge<SupportedVersions>, capabilities: Knowledge<ServerCapabilities>, authMetadata: Knowledge<AuthServerMetadata>) {
        self.versions = FactReading(versions)
        self.capabilities = FactReading(capabilities)
        self.authMetadata = FactReading(authMetadata)
    }

    /// The policy of the account's persisted facts.
    package init(_ facts: ServerFacts) {
        self.init(versions: facts.versions, capabilities: facts.capabilities, authMetadata: facts.authMetadata)
    }

    /// The policy of a store that never recorded facts: every answer is unknown.
    package static let unknown = AccountManagementPolicy(
        versions: .unknown(.notYetLoaded), capabilities: .unknown(.notYetLoaded), authMetadata: .unknown(.notYetLoaded))

    /// Whether the user may set the profile field `key`, and remove it (`profile.yaml`; `_index.md`, `m.profile_fields`).
    ///
    /// `m.profile_fields`, when the server lists it, decides alone: `enabled: false` manages every field; `allowed` names
    /// the only editable fields (`disallowed` is then ignored); otherwise `disallowed` names the managed ones. Without
    /// it, `displayname` and `avatar_url` follow the deprecated `m.set_displayname` and `m.set_avatar_url` (absent means
    /// editable; a v1.16 server that forbids one must still list it false), and every other field is editable on a server
    /// that advertises v1.16 and managed before it, where only those two fields had endpoints. Removing a field
    /// (`DELETE`) needs v1.16 too.
    package func profileField(_ key: String) -> FieldEditability {
        guard capabilities.isAnswered, versions.isAnswered else {
            return .unknown
        }
        let server = capabilities.value
        let modern = versions.value?.advertises(atLeast: Self.profileFieldsVersion) ?? false
        let removal: FieldRemoval = modern ? .offered : .notOffered
        if let fields = server?.profileFields {
            return Self.listed(key, in: fields) ? .editable(removal) : .managedByServer(.capability(.profileFields))
        }
        switch key {
        case "displayname":
            return server?.setDisplayName?.enabled == false ? .managedByServer(.capability(.setDisplayName)) : .editable(removal)
        case "avatar_url":
            return server?.setAvatarUrl?.enabled == false ? .managedByServer(.capability(.setAvatarUrl)) : .editable(removal)
        default:
            return modern ? .editable(removal) : .managedByServer(.specVersion(Self.profileFieldsVersion))
        }
    }

    /// Changing the password: on a legacy server `m.change_password` decides (absent means possible, `enabled: false`
    /// is said to the user); on an OAuth server the account page's profile.
    package var passwordChange: AccountActionRoute {
        managed(on: .profile, legacy: .capability(.changePassword, \.changePassword))
    }

    /// Adding or removing an email address or phone number of the account (`administrative_contact.yaml` add and
    /// delete): on a legacy server `m.3pid_changes` decides (absent means allowed); on an OAuth server the account
    /// page's profile. Binding to an identity server is not a change of the account's contacts and is not decided here.
    package var contactChanges: AccountActionRoute {
        managed(on: .profile, legacy: .capability(.threePidChanges, \.threePidChanges))
    }

    /// Deactivating the account: native on a legacy server, the account page's `org.matrix.account_deactivate` on an
    /// OAuth server, which the client MUST refer the user to.
    package var deactivation: AccountActionRoute {
        managed(on: .accountDeactivate, legacy: .native)
    }

    /// Signing out every session (`POST /logout/all`): native on a legacy server, the account page's device list on an
    /// OAuth server.
    package var signOutEverywhere: AccountActionRoute {
        managed(on: .devicesList, legacy: .native)
    }

    /// Signing out `device`, another device of the user: native on a legacy server, the account page's
    /// `org.matrix.device_delete` with `device_id` on an OAuth server, which the client MUST deep link to.
    package func signOut(otherDevice device: DeviceId) -> AccountActionRoute {
        managed(on: .deviceDelete, device: device, legacy: .native)
    }

    /// Locking or suspending another user (`admin.yaml`): only when `m.account_moderation` grants that action; the
    /// capability is omitted when neither is granted, and an absent flag is false.
    package func moderation(_ action: ModerationKind) -> AccountActionRoute {
        guard capabilities.isAnswered else {
            return .unknown
        }
        let moderation = capabilities.value?.accountModeration
        let granted: Bool? =
            switch action {
            case .lock: moderation?.lock
            case .suspend: moderation?.suspend
            }
        return granted == true ? .native : .unavailable(.capability(.accountModeration))
    }

    /// The facts this policy has no answer from, which `ServerAccountPermissions` reads from the server.
    package var unansweredFacts: Set<AccountServerFact> {
        var missing: Set<AccountServerFact> = []
        if !versions.isAnswered {
            missing.insert(.versions)
        }
        if !capabilities.isAnswered {
            missing.insert(.capabilities)
        }
        if !authMetadata.isAnswered {
            missing.insert(.authMetadata)
        }
        return missing
    }

    /// This policy as a guest's token reads it: `guest_access.md` lists no `GET /capabilities`, so a guest never gets
    /// the server's answer and the specification's defaults for capabilities the server does not list apply (EI 1.36;
    /// `ServerFactsJob` reads no capabilities for a guest either). An answer already stored stays as it is.
    package func readByGuest() -> AccountManagementPolicy {
        AccountManagementPolicy(versions: versions, capabilities: capabilities.isAnswered ? capabilities : .absent, authMetadata: authMetadata)
    }

    /// This policy with the facts it had no answer from taken from `fetched`; a fact it already knew stays as it was.
    package func filling(from fetched: AccountManagementPolicy) -> AccountManagementPolicy {
        AccountManagementPolicy(
            versions: versions.isAnswered ? versions : fetched.versions,
            capabilities: capabilities.isAnswered ? capabilities : fetched.capabilities,
            authMetadata: authMetadata.isAnswered ? authMetadata : fetched.authMetadata)
    }

    /// A policy of its readings.
    private init(versions: FactReading<SupportedVersions>, capabilities: FactReading<ServerCapabilities>, authMetadata: FactReading<AuthServerMetadata>) {
        self.versions = versions
        self.capabilities = capabilities
        self.authMetadata = authMetadata
    }

    /// The route of an account-management action: the page's `action` (and `device`) on an OAuth server, otherwise
    /// what `legacy` says.
    private func managed(on action: AccountManagementAction, device: DeviceId? = nil, legacy: LegacyRoute) -> AccountActionRoute {
        guard authMetadata.isAnswered else {
            return .unknown
        }
        if let metadata = authMetadata.value {
            guard let page = AccountManagementPage(metadata) else {
                return .unavailable(.noAccountManagementPage)
            }
            return .accountManagement(page.url(for: action, device: device))
        }
        switch legacy {
        case .native:
            return .native
        case .capability(let capability, let flag):
            guard capabilities.isAnswered else {
                return .unknown
            }
            return capabilities.value?[keyPath: flag]?.enabled == false ? .unavailable(.capability(capability)) : .native
        }
    }

    /// Whether `m.profile_fields` lets the user change `key`.
    private static func listed(_ key: String, in fields: ProfileFieldsCapability) -> Bool {
        guard fields.enabled else {
            return false
        }
        if let allowed = fields.allowed {
            return allowed.contains(key)
        }
        return !(fields.disallowed ?? []).contains(key)
    }
}

/// How a legacy (non-OAuth) server decides an account action.
private enum LegacyRoute {
    /// The action has no capability: always native.
    case native
    /// The boolean capability `capability`, read at `flag`, decides: absent or enabled is native.
    case capability(AccountCapability, KeyPath<ServerCapabilities, BooleanCapability?>)
}

/// The profile keys Fabric edits for the user (`profile.yaml`; `m.tz` from v1.16).
package enum ProfileKey {
    /// `displayname`.
    package static let displayName = "displayname"
    /// `avatar_url`, an `mxc://` URI.
    package static let avatarURL = "avatar_url"
    /// `m.tz`, an IANA time zone name.
    package static let timeZone = "m.tz"
}

/// Whether the user may change one profile field.
package enum FieldEditability: Sendable, Equatable {
    /// The user may set it, and remove it when `FieldRemoval` offers that.
    case editable(FieldRemoval)
    /// The server manages it, for this reason: Fabric offers no change.
    case managedByServer(ServerRefusal)
    /// The facts that decide it were never read.
    case unknown
}

/// Whether an editable profile field can be removed (`DELETE /profile/{userId}/{keyName}`, v1.16).
package enum FieldRemoval: Sendable, Equatable {
    /// The server advertises v1.16 or later.
    case offered
    /// The server advertises only earlier versions, which have no removal.
    case notOffered
}

/// Where an account action leads.
package enum AccountActionRoute: Sendable, Equatable {
    /// Fabric's own sheet sends the request.
    case native
    /// Not offered, for this reason (said to the user where the spec asks for it, as for `m.change_password`).
    case unavailable(ServerRefusal)
    /// The server's OAuth 2.0 account-management page, at this link.
    case accountManagement(URL)
    /// The facts that decide it were never read.
    case unknown
}

/// Why the account's server does not let Fabric make a request.
package enum ServerRefusal: Sendable, Equatable {
    /// This capability of `GET /capabilities` withholds it.
    case capability(AccountCapability)
    /// The server does not advertise this specification version, which added the endpoint.
    case specVersion(MatrixVersion)
    /// The server uses the OAuth 2.0 API, so the action belongs on its account-management page.
    case accountManagementPage
    /// The server uses the OAuth 2.0 API and publishes no usable account-management page.
    case noAccountManagementPage
}

/// The account capabilities of `GET /capabilities` the policy reads.
package enum AccountCapability: Sendable, Hashable, CaseIterable {
    /// `m.change_password`.
    case changePassword
    /// `m.3pid_changes`.
    case threePidChanges
    /// `m.profile_fields`.
    case profileFields
    /// `m.set_displayname` (deprecated by `m.profile_fields`).
    case setDisplayName
    /// `m.set_avatar_url` (deprecated by `m.profile_fields`).
    case setAvatarUrl
    /// `m.account_moderation`.
    case accountModeration

    /// The capability's name in `GET /capabilities`.
    package var wireName: String {
        switch self {
        case .changePassword: "m.change_password"
        case .threePidChanges: "m.3pid_changes"
        case .profileFields: "m.profile_fields"
        case .setDisplayName: "m.set_displayname"
        case .setAvatarUrl: "m.set_avatar_url"
        case .accountModeration: "m.account_moderation"
        }
    }
}

/// A server-administration action on another user (`admin.yaml`).
package enum ModerationKind: Sendable, Hashable {
    /// `PUT /admin/lock/{userId}`.
    case lock
    /// `PUT /admin/suspend/{userId}`.
    case suspend
}

/// One of the server facts the policy reads.
package enum AccountServerFact: Sendable, Hashable, CaseIterable {
    /// `GET /versions`.
    case versions
    /// `GET /capabilities`.
    case capabilities
    /// `GET /auth_metadata`.
    case authMetadata
}

/// One fact as the policy reads it: answered (a value, or the server said it has none) or not.
private enum FactReading<Value: Sendable & Equatable>: Sendable, Equatable {
    /// The server answered with this value.
    case present(Value)
    /// The server answered that it has none (`confirmedAbsent`).
    case absent
    /// Never read, or the source could not answer.
    case unknown

    /// The reading of a stored fact.
    init(_ knowledge: Knowledge<Value>) {
        switch knowledge {
        case .known(let value): self = .present(value)
        case .confirmedAbsent: self = .absent
        case .unknown, .unavailable: self = .unknown
        }
    }

    /// Whether the server answered (with a value or with none).
    var isAnswered: Bool {
        switch self {
        case .present, .absent: true
        case .unknown: false
        }
    }

    /// The value the server answered with; none when it has none or was never read (`isAnswered` tells them apart).
    var value: Value? {
        switch self {
        case .present(let value): value
        case .absent, .unknown: nil
        }
    }
}

/// The links into an OAuth server's account-management page (`_index.md`, "Account management URL discovery"): the page
/// with `action` and, for a device action, `device_id`, both percent-encoded as query components. An action the server
/// does not list among `account_management_actions_supported` opens the page itself.
struct AccountManagementPage: Sendable, Equatable {
    /// The page the server published.
    private let base: URL
    /// The actions the server lists.
    private let supported: [AccountManagementAction]

    /// The query characters left as they are: RFC 3986's unreserved set, so `+`, `&`, `=` and `/` in a device ID are
    /// encoded and the page reads the ID it was given.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// The page of `metadata`, or none when the server publishes no `http(s)` page.
    init?(_ metadata: AuthServerMetadata) {
        guard let text = metadata.accountManagementURI, let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? "") else {
            return nil
        }
        base = url
        supported = metadata.accountManagementActionsSupported ?? []
    }

    /// The link for `action`, with `device` when the action is about one; the page itself when the server does not list
    /// `action` or a parameter cannot be encoded.
    func url(for action: AccountManagementAction, device: DeviceId?) -> URL {
        guard supported.contains(action), var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return base
        }
        var parameters = [Self.parameter("action", action.wireValue)]
        if let device {
            parameters.append(Self.parameter("device_id", device.rawValue))
        }
        let added = parameters.compactMap { $0 }
        guard added.count == parameters.count else {
            return base
        }
        let existing = components.percentEncodedQuery.map { $0.isEmpty ? [] : [$0] } ?? []
        components.percentEncodedQuery = (existing + added).joined(separator: "&")
        return components.url ?? base
    }

    /// `name=value` with both percent-encoded, or none when the text cannot be encoded.
    private static func parameter(_ name: String, _ value: String) -> String? {
        guard let name = name.addingPercentEncoding(withAllowedCharacters: unreserved),
            let value = value.addingPercentEncoding(withAllowedCharacters: unreserved)
        else {
            return nil
        }
        return name + "=" + value
    }
}
