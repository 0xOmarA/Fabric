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
/// management goes to the server's page (`client-server-api/_index.md`, "OAuth 2.0 aware clients"; DESIGN 3.24.1,
/// 3.30.5, CR-W14-25, CR-W14-27): changing the password and the contact details open `org.matrix.profile`, or the page
/// itself when the server does not list it; deactivation is a link only when the page lists
/// `org.matrix.account_deactivate`; signing another device out deep-links the first listed of
/// `org.matrix.device_delete` and `org.matrix.device_view` (both with the device's ID) and `org.matrix.devices_list`;
/// signing out everywhere is never offered, since no account-management action signs out every session. Without a
/// listed action, or on a server that publishes no page, these are withheld, and nothing is ever sent natively. Profile
/// edits and server administration are not account management and follow their capabilities alone.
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
    /// The first specification version whose `POST /account/deactivate` takes `erase` (`account_deactivation.yaml`,
    /// `x-addedInMatrixVersion` 1.10).
    package static let erasureVersion = MatrixVersion(major: 1, minor: 10)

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

    /// Binding or unbinding one of the account's addresses at an identity server (`POST /account/3pid/bind` and
    /// `/unbind`, endpoints of the Admin Contact Information API): `m.3pid_changes` decides on every server, OAuth or not
    /// (an OAuth-aware client MUST honour it, and the account page offers no binding), absent meaning allowed
    /// (DESIGN 3.24.1, the find-me checkboxes).
    package var contactBinding: AccountActionRoute {
        guard capabilities.isAnswered else {
            return .unknown
        }
        return capabilities.value?.threePidChanges?.enabled == false ? .unavailable(.capability(.threePidChanges)) : .native
    }

    /// Deactivating the account: native on a legacy server. On an OAuth server the client MUST refer the user to the
    /// account page (`account_deactivation.yaml`): a link with `org.matrix.account_deactivate` when the page lists that
    /// action, and otherwise withheld (`accountManagementPage`), since the page itself is what Manage Account… opens and
    /// its help sentence then names deactivation (DESIGN 3.30.5); `noAccountManagementPage` without a page.
    package var deactivation: AccountActionRoute {
        listed(.accountDeactivate, legacy: .native)
    }

    /// Whether a deactivation may ask the server to erase the user's content: `erase` exists from v1.10, so an older
    /// server is never sent it (DESIGN 3.24.1: the "Also erase my messages" checkbox needs v1.10).
    package var deactivationErasure: ErasureOffer {
        guard versions.isAnswered else {
            return .unknown
        }
        return versions.value?.advertises(atLeast: Self.erasureVersion) == true ? .offered : .notOffered(.specVersion(Self.erasureVersion))
    }

    /// Whether the server forgets a room with the account's leave, kick or ban itself (`client-server-api`
    /// "`m.forget_forced_upon_leave` capability", v1.18): true only where `/capabilities` answered with it `enabled`.
    /// Absent, `enabled` false, or not known (never read, every read failed, a guest's token) is false, the default the
    /// specification gives clients, so Forget stays offered on a server whose answer Fabric has not got (DESIGN.md
    /// 3.4.5).
    package var forgetsOnLeave: Bool {
        capabilities.value?.forgetForcedUponLeave?.enabled == true
    }

    /// Signing out every session (`POST /logout/all`): native on a legacy server. On an OAuth server it is never
    /// offered, whatever the page lists (CR-W14-25): no account-management action signs out every session, and the page
    /// owns the user's sessions there, so the request is withheld (`accountManagementPage`, or `noAccountManagementPage`
    /// without a page).
    package var signOutEverywhere: AccountActionRoute {
        guard authMetadata.isAnswered else {
            return .unknown
        }
        guard let metadata = authMetadata.value else {
            return .native
        }
        return AccountManagementPage(metadata) == nil ? .unavailable(.noAccountManagementPage) : .unavailable(.accountManagementPage)
    }

    /// Signing out `device`, another device of the user, as the sessions list offers it: native on a legacy server; on
    /// an OAuth server, which the client MUST NOT ask to delete devices (`device_management.yaml`), a deep link to the
    /// first action the account page lists among `org.matrix.device_delete` (with `device_id`), `org.matrix.device_view`
    /// (with `device_id`) and `org.matrix.devices_list` (DESIGN 3.24.3, CR-W14-27); withheld when it lists none of them
    /// or publishes no page.
    package func deviceSignOut(of device: DeviceId) -> DeviceSignOutRoute {
        guard authMetadata.isAnswered else {
            return .unknown
        }
        guard let metadata = authMetadata.value else {
            return .native
        }
        guard let page = AccountManagementPage(metadata) else {
            return .unavailable(.noAccountManagementPage)
        }
        for action in DevicePageAction.allCases {
            if let url = page.listedURL(for: action.accountAction, device: action.carriesDevice ? device : nil) {
                return .accountPage(DevicePageLink(action: action, url: url))
            }
        }
        return .unavailable(.accountManagementPage)
    }

    /// Signing out `device` as a request sees it (`DeleteDevicesOperation`): native only where `deviceSignOut(of:)` is,
    /// so an OAuth server is never sent a deletion.
    package func signOut(otherDevice device: DeviceId) -> AccountActionRoute {
        switch deviceSignOut(of: device) {
        case .native: .native
        case .accountPage(let link): .accountManagement(link.url)
        case .unavailable(let refusal): .unavailable(refusal)
        case .unknown: .unknown
        }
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

    /// The route of an account-management action: the page's `action` on an OAuth server (the page itself when it does
    /// not list `action`), otherwise what `legacy` says.
    private func managed(on action: AccountManagementAction, legacy: LegacyRoute) -> AccountActionRoute {
        guard authMetadata.isAnswered else {
            return .unknown
        }
        if let metadata = authMetadata.value {
            guard let page = AccountManagementPage(metadata) else {
                return .unavailable(.noAccountManagementPage)
            }
            return .accountManagement(page.url(for: action, device: nil))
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

    /// The route of an account-management action that is offered on an OAuth server only when the page lists it: the
    /// link with `action` then, otherwise withheld; what `legacy` says on a legacy server.
    private func listed(_ action: AccountManagementAction, legacy: LegacyRoute) -> AccountActionRoute {
        guard authMetadata.isAnswered else {
            return .unknown
        }
        guard let metadata = authMetadata.value else {
            return managed(on: action, legacy: legacy)
        }
        guard let page = AccountManagementPage(metadata) else {
            return .unavailable(.noAccountManagementPage)
        }
        guard let url = page.listedURL(for: action, device: nil) else {
            return .unavailable(.accountManagementPage)
        }
        return .accountManagement(url)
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

/// Whether a deactivation may carry `erase` (`account_deactivation.yaml`, v1.10).
package enum ErasureOffer: Sendable, Equatable {
    /// The server advertises v1.10 or later: the user may ask it to erase their content.
    case offered
    /// The server does not take `erase`, for this reason: nothing asks it to erase, and no `erase` is sent.
    case notOffered(ServerRefusal)
    /// The server's versions were never read.
    case unknown
}

/// Where signing out another device leads, as the sessions list offers it.
package enum DeviceSignOutRoute: Sendable, Equatable {
    /// Fabric's own confirmation and authentication send the deletion (a legacy server).
    case native
    /// The account page of an OAuth server, deep-linked with the first action it lists.
    case accountPage(DevicePageLink)
    /// Not offered, for this reason: an OAuth server whose page lists no device action (`accountManagementPage`) or that
    /// publishes no page (`noAccountManagementPage`).
    case unavailable(ServerRefusal)
    /// Whether the server uses the OAuth 2.0 API was never read: nothing is offered or sent until it is.
    case unknown
}

/// A deep link into the account page about one device: what the button says it does, and where it leads.
package struct DevicePageLink: Sendable, Equatable {
    /// The action the link carries.
    package let action: DevicePageAction
    /// The page with `action` (and `device_id` where the action takes one).
    package let url: URL

    /// A link of `action` to `url`.
    package init(action: DevicePageAction, url: URL) {
        self.action = action
        self.url = url
    }
}

/// The account-page actions a device's link can carry, in the order the first listed one is chosen (DESIGN 3.24.3).
package enum DevicePageAction: Sendable, Equatable, CaseIterable {
    /// `org.matrix.device_delete` with `device_id`: "Sign Out…".
    case signOut
    /// `org.matrix.device_view` with `device_id`: "Show Device…".
    case showDevice
    /// `org.matrix.devices_list`: "Show Devices…".
    case showDevices

    /// The action's value in `account_management_actions_supported`.
    var accountAction: AccountManagementAction {
        switch self {
        case .signOut: .deviceDelete
        case .showDevice: .deviceView
        case .showDevices: .devicesList
        }
    }

    /// Whether the link names the device (`device_id`).
    var carriesDevice: Bool {
        switch self {
        case .signOut, .showDevice: true
        case .showDevices: false
        }
    }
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
        listedURL(for: action, device: device) ?? base
    }

    /// The link for `action`, with `device` when the action is about one; none when the server does not list `action`
    /// or a parameter cannot be encoded.
    func listedURL(for action: AccountManagementAction, device: DeviceId?) -> URL? {
        guard supported.contains(action), var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            return nil
        }
        var parameters = [Self.parameter("action", action.wireValue)]
        if let device {
            parameters.append(Self.parameter("device_id", device.rawValue))
        }
        let added = parameters.compactMap { $0 }
        guard added.count == parameters.count else {
            return nil
        }
        let existing = components.percentEncodedQuery.map { $0.isEmpty ? [] : [$0] } ?? []
        components.percentEncodedQuery = (existing + added).joined(separator: "&")
        return components.url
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
