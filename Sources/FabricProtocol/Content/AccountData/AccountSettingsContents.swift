package import FabricJSON

/// The content of an `m.recent_emoji` account-data event (spec `recent_emoji.md`).
package struct RecentEmojiContent: JSONCodable, Sendable, Hashable {
    /// The emoji, most used first.
    package var recentEmoji: [RecentEmoji]
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A recent-emoji list.
    package init(recentEmoji: [RecentEmoji], extensions: JSONObject = JSONObject()) {
        self.recentEmoji = recentEmoji
        self.extensions = extensions
    }

    /// Decodes the list; `recent_emoji` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        recentEmoji = try fields.required("recent_emoji", as: [RecentEmoji].self)
        extensions = try fields.extensions()
    }

    /// Encodes the list.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("recent_emoji", recentEmoji)
        return writer.finish(extensions: extensions)
    }
}

/// One entry of the recent-emoji list.
package struct RecentEmoji: JSONCodable, Sendable, Hashable {
    /// The emoji.
    package var emoji: String
    /// How often the emoji was used.
    package var total: Int64
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An entry.
    package init(emoji: String, total: Int64, extensions: JSONObject = JSONObject()) {
        self.emoji = emoji
        self.total = total
        self.extensions = extensions
    }

    /// Decodes an entry; both members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        emoji = try fields.required("emoji", as: String.self)
        total = try fields.required("total", as: Int64.self)
        extensions = try fields.extensions()
    }

    /// Encodes the entry.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("emoji", emoji)
        writer.write("total", total)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.image_pack.rooms` account-data event: which rooms' image packs the user enabled.
///
/// The `rooms` object (room ID to state key to an object the spec leaves empty) is merged as a shared
/// document (DC 13.3), which works on JSON, so it is kept as received.
package struct ImagePackRoomsContent: JSONCodable, Sendable, Hashable {
    /// The enabled packs: an object of room ID to an object of state key to an empty object.
    package var rooms: JSONObject
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An enabled-packs list.
    package init(rooms: JSONObject, extensions: JSONObject = JSONObject()) {
        self.rooms = rooms
        self.extensions = extensions
    }

    /// Decodes the list; `rooms` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        rooms = try fields.required("rooms", as: JSONObject.self)
        extensions = try fields.extensions()
    }

    /// Encodes the list.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("rooms", rooms)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.invite_permission_config` account-data event (spec `invite_permission.md`).
package struct InvitePermissionConfigContent: JSONCodable, Sendable, Hashable {
    /// What to do with invites; absent means the server's and the ignore list's rules apply.
    package var defaultAction: InviteDefaultAction?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An invite-permission config.
    package init(defaultAction: InviteDefaultAction? = nil, extensions: JSONObject = JSONObject()) {
        self.defaultAction = defaultAction
        self.extensions = extensions
    }

    /// Decodes the config.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        defaultAction = fields.lenient("default_action", as: InviteDefaultAction.self)
        extensions = try fields.extensions()
    }

    /// Encodes the config.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("default_action", defaultAction)
        return writer.finish(extensions: extensions)
    }
}

/// A `default_action` of the invite-permission config.
package enum InviteDefaultAction: OpenStringEnum {
    /// `block`: reject every invite.
    case block
    /// An action a later spec adds.
    case unknown(String)

    /// The known actions.
    package static var knownCases: [InviteDefaultAction] { [.block] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .block: "block"
        case .unknown(let value): value
        }
    }
}

/// The content of an `m.accepted_terms` account-data event.
package struct AcceptedTermsContent: JSONCodable, Sendable, Hashable {
    /// The URLs of the accepted policy documents.
    package var accepted: [String]?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An accepted-terms list.
    package init(accepted: [String]? = nil, extensions: JSONObject = JSONObject()) {
        self.accepted = accepted
        self.extensions = extensions
    }

    /// Decodes the list.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        accepted = fields.lenient("accepted", as: [String].self)
        extensions = try fields.extensions()
    }

    /// Encodes the list.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("accepted", accepted)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.identity_server` account-data event (client-server-api "Identity server account data"), which
/// tells three cases apart: the key absent (the client uses its default), `null` (the user wants no identity server, and
/// every identity feature is off) and a URL text (that server).
package struct IdentityServerContent: JSONCodable, Sendable, Hashable {
    /// What `base_url` says.
    package var setting: IdentityServerSetting
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An identity-server setting.
    package init(setting: IdentityServerSetting, extensions: JSONObject = JSONObject()) {
        self.setting = setting
        self.extensions = extensions
    }

    /// Decodes the setting: no `base_url` is `.unset`, `null` is `.disabled`, a string is `.server`, and any other
    /// value is `.malformed`, kept so it encodes back unchanged.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        if let member = fields.member("base_url") {
            fields.take("base_url")
            switch member.kind {
            case .null: setting = .disabled
            case .string: setting = .server(try member.string())
            case .boolean, .number, .array, .object: setting = .malformed(try member.value())
            }
        } else {
            setting = .unset
        }
        extensions = try fields.extensions()
    }

    /// Encodes the setting: `.unset` writes no `base_url`, `.disabled` writes `"base_url": null`.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        switch setting {
        case .unset: break
        case .disabled: writer.write("base_url", JSONValue.null)
        case .server(let text): writer.write("base_url", text)
        case .malformed(let value): writer.write("base_url", value)
        }
        return writer.finish(extensions: extensions)
    }
}

/// The `base_url` of `m.identity_server`.
package enum IdentityServerSetting: Sendable, Hashable {
    /// No `base_url`: the client SHOULD use its default ("If the `base_url` is missing ... the client SHOULD use
    /// whichever default value it normally would").
    case unset
    /// `"base_url": null`: "MUST be treated as though the user does not want to use an identity server, disabling all
    /// related functionality".
    case disabled
    /// A URL text, validated by whoever uses it.
    case server(String)
    /// A value of another JSON type, which names no server.
    case malformed(JSONValue)
}

/// The content of an `m.key_backup` account-data event.
package struct KeyBackupContent: JSONCodable, Sendable, Hashable {
    /// Whether the user wants key backup enabled.
    package var enabled: Bool
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A key-backup preference.
    package init(enabled: Bool, extensions: JSONObject = JSONObject()) {
        self.enabled = enabled
        self.extensions = extensions
    }

    /// Decodes the preference; `enabled` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        enabled = try fields.required("enabled", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the preference.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("enabled", enabled)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.push_rules` account-data event.
///
/// The rule set is the push-rule data model's to decode (W1.1, `push_ruleset.yaml`); here it is kept as
/// received so the event round-trips and the model can decode it from the same bytes.
package struct PushRulesContent: JSONCodable, Sendable, Hashable {
    /// The `global` rule set as received.
    package var global: JSONValue?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A rule-set event.
    package init(global: JSONValue? = nil, extensions: JSONObject = JSONObject()) {
        self.global = global
        self.extensions = extensions
    }

    /// Decodes the event.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        global = fields.lenient("global", as: JSONValue.self)
        extensions = try fields.extensions()
    }

    /// Encodes the event.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("global", global)
        return writer.finish(extensions: extensions)
    }
}

/// The content of a `m.dummy` to-device event: nothing but whatever the sender added.
package struct DummyContent: JSONCodable, Sendable, Hashable {
    /// Members of the content, kept verbatim.
    package var extensions: JSONObject

    /// A dummy content.
    package init(extensions: JSONObject = JSONObject()) {
        self.extensions = extensions
    }

    /// Decodes the content.
    package init(json: JSONView) throws(JSONDecodingError) {
        extensions = try ContentFields(json).extensions()
    }

    /// Encodes the content.
    package func jsonValue() -> JSONValue {
        .object(extensions)
    }
}
