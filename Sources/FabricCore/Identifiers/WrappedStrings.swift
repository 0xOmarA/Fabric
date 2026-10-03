package import FabricJSON

/// An event type (`m.room.message`, or any custom type): non-empty, compared by bytes (backbone 8.5).
package struct EventType: ByteIdentified, JSONCodable {
    /// The type text.
    package let rawValue: String

    /// Validates an event type.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes an event type from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "eventType") { text throws(IdentifierError) in try EventType(text) }
    }
}

/// A state key. Any string, the empty string included (the key of most room state); it appears in typed
/// models only inside the unknown cases, known state keys being typed values (backbone 8.5).
package struct StateKey: ByteIdentified, JSONCodable {
    /// The state key text.
    package let rawValue: String

    /// Wraps a state key; every string is valid.
    package init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    /// Decodes a state key from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        rawValue = try json.string()
    }
}

/// The `next_batch` of a sync response, sent back as `since`. Opaque; Fabric never sends a token it did
/// not receive (DC 6.8).
package struct SyncToken: ByteIdentified, JSONCodable {
    /// The token text.
    package let rawValue: String

    /// Validates a token.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes a token from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "syncToken") { text throws(IdentifierError) in try SyncToken(text) }
    }
}

/// A pagination token (`prev_batch`, `start`, `end`, `from`, `to`). Opaque.
package struct PaginationToken: ByteIdentified, JSONCodable {
    /// The token text.
    package let rawValue: String

    /// Validates a token.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes a token from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "paginationToken") { text throws(IdentifierError) in try PaginationToken(text) }
    }
}

/// A server-assigned filter ID. Opaque.
package struct FilterID: ByteIdentified, JSONCodable {
    /// The filter ID text.
    package let rawValue: String

    /// Validates a filter ID.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes a filter ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "filterId") { text throws(IdentifierError) in try FilterID(text) }
    }
}

/// The transaction ID of an idempotent `PUT` (backbone 4.5): Fabric's own are `fab` followed by 22
/// URL-safe base64 characters of 16 random bytes, generated once and stored with the payload so every
/// retry, by either process, resends the same ID.
package struct TransactionId: ByteIdentified, JSONCodable {
    /// The transaction ID text.
    package let rawValue: String

    /// Validates a received or stored transaction ID (any non-empty text without NUL).
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// A new random transaction ID in Fabric's format.
    package static func generate() -> TransactionId {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        return TransactionId(validated: "fab" + Base64URL.encodeUnpadded(bytes))
    }

    /// Decodes a transaction ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "transactionId") { text throws(IdentifierError) in try TransactionId(text) }
    }

    /// Wraps text produced by `generate()`.
    private init(validated rawValue: String) {
        self.rawValue = rawValue
    }
}

/// A Megolm session ID (unpadded base64 of the session's public key). Opaque here; FabricCrypto checks it.
package struct MegolmSessionId: ByteIdentified, JSONCodable {
    /// The session ID text.
    package let rawValue: String

    /// Validates a session ID.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes a session ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "megolmSessionId") { text throws(IdentifierError) in try MegolmSessionId(text) }
    }
}

/// A room version identifier (`1` to `12`, or an unknown version kept verbatim).
package struct RoomVersionId: ByteIdentified, JSONCodable {
    /// The version text.
    package let rawValue: String

    /// Validates a room version: non-empty, at most 32 characters (spec room versions).
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        guard rawValue.utf8.count <= 32 else {
            throw .tooLong(bytes: rawValue.utf8.count, limit: 32)
        }
        self.rawValue = rawValue
    }

    /// Decodes a room version from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "roomVersionId") { text throws(IdentifierError) in try RoomVersionId(text) }
    }
}

/// A Matrix error code (`M_FORBIDDEN`, `M_UNKNOWN_POS`, or an unknown code kept verbatim).
package struct ErrorCode: ByteIdentified, JSONCodable {
    /// The code text.
    package let rawValue: String

    /// Validates an error code.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes an error code from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "errorCode") { text throws(IdentifierError) in try ErrorCode(text) }
    }
}

/// The `call_id` of a VoIP call; keys the call's serial signalling lane (backbone 4.3 `LaneKey.call`).
package struct CallID: ByteIdentified, JSONCodable {
    /// The call ID text.
    package let rawValue: String

    /// Validates a call ID.
    package init(_ rawValue: String) throws(IdentifierError) {
        try OpaqueText.validate(rawValue)
        self.rawValue = rawValue
    }

    /// Decodes a call ID from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "callId") { text throws(IdentifierError) in try CallID(text) }
    }
}

/// A content URI, `mxc://<server-name>/<media-id>` with a media ID of `A-Z a-z 0-9 _ -`.
package struct MxcUri: ByteIdentified, JSONCodable {
    /// The URI text.
    package let rawValue: String
    /// The server that holds the media.
    package let server: ServerName
    /// The media ID.
    package let mediaId: String

    /// Validates a content URI.
    package init(_ rawValue: String) throws(IdentifierError) {
        let prefix = "mxc://"
        guard rawValue.hasPrefix(prefix) else {
            throw .invalidFormat
        }
        let remainder = Array(rawValue.utf8.dropFirst(prefix.utf8.count))
        guard let slash = remainder.firstIndex(of: UInt8(ascii: "/")) else {
            throw .invalidFormat
        }
        let media = remainder[(slash + 1)...]
        guard !media.isEmpty, media.allSatisfy(Self.isMediaIdCharacter) else {
            throw .invalidFormat
        }
        server = try ServerName(String(decoding: remainder[..<slash], as: UTF8.self))
        mediaId = String(decoding: media, as: UTF8.self)
        self.rawValue = rawValue
    }

    /// Decodes a content URI from a JSON string.
    package init(json: JSONView) throws(JSONDecodingError) {
        self = try IdentifierDecoding.decode(json, kind: "mxcUri") { text throws(IdentifierError) in try MxcUri(text) }
    }

    /// A character allowed in a media ID.
    private static func isMediaIdCharacter(_ byte: UInt8) -> Bool {
        ServerNameGrammar.isDigit(byte) || ServerNameGrammar.isAlpha(byte) || byte == UInt8(ascii: "_")
            || byte == UInt8(ascii: "-")
    }
}

/// Unpadded URL-safe base64 (spec appendices, "URL-safe unpadded Base64").
enum Base64URL {
    /// The alphabet.
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_".utf8)

    /// Encodes bytes without padding.
    static func encodeUnpadded(_ bytes: [UInt8]) -> String {
        let characters = stride(from: 0, to: bytes.count, by: 3).flatMap { start -> [UInt8] in
            let chunk = bytes[start..<min(start + 3, bytes.count)]
            let value = chunk.enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (16 - 8 * UInt32($1.offset)) }
            let produced = chunk.count + 1
            return (0..<produced).map { alphabet[Int((value >> (18 - 6 * UInt32($0))) & 0x3F)] }
        }
        return String(decoding: characters, as: UTF8.self)
    }
}
