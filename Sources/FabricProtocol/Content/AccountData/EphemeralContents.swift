package import FabricCore
package import FabricJSON

/// The content of an `m.typing` ephemeral event.
package struct TypingContent: JSONCodable, Sendable, Hashable {
    /// The users currently typing.
    package var userIds: [UserId]
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A typing list.
    package init(userIds: [UserId], extensions: JSONObject = JSONObject()) {
        self.userIds = userIds
        self.extensions = extensions
    }

    /// Decodes the list; `user_ids` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        userIds = try fields.required("user_ids", as: [UserId].self)
        extensions = try fields.extensions()
    }

    /// Encodes the list.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("user_ids", userIds)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.presence` event (spec `presence.md`).
package struct PresenceContent: JSONCodable, Sendable, Hashable {
    /// The presence state.
    package var presence: PresenceState
    /// The user's avatar.
    package var avatarUrl: MxcUri?
    /// The user's display name.
    package var displayName: String?
    /// How long ago the user was last active, in milliseconds.
    package var lastActiveAgo: Int64?
    /// Whether the user is currently active.
    package var currentlyActive: Bool?
    /// The user's status message.
    package var statusMessage: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A presence update.
    package init(
        presence: PresenceState, avatarUrl: MxcUri? = nil, displayName: String? = nil, lastActiveAgo: Int64? = nil,
        currentlyActive: Bool? = nil, statusMessage: String? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.presence = presence
        self.avatarUrl = avatarUrl
        self.displayName = displayName
        self.lastActiveAgo = lastActiveAgo
        self.currentlyActive = currentlyActive
        self.statusMessage = statusMessage
        self.extensions = extensions
    }

    /// Decodes a presence update; `presence` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        presence = try fields.required("presence", as: PresenceState.self)
        avatarUrl = fields.lenient("avatar_url", as: MxcUri.self)
        displayName = fields.lenient("displayname", as: String.self)
        lastActiveAgo = fields.lenient("last_active_ago", as: Int64.self).map(WireNumber.milliseconds)
        currentlyActive = fields.lenient("currently_active", as: Bool.self)
        statusMessage = fields.lenient("status_msg", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the presence update.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("presence", presence)
        writer.writeIfPresent("avatar_url", avatarUrl)
        writer.writeIfPresent("displayname", displayName)
        writer.writeIfPresent("last_active_ago", lastActiveAgo)
        writer.writeIfPresent("currently_active", currentlyActive)
        writer.writeIfPresent("status_msg", statusMessage)
        return writer.finish(extensions: extensions)
    }
}

/// A user's presence state.
package enum PresenceState: OpenStringEnum {
    /// `online`.
    case online
    /// `offline`.
    case offline
    /// `unavailable`.
    case unavailable
    /// A state a later spec adds.
    case unknown(String)

    /// The known states.
    package static var knownCases: [PresenceState] { [.online, .offline, .unavailable] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .online: "online"
        case .offline: "offline"
        case .unavailable: "unavailable"
        case .unknown(let value): value
        }
    }
}
