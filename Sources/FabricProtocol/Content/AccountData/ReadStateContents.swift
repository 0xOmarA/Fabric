package import FabricCore
package import FabricJSON

/// The content of an `m.fully_read` room account-data event (spec `read_markers.md`).
package struct FullyReadContent: JSONCodable, Sendable, Hashable {
    /// The event the fully-read marker is on.
    package var eventId: EventId
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A fully-read marker.
    package init(eventId: EventId, extensions: JSONObject = JSONObject()) {
        self.eventId = eventId
        self.extensions = extensions
    }

    /// Decodes the marker; `event_id` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        eventId = try fields.required("event_id", as: EventId.self)
        extensions = try fields.extensions()
    }

    /// Encodes the marker.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("event_id", eventId)
        return writer.finish(extensions: extensions)
    }
}

/// The content of an `m.marked_unread` room account-data event.
package struct MarkedUnreadContent: JSONCodable, Sendable, Hashable {
    /// Whether the user marked the room unread.
    package var unread: Bool
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An unread mark.
    package init(unread: Bool, extensions: JSONObject = JSONObject()) {
        self.unread = unread
        self.extensions = extensions
    }

    /// Decodes the mark; `unread` is required.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        unread = try fields.required("unread", as: Bool.self)
        extensions = try fields.extensions()
    }

    /// Encodes the mark.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("unread", unread)
        return writer.finish(extensions: extensions)
    }

    /// The member Fabric adds to `m.marked_unread` for Mark Unread from Here: the message from which the room is unread.
    /// It rides in the flag's own document, so the flag and its boundary are written in one request, other clients
    /// keep the room-level flag and ignore it, and any client that clears or sets the flag again drops it.
    package static let unreadFromKey: JSONKey = "fabric.unread_from"

    /// The message from which the room is unread, when the flag is set and carries a well-formed one.
    package var unreadFrom: EventId? {
        guard unread, case .string(let text)? = extensions[Self.unreadFromKey] else {
            return nil
        }
        return try? EventId(text)
    }
}
