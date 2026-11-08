package import FabricCore
package import FabricJSON

/// The content of an `m.room.name` state event.
package struct RoomNameContent: JSONCodable, Sendable, Hashable {
    /// The room name; empty or absent means the room has none.
    package var name: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A room name.
    package init(name: String, extensions: JSONObject = JSONObject()) {
        self.name = name
        self.extensions = extensions
    }

    /// Decodes a room name; a missing `name` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        name = try fields.required("name", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the room name.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("name", name)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.room.topic` state event.
package struct RoomTopicContent: JSONCodable, Sendable, Hashable {
    /// The plain-text topic.
    package var topic: String
    /// The `m.topic` block with alternative renderings, when given and well formed.
    package var richTopic: TopicBlock?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A topic.
    package init(topic: String, richTopic: TopicBlock? = nil, extensions: JSONObject = JSONObject()) {
        self.topic = topic
        self.richTopic = richTopic
        self.extensions = extensions
    }

    /// Decodes a topic; a missing `topic` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        topic = try fields.required("topic", as: String.self)
        richTopic = fields.lenient("m.topic", as: TopicBlock.self)
        extensions = try fields.extensions()
    }

    /// The plain-text topic as the spec ranks its renderings (`m.room.topic`): the body of the first `text/plain`
    /// rendering of `m.topic` (a rendering without a MIME type is `text/plain`), else `topic`. Server search matches
    /// either (`search.md`), so a result shows this text.
    package var plainText: String {
        richTopic?.text?.first { ($0.mimeType ?? "text/plain") == "text/plain" }?.body ?? topic
    }

    /// Encodes the topic.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("topic", topic)
        writer.writeIfPresent("m.topic", richTopic)
        return writer.finish(extensions: extensions)
    }
}

/// The `m.topic` object: the topic in several MIME types.
package struct TopicBlock: JSONCodable, Sendable, Hashable {
    /// The `m.text` renderings, most preferred first.
    package var text: [TextContentBlock]?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A topic block.
    package init(text: [TextContentBlock]? = nil, extensions: JSONObject = JSONObject()) {
        self.text = text
        self.extensions = extensions
    }

    /// Decodes a topic block.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        text = fields.lenient("m.text", as: [TextContentBlock].self)
        extensions = try fields.extensions()
    }

    /// Encodes the topic block.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("m.text", text)
        return writer.finish(extensions: extensions)
    }
}

/// One rendering of a text in a given MIME type (spec `m_text_content_block.yaml`).
package struct TextContentBlock: JSONCodable, Sendable, Hashable {
    /// The MIME type; `text/plain` when absent.
    package var mimeType: String?
    /// The text.
    package var body: String
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A rendering.
    package init(mimeType: String? = nil, body: String, extensions: JSONObject = JSONObject()) {
        self.mimeType = mimeType
        self.body = body
        self.extensions = extensions
    }

    /// Decodes a rendering; a missing `body` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        mimeType = fields.lenient("mimetype", as: String.self)
        body = try fields.required("body", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the rendering.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("mimetype", mimeType)
        writer.write("body", body)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.room.avatar` state event.
package struct RoomAvatarContent: JSONCodable, Sendable, Hashable {
    /// The `mxc://` URI of the avatar; absent means the room has none.
    package var url: MxcUri?
    /// The declared image metadata, when given and well formed.
    package var info: MediaInfo?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An avatar.
    package init(url: MxcUri? = nil, info: MediaInfo? = nil, extensions: JSONObject = JSONObject()) {
        self.url = url
        self.info = info
        self.extensions = extensions
    }

    /// Decodes an avatar.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        url = fields.lenient("url", as: MxcUri.self)
        info = fields.lenient("info", as: MediaInfo.self)
        extensions = try fields.extensions()
    }

    /// Encodes the avatar.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("url", url)
        writer.writeIfPresent("info", info)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.room.canonical_alias` state event.
package struct CanonicalAliasContent: JSONCodable, Sendable, Hashable {
    /// The canonical alias; absent or `null` means none.
    package var alias: RoomAlias?
    /// The other published aliases.
    package var altAliases: [RoomAlias]?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A canonical alias.
    package init(alias: RoomAlias? = nil, altAliases: [RoomAlias]? = nil, extensions: JSONObject = JSONObject()) {
        self.alias = alias
        self.altAliases = altAliases
        self.extensions = extensions
    }

    /// Decodes a canonical alias.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        alias = fields.lenient("alias", as: RoomAlias.self)
        altAliases = fields.lenient("alt_aliases", as: [RoomAlias].self)
        extensions = try fields.extensions()
    }

    /// Encodes the canonical alias.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("alias", alias)
        writer.writeIfPresent("alt_aliases", altAliases)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.room.pinned_events` state event.
package struct PinnedEventsContent: JSONCodable, Sendable, Hashable {
    /// The pinned events, in display order.
    package var pinned: [EventId]
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A pinned list.
    package init(pinned: [EventId], extensions: JSONObject = JSONObject()) {
        self.pinned = pinned
        self.extensions = extensions
    }

    /// Decodes a pinned list; a missing `pinned`, or one that is not an array, fails the item. An entry that is not an
    /// event ID is skipped (the spec leaves it to clients to decide which pins are displayable), so one malformed entry
    /// never hides the room's other pins. The shared-document merge edits the raw list and keeps such entries (DC 13.3).
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        pinned = try fields.required("pinned", as: PinnedEntries.self).events
        extensions = try fields.extensions()
    }

    /// The pins as a reader lists them (`m.room.pinned_events.yaml`: "the order of the pinned events is guaranteed and
    /// based upon the order supplied in the event"): `pinned` in its order, a later copy of an event already listed
    /// dropped.
    package var displayOrder: [EventId] {
        var seen = Set<EventId>()
        return pinned.filter { seen.insert($0).inserted }
    }

    /// Encodes the pinned list.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("pinned", pinned)
        return writer.finish(extensions: extensions)
    }
}

/// The `pinned` array of `m.room.pinned_events` read entry by entry: the event IDs among its entries, in order.
private struct PinnedEntries: JSONDecodable {
    /// The entries that are event IDs.
    let events: [EventId]

    /// Decodes an array, skipping entries that are not event IDs; anything but an array fails.
    init(json: JSONView) throws(JSONDecodingError) {
        events = try json.elements().compactMap { try? EventId(json: $0) }
    }
}

/// The content of an `m.room.tombstone` state event (spec `room_upgrades.md`).
package struct TombstoneContent: JSONCodable, Sendable, Hashable {
    /// A human-readable message about the upgrade.
    package var body: String
    /// The room that replaces this one.
    package var replacementRoom: RoomId
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A tombstone.
    package init(body: String, replacementRoom: RoomId, extensions: JSONObject = JSONObject()) {
        self.body = body
        self.replacementRoom = replacementRoom
        self.extensions = extensions
    }

    /// Decodes a tombstone; both members are required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        body = try fields.required("body", as: String.self)
        replacementRoom = try fields.required("replacement_room", as: RoomId.self)
        extensions = try fields.extensions()
    }

    /// Encodes the tombstone.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("body", body)
        writer.write("replacement_room", replacementRoom)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.room.server_acl` state event (spec `server_acls.md`).
package struct ServerACLContent: JSONCodable, Sendable, Hashable {
    /// Whether IP literals are allowed as server names; `true` when absent.
    package var allowIPLiterals: Bool?
    /// The allowed server-name globs.
    package var allow: [String]?
    /// The denied server-name globs.
    package var deny: [String]?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A server ACL.
    package init(
        allowIPLiterals: Bool? = nil, allow: [String]? = nil, deny: [String]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.allowIPLiterals = allowIPLiterals
        self.allow = allow
        self.deny = deny
        self.extensions = extensions
    }

    /// Decodes a server ACL leniently (`m.room.server_acl.yaml` gives every member a default, so no member can make the
    /// event unreadable): a mistyped member is left in the extensions verbatim and counts as absent, which
    /// `ServerACLDisplay` reads as the schema's default (`allow_ip_literals` true, `allow` and `deny` empty). A list
    /// with entries that are not strings keeps its string entries, and the list as written stays in the extensions, so
    /// one bad entry never erases the list and encoding writes the original back once.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        allowIPLiterals = fields.lenient("allow_ip_literals", as: Bool.self)
        allow = fields.lenient("allow", as: [String].self)
        deny = fields.lenient("deny", as: [String].self)
        extensions = try fields.extensions()
        allow = allow ?? Self.strings(of: extensions["allow"])
        deny = deny ?? Self.strings(of: extensions["deny"])
    }

    /// The string entries of a list kept verbatim; nil for a member that is absent or not a list.
    private static func strings(of value: JSONValue?) -> [String]? {
        guard case .array(let entries)? = value else {
            return nil
        }
        return entries.compactMap { entry in
            guard case .string(let text) = entry else {
                return nil
            }
            return text
        }
    }

    /// Encodes the server ACL; a list kept verbatim in the extensions is written from there, never twice.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("allow_ip_literals", allowIPLiterals)
        if extensions["allow"] == nil {
            writer.writeIfPresent("allow", allow)
        }
        if extensions["deny"] == nil {
            writer.writeIfPresent("deny", deny)
        }
        return writer.finish(extensions: extensions)
    }
}
