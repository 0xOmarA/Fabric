package import FabricCore
package import FabricJSON

/// The content of an `m.reaction` event (spec `event_annotations.md`).
package struct ReactionContent: JSONCodable, Sendable, Hashable {
    /// The annotation relation, when given and well formed; a reaction without one relates to nothing.
    package var relatesTo: RelatesToContent?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A reaction.
    package init(relatesTo: RelatesToContent? = nil, extensions: JSONObject = JSONObject()) {
        self.relatesTo = relatesTo
        self.extensions = extensions
    }

    /// Decodes a reaction.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        relatesTo = fields.lenient("m.relates_to", as: RelatesToContent.self)
        extensions = try fields.extensions()
    }

    /// Encodes the reaction.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("m.relates_to", relatesTo)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.room.redaction` event (spec `_index.md` "Redactions").
package struct RedactionContent: JSONCodable, Sendable, Hashable {
    /// The redacted event, in room versions where it lives in the content (v11 and later).
    package var redacts: EventId?
    /// Why the event was redacted.
    package var reason: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A redaction.
    package init(redacts: EventId? = nil, reason: String? = nil, extensions: JSONObject = JSONObject()) {
        self.redacts = redacts
        self.reason = reason
        self.extensions = extensions
    }

    /// Decodes a redaction.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        redacts = fields.lenient("redacts", as: EventId.self)
        reason = fields.lenient("reason", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the redaction.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("redacts", redacts)
        writer.writeIfPresent("reason", reason)
        return writer.finish(extensions: extensions)
    }
}
