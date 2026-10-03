package import FabricJSON

/// A JSON object defined by the specification (PushRulesetEntry).
package struct PushRulesetEntry: JSONCodable, Equatable {
    /// The content member.
    package let content: [PushRuleEntry]?

    /// The override member.
    package let override: [PushRuleEntry]?

    /// The room member.
    package let room: [PushRuleEntry]?

    /// The sender member.
    package let sender: [PushRuleEntry]?

    /// The underride member.
    package let underride: [PushRuleEntry]?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        content: [PushRuleEntry]? = nil,
        override: [PushRuleEntry]? = nil,
        room: [PushRuleEntry]? = nil,
        sender: [PushRuleEntry]? = nil,
        underride: [PushRuleEntry]? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.content = content
        self.override = override
        self.room = room
        self.sender = sender
        self.underride = underride
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        content = try json.decodeOptional([PushRuleEntry].self, at: "content")
        override = try json.decodeOptional([PushRuleEntry].self, at: "override")
        room = try json.decodeOptional([PushRuleEntry].self, at: "room")
        sender = try json.decodeOptional([PushRuleEntry].self, at: "sender")
        underride = try json.decodeOptional([PushRuleEntry].self, at: "underride")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                content.map { JSONObject.Member(key: "content", value: $0.jsonValue()) },
                override.map { JSONObject.Member(key: "override", value: $0.jsonValue()) },
                room.map { JSONObject.Member(key: "room", value: $0.jsonValue()) },
                sender.map { JSONObject.Member(key: "sender", value: $0.jsonValue()) },
                underride.map { JSONObject.Member(key: "underride", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["content", "override", "room", "sender", "underride"]
}
