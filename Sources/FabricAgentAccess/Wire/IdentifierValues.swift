package import FabricCore
package import FabricJSON
package import FabricMCP

/// A FabricCore identifier crossing the MCP edge (agent access 5.1): `string` with the type's `format`, a `pattern`
/// for its sigil and server part, `maxLength: 255` and the labelled-identifier description of 4.9. Decoding goes
/// through FabricCore's own parser, so the edge accepts exactly what the engine accepts.
///
/// The `pattern` admits every text the parser accepts, since an identifier the engine received goes back out in
/// structured content that clients validate against it (a hostile server's event ID holding a newline must not make
/// a whole `read_messages` result invalid). JSON Schema's regular expressions are ECMA-262's, where `.` stops at a line
/// terminator, so an opaque body is `[^\x00]+` (anything but the NUL the parser refuses), never `.+`.
package protocol EdgeIdentifier: SchemaValue, Hashable {
    /// The JSON Schema `format` (`matrix-user-id`).
    static var format: StaticString { get }
    /// The JSON Schema `pattern`.
    static var pattern: StaticString { get }
    /// Parses the identifier with FabricCore's grammar.
    init(edgeText: String) throws(IdentifierError)
    /// The identifier's text.
    var edgeText: String { get }
}

/// The description every identifier field carries (4.9): identifiers are authoritative, names are for reading.
package let labelledIdentifierDescription =
    "An identifier. Identifiers are exact and authoritative; names next to them are for reading only."

extension EdgeIdentifier {
    /// `string` with `format`, `pattern`, `maxLength` and the labelled-identifier description.
    package static var schema: JSONSchema {
        JSONSchema([
            "type": "string", "format": .string(format.description), "pattern": .string(pattern.description), "maxLength": 255,
            "description": .string(labelledIdentifierDescription),
        ])
    }

    /// Decodes a string with FabricCore's parser; a non-string is a type fault, an unparsable or over-long string a
    /// pattern fault, neither carrying the value.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard text.utf8.count <= 255, let value = try? Self(edgeText: text) else {
            throw .invalid(JSONPointer.root, .pattern)
        }
        self = value
    }

    /// The identifier's text.
    package func schemaJSON() -> JSONValue {
        .string(edgeText)
    }
}

/// A user ID crosses the edge as `matrix-user-id`, parsed by the engine's lenient grammar for received IDs.
extension UserId: EdgeIdentifier {
    /// `matrix-user-id`.
    package static var format: StaticString { "matrix-user-id" }
    /// A sigil, a localpart (historical ones may be empty or hold any code point but `:` and NUL) and a server name.
    package static var pattern: StaticString { "^@[^:\\x00]*:.+$" }

    /// Parses with the lenient grammar the engine applies to received IDs.
    package init(edgeText: String) throws(IdentifierError) {
        try self.init(edgeText)
    }

    /// The ID text.
    package var edgeText: String { rawValue }
}

/// A room ID crosses the edge as `matrix-room-id`.
extension RoomId: EdgeIdentifier {
    /// `matrix-room-id`.
    package static var format: StaticString { "matrix-room-id" }
    /// A sigil and an opaque body (room version 12 IDs carry no server name; old versions' bodies are server-chosen).
    package static var pattern: StaticString { "^![^\\x00]+$" }

    /// Parses with the engine's grammar.
    package init(edgeText: String) throws(IdentifierError) {
        try self.init(edgeText)
    }

    /// The ID text.
    package var edgeText: String { rawValue }
}

/// A server name crosses the edge as `matrix-server-name` (`join_conversation`'s `via`, a directory's server, an account's homeserver).
extension ServerName: EdgeIdentifier {
    /// The format name.
    package static var format: StaticString { "matrix-server-name" }
    /// A host name, an IPv4 address or a bracketed IPv6 address, with an optional port (the spec's server name grammar).
    package static var pattern: StaticString { "^(\\[[0-9A-Fa-f:.]+\\]|[A-Za-z0-9.-]+)(:[0-9]{1,5})?$" }

    /// Parses `edgeText` by the spec's grammar.
    package init(edgeText: String) throws(IdentifierError) {
        try self.init(edgeText)
    }

    /// The server name.
    package var edgeText: String { rawValue }
}

/// An event ID crosses the edge as `matrix-event-id`.
extension EventId: EdgeIdentifier {
    /// `matrix-event-id`.
    package static var format: StaticString { "matrix-event-id" }
    /// A sigil and an opaque body.
    package static var pattern: StaticString { "^\\$[^\\x00]+$" }

    /// Parses with the engine's grammar.
    package init(edgeText: String) throws(IdentifierError) {
        try self.init(edgeText)
    }

    /// The ID text.
    package var edgeText: String { rawValue }
}

/// The account a call acts on, as the client names it: the account's own user ID (agent access 5.1, 5.6). Listing
/// narrows its schema to an `enum` of the accounts a client's grants offer the tool on.
package struct AccountRef: SchemaValue, Hashable {
    /// The account's user ID.
    package let user: UserId

    /// A reference to `user`'s account.
    package init(_ user: UserId) {
        self.user = user
    }

    /// As `UserId`.
    package static var schema: JSONSchema {
        UserId.schema.adding(["description": "The account to act as, by its user ID."])
    }

    /// Decodes as a user ID.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        user = try UserId(schemaJSON: schemaJSON)
    }

    /// The user ID.
    package func schemaJSON() -> JSONValue {
        user.schemaJSON()
    }
}

/// A conversation as a client names it: a room ID or an alias, one `pattern` with two alternatives, never `oneOf`
/// (5.2). Inputs only; the framework resolves it through the grant's resolver (4.10).
package enum ConversationRef: SchemaValue, Hashable {
    /// A room ID.
    case room(RoomId)
    /// An alias the server resolves.
    case alias(RoomAlias)

    /// `string`, `format: matrix-room-id-or-alias`.
    package static var schema: JSONSchema {
        JSONSchema([
            "type": "string", "format": "matrix-room-id-or-alias", "pattern": "^(![^\\x00]+|#[^:]+:.+)$", "maxLength": 255,
            "description": .string(labelledIdentifierDescription),
        ])
    }

    /// Decodes by sigil with FabricCore's parsers.
    package init(schemaJSON: JSONView) throws(SchemaFault) {
        guard schemaJSON.kind == .string, let text = try? schemaJSON.string() else {
            throw .invalid(JSONPointer.root, .type(.string))
        }
        guard text.utf8.count <= 255 else {
            throw .invalid(JSONPointer.root, .pattern)
        }
        if text.hasPrefix("!"), let room = try? RoomId(text) {
            self = .room(room)
        } else if text.hasPrefix("#"), let alias = try? RoomAlias(text) {
            self = .alias(alias)
        } else {
            throw .invalid(JSONPointer.root, .pattern)
        }
    }

    /// The ID or alias text.
    package func schemaJSON() -> JSONValue {
        switch self {
        case .room(let room): .string(room.rawValue)
        case .alias(let alias): .string(alias.rawValue)
        }
    }
}

/// The shared `account` field, so every tool names the account the same way.
extension Field where Value == AccountRef? {
    /// The shared optional `account` field (at most one per shape; the framework resolves it, 5.9).
    package static func account(_ property: any KeyPath<Object, AccountRef?> & Sendable) -> Field {
        Field("account", property, doc: "The account to act as. Optional when the client has one account.")
    }
}

/// The shared `conversation` field, so every tool names a conversation the same way.
extension Field where Value == ConversationRef {
    /// The shared `conversation` field.
    package static func conversation(_ property: any KeyPath<Object, ConversationRef> & Sendable) -> Field {
        Field("conversation", property, doc: "The conversation, by room ID (!...) or alias (#...).")
    }
}

/// A device ID crosses the edge as `matrix-device-id` (the account's own device on this Mac). Outputs only.
extension DeviceId: EdgeIdentifier {
    /// `matrix-device-id`.
    package static var format: StaticString { "matrix-device-id" }
    /// Any non-empty text.
    package static var pattern: StaticString { "^[^\\x00]+$" }

    /// Parses with the engine's grammar.
    package init(edgeText: String) throws(IdentifierError) {
        try self.init(edgeText)
    }

    /// The ID text.
    package var edgeText: String { rawValue }
}
