package import FabricJSON

/// A JSON object defined by the specification (RoomTagEntry).
package struct RoomTagEntry: JSONCodable, Equatable {
    /// A number in a range [0,1] describing a relative position of the room under the given tag.
    package let order: JSONValue?

    /// Members the specification does not define here, kept verbatim so re-encoding loses nothing.
    package let extensions: JSONObject

    /// Creates the value; optional members default to absent.
    package init(
        order: JSONValue? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.order = order
        self.extensions = extensions
    }

    /// Decodes the object, keeping unmodelled members in `extensions`.
    package init(json: JSONView) throws(JSONDecodingError) {
        order = try json.decodeOptional(JSONValue.self, at: "order")
        extensions = try json.unmodelledMembers(except: Self.modelledKeys)
    }

    /// Encodes the modelled members in specification order, then the extensions.
    package func jsonValue() -> JSONValue {
        JSONObject.assembled(
            [
                order.map { JSONObject.Member(key: "order", value: $0.jsonValue()) },
            ], extensions: extensions)
    }

    /// The keys this model reads; every other member lands in `extensions`.
    private static let modelledKeys: Set<JSONKey> = ["order"]
}
