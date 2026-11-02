package import FabricCore
package import FabricJSON
package import FabricProtocol

/// What a homeserver can do for the signed-in user (`getCapabilities`): the nine capability kinds of
/// v1.19, each absent when the server does not mention it, and every other capability kept raw.
package struct ServerCapabilities: JSONCodable, Sendable, Equatable {
    /// `m.change_password`.
    package let changePassword: BooleanCapability?
    /// `m.forget_forced_upon_leave`.
    package let forgetForcedUponLeave: BooleanCapability?
    /// `m.room_versions`.
    package let roomVersions: RoomVersionsCapability?
    /// `m.set_displayname` (deprecated by `m.profile_fields`).
    package let setDisplayName: BooleanCapability?
    /// `m.set_avatar_url` (deprecated by `m.profile_fields`).
    package let setAvatarUrl: BooleanCapability?
    /// `m.3pid_changes`.
    package let threePidChanges: BooleanCapability?
    /// `m.get_login_token`.
    package let getLoginToken: BooleanCapability?
    /// `m.profile_fields`.
    package let profileFields: ProfileFieldsCapability?
    /// `m.account_moderation`.
    package let accountModeration: AccountModerationCapability?
    /// Capabilities the specification does not define, by their namespaced name, kept verbatim.
    package let custom: JSONObject
    /// Members of the response body besides `capabilities`.
    package let extensions: JSONObject

    /// Capabilities as a server would send them.
    package init(
        changePassword: BooleanCapability? = nil, forgetForcedUponLeave: BooleanCapability? = nil,
        roomVersions: RoomVersionsCapability? = nil, setDisplayName: BooleanCapability? = nil,
        setAvatarUrl: BooleanCapability? = nil, threePidChanges: BooleanCapability? = nil,
        getLoginToken: BooleanCapability? = nil, profileFields: ProfileFieldsCapability? = nil,
        accountModeration: AccountModerationCapability? = nil, custom: JSONObject = JSONObject(),
        extensions: JSONObject = JSONObject()
    ) {
        self.changePassword = changePassword
        self.forgetForcedUponLeave = forgetForcedUponLeave
        self.roomVersions = roomVersions
        self.setDisplayName = setDisplayName
        self.setAvatarUrl = setAvatarUrl
        self.threePidChanges = threePidChanges
        self.getLoginToken = getLoginToken
        self.profileFields = profileFields
        self.accountModeration = accountModeration
        self.custom = custom
        self.extensions = extensions
    }

    /// Decodes the body of `GET /capabilities`.
    package init(json: JSONView) throws(JSONDecodingError) {
        let capabilities = try json.member("capabilities")
        do {
            changePassword = try capabilities.decodeOptional(BooleanCapability.self, at: "m.change_password")
            forgetForcedUponLeave = try capabilities.decodeOptional(BooleanCapability.self, at: "m.forget_forced_upon_leave")
            roomVersions = try capabilities.decodeOptional(RoomVersionsCapability.self, at: "m.room_versions")
            setDisplayName = try capabilities.decodeOptional(BooleanCapability.self, at: "m.set_displayname")
            setAvatarUrl = try capabilities.decodeOptional(BooleanCapability.self, at: "m.set_avatar_url")
            threePidChanges = try capabilities.decodeOptional(BooleanCapability.self, at: "m.3pid_changes")
            getLoginToken = try capabilities.decodeOptional(BooleanCapability.self, at: "m.get_login_token")
            profileFields = try capabilities.decodeOptional(ProfileFieldsCapability.self, at: "m.profile_fields")
            accountModeration = try capabilities.decodeOptional(AccountModerationCapability.self, at: "m.account_moderation")
            custom = try capabilities.unmodelledMembers(except: Self.capabilityKeys)
        } catch {
            throw error.prefixed(with: .key("capabilities"))
        }
        extensions = try json.unmodelledMembers(except: ["capabilities"])
    }

    /// Encodes the body as `GET /capabilities` sends it.
    package func jsonValue() -> JSONValue {
        let known: [JSONObject.Member?] = [
            changePassword.map { JSONObject.Member(key: "m.change_password", value: $0.jsonValue()) },
            forgetForcedUponLeave.map { JSONObject.Member(key: "m.forget_forced_upon_leave", value: $0.jsonValue()) },
            roomVersions.map { JSONObject.Member(key: "m.room_versions", value: $0.jsonValue()) },
            setDisplayName.map { JSONObject.Member(key: "m.set_displayname", value: $0.jsonValue()) },
            setAvatarUrl.map { JSONObject.Member(key: "m.set_avatar_url", value: $0.jsonValue()) },
            threePidChanges.map { JSONObject.Member(key: "m.3pid_changes", value: $0.jsonValue()) },
            getLoginToken.map { JSONObject.Member(key: "m.get_login_token", value: $0.jsonValue()) },
            profileFields.map { JSONObject.Member(key: "m.profile_fields", value: $0.jsonValue()) },
            accountModeration.map { JSONObject.Member(key: "m.account_moderation", value: $0.jsonValue()) },
        ]
        let capabilities = JSONObject.assembled(known, extensions: custom)
        return JSONObject.assembled([JSONObject.Member(key: "capabilities", value: capabilities)], extensions: extensions)
    }

    /// The capability keys this model reads.
    private static let capabilityKeys: Set<JSONKey> = [
        "m.change_password", "m.forget_forced_upon_leave", "m.room_versions", "m.set_displayname",
        "m.set_avatar_url", "m.3pid_changes", "m.get_login_token", "m.profile_fields", "m.account_moderation",
    ]
}

/// A capability that is on or off.
package struct BooleanCapability: JSONCodable, Sendable, Equatable {
    /// Whether the user can use the capability.
    package let enabled: Bool
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// A capability.
    package init(enabled: Bool, extensions: JSONObject = JSONObject()) {
        self.enabled = enabled
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        enabled = try json.decode(Bool.self, at: "enabled")
        extensions = try json.unmodelledMembers(except: ["enabled"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled([JSONObject.Member(key: "enabled", value: .bool(enabled))], extensions: extensions)
    }
}

/// `m.room_versions`: the default room version and the versions the server can create.
package struct RoomVersionsCapability: JSONCodable, Sendable, Equatable {
    /// The version used when a client does not ask for one.
    package let defaultVersion: RoomVersionId
    /// The versions the server supports, by stability.
    package let available: JSONMap<RoomVersionStability>
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// A room-versions capability.
    package init(defaultVersion: RoomVersionId, available: JSONMap<RoomVersionStability>, extensions: JSONObject = JSONObject()) {
        self.defaultVersion = defaultVersion
        self.available = available
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        defaultVersion = try json.decode(RoomVersionId.self, at: "default")
        available = try json.decode(JSONMap<RoomVersionStability>.self, at: "available")
        extensions = try json.unmodelledMembers(except: ["default", "available"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "default", value: defaultVersion.jsonValue()),
                JSONObject.Member(key: "available", value: available.jsonValue()),
            ], extensions: extensions)
    }
}

/// The judgements `capabilities.yaml` and client-server `_index.md` "Room versions" ask of a client (the A31 repair):
/// "Any version not explicitly labelled as `stable` in the `available` versions is to be treated as `unstable`", and a
/// version the server lists, whatever its label, is one it can create, so an upgrade may target it. Versions compare by
/// their exact text, as room versions are opaque.
extension RoomVersionsCapability {
    /// Whether `available` labels `version` `stable`; an unlisted version, an `unstable` one and a label this build does
    /// not know all read as unstable.
    package func labelsStable(_ version: String) -> Bool {
        guard case .stable? = available.entries[JSONKey(version)] else {
            return false
        }
        return true
    }

    /// Whether `available` lists `version`, whatever its label.
    package func lists(_ version: String) -> Bool {
        available.entries[JSONKey(version)] != nil
    }

    /// The listed versions, in the byte order of their text, so every reader shows them in one order.
    package var listedVersions: [String] {
        available.entries.keys.sorted().map(\.rawValue)
    }
}

/// Whether the server recommends a room version.
package enum RoomVersionStability: OpenStringEnum {
    /// `stable`.
    case stable
    /// `unstable`.
    case unstable
    /// A stability this build does not know, kept verbatim.
    case unknown(String)

    /// Every case except `unknown`.
    package static var knownCases: [RoomVersionStability] { [.stable, .unstable] }

    /// The wire value of the case.
    package var wireValue: String {
        switch self {
        case .stable: "stable"
        case .unstable: "unstable"
        case .unknown(let value): value
        }
    }
}

/// `m.profile_fields`: which profile fields the user may set.
package struct ProfileFieldsCapability: JSONCodable, Sendable, Equatable {
    /// Whether the user may set any profile field beyond what `disallowed` forbids.
    package let enabled: Bool
    /// When present, the only fields the user may create, modify or delete.
    package let allowed: [String]?
    /// Fields the user may not set.
    package let disallowed: [String]?
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// A profile-fields capability.
    package init(enabled: Bool, allowed: [String]? = nil, disallowed: [String]? = nil, extensions: JSONObject = JSONObject()) {
        self.enabled = enabled
        self.allowed = allowed
        self.disallowed = disallowed
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        enabled = try json.decode(Bool.self, at: "enabled")
        allowed = try json.decodeOptional([String].self, at: "allowed")
        disallowed = try json.decodeOptional([String].self, at: "disallowed")
        extensions = try json.unmodelledMembers(except: ["enabled", "allowed", "disallowed"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "enabled", value: .bool(enabled)),
                allowed.map { JSONObject.Member(key: "allowed", value: $0.jsonValue()) },
                disallowed.map { JSONObject.Member(key: "disallowed", value: $0.jsonValue()) },
            ], extensions: extensions)
    }
}

/// `m.account_moderation`: which moderation actions the user may perform; an absent flag is `false`.
package struct AccountModerationCapability: JSONCodable, Sendable, Equatable {
    /// Whether the user may suspend users.
    package let suspend: Bool?
    /// Whether the user may lock users.
    package let lock: Bool?
    /// Members the specification does not define, kept verbatim.
    package let extensions: JSONObject

    /// An account-moderation capability.
    package init(suspend: Bool? = nil, lock: Bool? = nil, extensions: JSONObject = JSONObject()) {
        self.suspend = suspend
        self.lock = lock
        self.extensions = extensions
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        suspend = try json.decodeOptional(Bool.self, at: "suspend")
        lock = try json.decodeOptional(Bool.self, at: "lock")
        extensions = try json.unmodelledMembers(except: ["suspend", "lock"])
    }

    /// Encodes the object.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                suspend.map { JSONObject.Member(key: "suspend", value: .bool($0)) },
                lock.map { JSONObject.Member(key: "lock", value: .bool($0)) },
            ], extensions: extensions)
    }
}
