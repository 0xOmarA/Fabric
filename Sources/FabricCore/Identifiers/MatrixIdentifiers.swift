package import FabricJSON

/// A Matrix user ID, `@localpart:domain` (spec appendices, "User Identifiers"; backbone 8.5).
///
/// `init(_:)` is the lenient constructor for received data: it accepts historical localparts (any code
/// point except `:` and NUL, the empty localpart included) and enforces the 255-byte limit and the
/// server-name grammar. `init(strict:)` is for user IDs Fabric creates and requires the v1.8 character set.
package struct UserId: ByteIdentified, JSONCodable {
    /// The user ID text.
    package let rawValue: String
    /// The server that allocated the user.
    package let server: ServerName

    /// Lenient constructor for received user IDs.
    package init(_ rawValue: String) throws(IdentifierError) {
        let parts = try SigilledIdentifier.split(rawValue, sigil: "@")
        guard !parts.localpart.contains(0) else {
            throw .containsNul
        }
        self.rawValue = rawValue
        server = parts.server
    }

    /// Strict constructor for user IDs Fabric creates: a non-empty localpart of `a-z 0-9 . _ = - / +`.
    package init(strict rawValue: String) throws(IdentifierError) {
        let parts = try SigilledIdentifier.split(rawValue, sigil: "@")
        guard !parts.localpart.isEmpty, parts.localpart.allSatisfy(Self.isStrictLocalpartCharacter) else {
            throw .invalidLocalpart
        }
        self.rawValue = rawValue
        server = parts.server
    }

    /// Decodes a user ID leniently from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "userId") { text throws(IdentifierError) in try UserId(text) }
    }

    /// What a mention of this user reads while this Mac knows no name for them: "@" and the localpart, without the
    /// server (the full user ID when the localpart is empty). Never the text the sender wrapped the link in (DESIGN.md
    /// "Pills").
    package var unnamedMention: String {
        let localpart = rawValue.dropFirst().prefix { $0 != ":" }
        return localpart.isEmpty ? rawValue : "@" + localpart
    }

    /// A character of the v1.8 localpart grammar.
    private static func isStrictLocalpartCharacter(_ byte: UInt8) -> Bool {
        ServerNameGrammar.isDigit(byte) || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte)
            || Array("-.=_/+".utf8).contains(byte)
    }
}

/// A Matrix room ID, `!opaque` or `!localpart:domain` depending on the room version (spec appendices,
/// "Room IDs"). Opaque to clients: only the sigil, the 255-byte limit and the absence of NUL are checked.
package struct RoomId: ByteIdentified, JSONCodable {
    /// The room ID text.
    package let rawValue: String

    /// Lenient constructor for received room IDs.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueSigilled.validate(rawValue, sigil: "!")
        self.rawValue = rawValue
    }

    /// Decodes a room ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "roomId") { text throws(IdentifierError) in try RoomId(text) }
    }
}

/// A Matrix event ID, `$opaque` (spec appendices, "Event IDs"). Opaque to clients: only the sigil, the
/// 255-byte limit and the absence of NUL are checked.
package struct EventId: ByteIdentified, JSONCodable {
    /// The event ID text.
    package let rawValue: String

    /// Lenient constructor for received event IDs.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueSigilled.validate(rawValue, sigil: "$")
        self.rawValue = rawValue
    }

    /// Decodes an event ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "eventId") { text throws(IdentifierError) in try EventId(text) }
    }
}

/// A room alias, `#localpart:domain` (spec appendices, "Room Aliases"); the localpart may hold any code
/// point except `:` and NUL.
package struct RoomAlias: ByteIdentified, JSONCodable {
    /// The alias text.
    package let rawValue: String
    /// The server that holds the alias.
    package let server: ServerName

    /// Lenient constructor for received aliases.
    package init(_ rawValue: String) throws(IdentifierError) {
        let parts = try SigilledIdentifier.split(rawValue, sigil: "#")
        guard !parts.localpart.contains(0) else {
            throw .containsNul
        }
        self.rawValue = rawValue
        server = parts.server
    }

    /// Decodes an alias from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "roomAlias") { text throws(IdentifierError) in try RoomAlias(text) }
    }
}

/// A device ID: an opaque, server-assigned string, non-empty and without NUL.
package struct DeviceId: ByteIdentified, JSONCodable {
    /// The device ID text.
    package let rawValue: String

    /// Validates a device ID.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes a device ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "deviceId") { text throws(IdentifierError) in try DeviceId(text) }
    }
}

/// One event of one room: the key of visible rows and prepared decryptions.
package struct EventKey: Sendable, Hashable {
    /// The room.
    package let room: RoomId
    /// The event.
    package let event: EventId

    /// The key of `event` in `room`.
    package init(room: RoomId, event: EventId) {
        self.room = room
        self.event = event
    }
}

/// The byte limit of user IDs, room IDs, event IDs and aliases.
let identifierByteLimit = 255

/// Splitting of `&localpart:domain` identifiers.
enum SigilledIdentifier {
    /// The localpart bytes and server name of a sigilled identifier.
    struct Parts {
        /// The bytes between the sigil and the first `:`.
        let localpart: ArraySlice<UInt8>
        /// The server name after the first `:`.
        let server: ServerName
    }

    /// Splits `text` at its first `:` after checking the sigil and the byte limit.
    static func split(_ text: String, sigil: Character) throws(IdentifierError) -> Parts {
        let bytes = Array(text.utf8)
        guard bytes.count <= identifierByteLimit else {
            throw .tooLong(bytes: bytes.count, limit: identifierByteLimit)
        }
        guard let first = bytes.first, let sigilByte = sigil.asciiValue, first == sigilByte else {
            throw .missingSigil(expected: sigil)
        }
        guard let colon = bytes.firstIndex(of: UInt8(ascii: ":")) else {
            throw .missingServerName
        }
        let server = try ServerName(String(decoding: bytes[(colon + 1)...], as: UTF8.self))
        return Parts(localpart: bytes[1..<colon], server: server)
    }
}

/// Validation of opaque sigilled identifiers (room and event IDs).
enum OpaqueSigilled {
    /// Checks the sigil, a non-empty remainder, the byte limit and the absence of NUL.
    static func validate(_ text: String, sigil: Character) throws(IdentifierError) {
        let bytes = Array(text.utf8)
        guard let first = bytes.first, let sigilByte = sigil.asciiValue, first == sigilByte else {
            throw .missingSigil(expected: sigil)
        }
        guard bytes.count > 1 else {
            throw .empty
        }
        guard bytes.count <= identifierByteLimit else {
            throw .tooLong(bytes: bytes.count, limit: identifierByteLimit)
        }
        guard !bytes.contains(0) else {
            throw .containsNul
        }
    }
}

/// Validation of opaque strings without a sigil.
enum OpaqueText {
    /// Checks a non-empty text without NUL.
    static func validate(_ text: String) throws(IdentifierError) {
        guard !text.isEmpty else {
            throw .empty
        }
        guard !text.utf8.contains(0) else {
            throw .containsNul
        }
    }
}
