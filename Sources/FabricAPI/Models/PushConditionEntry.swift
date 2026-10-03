package import FabricJSON

/// A JSON object defined by the specification (PushConditionEntry).
package struct PushConditionEntry: JSONCodable, Equatable {
    /// The kind of condition to apply. See conditions for more information on the allowed kinds and how they
    /// work.
    package let kind: String

    /// Required for event_match, event_property_is and event_property_contains conditions. The dot-separated
    /// field of the event to match.
    package let key: String?

    /// Required for event_match conditions. The glob-style pattern to match against.
    package let pattern: String?

    /// Required for room_member_count conditions. A decimal integer optionally prefixed by one of, ==, <, >,
    /// >= or <=. A prefix of < matches rooms where the member count is strictly less than the given number
    /// and so forth. If no prefix is present, this parameter defaults to ==.
    package let `is`: String?

    /// Required for event_property_is and event_property_contains conditions. A non-compound canonical JSON
    /// value to match against.
    package let value: JSONValue?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        kind: String,
        key: String? = nil,
        pattern: String? = nil,
        `is`: String? = nil,
        value: JSONValue? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.kind = kind
        self.key = key
        self.pattern = pattern
        self.`is` = `is`
        self.value = value
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        kind = try json.decode(String.self, at: "kind")
        key = try json.decodeOptional(String.self, at: "key")
        pattern = try json.decodeOptional(String.self, at: "pattern")
        `is` = try json.decodeOptional(String.self, at: "is")
        value = try json.decodeOptional(JSONValue.self, at: "value")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                JSONObject.Member(key: "kind", value: kind.jsonValue()),
                key.map { JSONObject.Member(key: "key", value: $0.jsonValue()) },
                pattern.map { JSONObject.Member(key: "pattern", value: $0.jsonValue()) },
                `is`.map { JSONObject.Member(key: "is", value: $0.jsonValue()) },
                value.map { JSONObject.Member(key: "value", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["kind", "key", "pattern", "is", "value"]
}
