package import FabricCore
package import FabricJSON

/// The content of an `m.space.child` state event (spec `spaces.md`).
package struct SpaceChildContent: JSONCodable, Sendable, Hashable {
    /// The servers to join through; absent or invalid means the child was removed.
    package var via: [ServerName]?
    /// The ordering key among the space's children.
    package var order: String?
    /// Whether the room is suggested to members of the space.
    package var suggested: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A space-child content.
    package init(
        via: [ServerName]? = nil, order: String? = nil, suggested: Bool? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.via = via
        self.order = order
        self.suggested = suggested
        self.extensions = extensions
    }

    /// Decodes a space-child content; every member is lenient because an empty content removes the child.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        via = fields.lenient("via", as: [ServerName].self)
        order = fields.lenient("order", as: String.self)
        suggested = fields.lenient("suggested", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the space-child content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("via", via)
        writer.writeIfPresent("order", order)
        writer.writeIfPresent("suggested", suggested)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.space.parent` state event.
package struct SpaceParentContent: JSONCodable, Sendable, Hashable {
    /// The servers to join through; absent or invalid means the parent was removed.
    package var via: [ServerName]?
    /// Whether this is the room's canonical parent space.
    package var canonical: Bool?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A space-parent content.
    package init(via: [ServerName]? = nil, canonical: Bool? = nil, extensions: JSONObject = JSONObject()) {
        self.via = via
        self.canonical = canonical
        self.extensions = extensions
    }

    /// Decodes a space-parent content; every member is lenient because an empty content removes the parent.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        via = fields.lenient("via", as: [ServerName].self)
        canonical = fields.lenient("canonical", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the space-parent content.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("via", via)
        writer.writeIfPresent("canonical", canonical)
        return writer.finish(extensions: extensions)
    }
}
