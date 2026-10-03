package import FabricCore
package import FabricJSON

/// The `m.relates_to` object of a content: how this event relates to another (spec "Forming
/// relationships", `threading.md`, `rich_replies.md`, `event_annotations.md`).
///
/// `rel_type` and `event_id` are optional because a rich reply relates through `m.in_reply_to` alone.
/// This is the one decoder of `m.relates_to`: `RelatesTo`, the strict reading the relations index uses,
/// is derived from it, and `RelationType` is the one open `rel_type` enum for both.
package struct RelatesToContent: JSONCodable, Sendable, Hashable {
    /// The `rel_type`, when given.
    package var relationType: RelationType?
    /// The event this one relates to, when given.
    package var eventId: EventId?
    /// The annotation key (`m.annotation`), such as a reaction emoji.
    package var key: String?
    /// The rich-reply target, when this event replies.
    package var inReplyTo: InReplyTo?
    /// Whether the `m.in_reply_to` of a thread event is only a fallback for clients without threads.
    package var isFallingBack: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A relation.
    package init(
        relationType: RelationType? = nil,
        eventId: EventId? = nil,
        key: String? = nil,
        inReplyTo: InReplyTo? = nil,
        isFallingBack: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.relationType = relationType
        self.eventId = eventId
        self.key = key
        self.inReplyTo = inReplyTo
        self.isFallingBack = isFallingBack
        self.extensions = extensions
    }

    /// Decodes a relation; a mistyped optional member is left in the extensions.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        relationType = fields.lenient("rel_type", as: RelationType.self)
        eventId = fields.lenient("event_id", as: EventId.self)
        key = fields.lenient("key", as: String.self)
        inReplyTo = fields.lenient("m.in_reply_to", as: InReplyTo.self)
        isFallingBack = fields.lenient("is_falling_back", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the relation.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("rel_type", relationType)
        writer.writeIfPresent("event_id", eventId)
        writer.writeIfPresent("key", key)
        writer.writeIfPresent("m.in_reply_to", inReplyTo)
        writer.writeIfPresent("is_falling_back", isFallingBack)
        return writer.finish(extensions: extensions)
    }
}

/// The `m.in_reply_to` object of a rich reply.
package struct InReplyTo: JSONCodable, Sendable, Hashable {
    /// The event being replied to.
    package var eventId: EventId
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A reply target.
    package init(eventId: EventId, extensions: JSONObject = JSONObject()) {
        self.eventId = eventId
        self.extensions = extensions
    }

    /// Decodes a reply target.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        eventId = try fields.required("event_id", as: EventId.self)
        extensions = try fields.extensions()
    }

    /// Encodes the reply target.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("event_id", eventId)
        return writer.finish(extensions: extensions)
    }
}

/// A `rel_type`.
package enum RelationType: OpenStringEnum {
    /// `m.annotation`: a reaction.
    case annotation
    /// `m.reference`: a free-form reference, used by verification and polls.
    case reference
    /// `m.replace`: an edit.
    case replace
    /// `m.thread`: a thread message.
    case thread
    /// A relation type Fabric does not know.
    case unknown(String)

    /// The known relation types.
    package static var knownCases: [RelationType] { [.annotation, .reference, .replace, .thread] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .annotation: "m.annotation"
        case .reference: "m.reference"
        case .replace: "m.replace"
        case .thread: "m.thread"
        case .unknown(let value): value
        }
    }
}

/// The `m.mentions` object (spec `mentions.md`): the users and room a message intends to notify.
package struct MentionsContent: JSONCodable, Sendable, Hashable {
    /// The mentioned users; absent means none, and the difference is kept so the content re-encodes as sent.
    package var userIds: [UserId]?
    /// Whether the whole room is mentioned, when given and a boolean.
    package var room: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A mentions object.
    package init(userIds: [UserId]? = nil, room: Bool? = nil, extensions: JSONObject = JSONObject()) {
        self.userIds = userIds
        self.room = room
        self.extensions = extensions
    }

    /// Decodes a mentions object.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        userIds = try fields.optional("user_ids", as: [UserId].self)
        room = fields.lenient("room", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the mentions object.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("user_ids", userIds)
        writer.writeIfPresent("room", room)
        return writer.finish(extensions: extensions)
    }
}
