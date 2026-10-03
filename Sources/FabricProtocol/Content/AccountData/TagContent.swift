package import FabricJSON

/// The content of an `m.tag` account-data event.
package struct TagContent: JSONCodable, Sendable, Hashable {
    /// The tags of the room, in the order the event lists them.
    package var tags: [RoomTag]?
    /// Members of the event other than `tags`, kept verbatim.
    package var extensions: JSONObject

    /// A tag set.
    package init(tags: [RoomTag]? = nil, extensions: JSONObject = JSONObject()) {
        self.tags = tags
        self.extensions = extensions
    }

    /// Decodes the tag set.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        guard let view = fields.member("tags"), view.kind == .object else {
            tags = nil
            extensions = try fields.extensions()
            return
        }
        var decoded: [RoomTag] = []
        for member in try view.members() {
            do {
                decoded.append(try RoomTag(name: TagName(wireValue: member.key.rawValue), json: member.value))
            } catch {
                throw error.prefixed(with: .key(member.key)).prefixed(with: .key("tags"))
            }
        }
        tags = decoded
        fields.take("tags")
        extensions = try fields.extensions()
    }

    /// Encodes the tag set.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        if let tags {
            let members = tags.map { JSONObject.Member(key: JSONKey($0.name.wireValue), value: $0.jsonValue()) }
            writer.write("tags", JSONValue.object(JSONObject(members: members)))
        }
        return writer.finish(extensions: extensions)
    }
}

/// One tag of a room.
package struct RoomTag: Sendable, Hashable {
    /// The tag name.
    package var name: TagName
    /// The position among the rooms with this tag, a number from 0 to 1, as written.
    package var order: JSONNumber?
    /// Members of the tag object other than `order`, kept verbatim.
    package var extensions: JSONObject

    /// A tag.
    package init(name: TagName, order: JSONNumber? = nil, extensions: JSONObject = JSONObject()) {
        self.name = name
        self.order = order
        self.extensions = extensions
    }

    /// Decodes the tag object stored under `name`.
    package init(name: TagName, json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        self.name = name
        order = fields.member("order").flatMap { try? $0.number() }
        if order != nil {
            fields.take("order")
        }
        extensions = try fields.extensions()
    }

    /// Encodes the tag object without its name, which is the key it is stored under.
    package func jsonValue() -> JSONValue {
        var members: [JSONObject.Member] = []
        if let order {
            members.append(JSONObject.Member(key: "order", value: .number(order)))
        }
        let rest = extensions.members.filter { $0.key != "order" }
        return .object(JSONObject(members: members + rest))
    }

    /// The order as a floating-point number, when given.
    package var orderValue: Double? {
        order?.double()
    }
}

/// A room tag name.
package enum TagName: OpenStringEnum {
    /// `m.favourite`.
    case favourite
    /// `m.lowpriority`.
    case lowPriority
    /// `m.server_notice`.
    case serverNotice
    /// A tag Fabric does not know, such as a user tag `u.work`.
    case unknown(String)

    /// The known tags.
    package static var knownCases: [TagName] { [.favourite, .lowPriority, .serverNotice] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .favourite: "m.favourite"
        case .lowPriority: "m.lowpriority"
        case .serverNotice: "m.server_notice"
        case .unknown(let value): value
        }
    }
}
