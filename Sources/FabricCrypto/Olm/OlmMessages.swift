/// A normal Olm message (`olm.md`, "Normal Messages"): version 3, the payload fields, an 8-byte MAC.
///
/// The exact bytes are kept: the MAC covers everything before it, so a message is authenticated over the
/// bytes that arrived, never over a re-encoding. Decoding follows vodozemac's rules (`MessageFields`).
///
/// ```swift
/// let message = try OlmMessage(decoding: try Base64.decode(body))
/// ```
package struct OlmMessage: Sendable, Hashable {
    /// The sender's current ratchet key T(i).
    package let ratchetKey: Curve25519PublicKey
    /// The chain index j of the message key used.
    package let chainIndex: UInt64
    /// The AES-256-CBC ciphertext X(i,j).
    package let ciphertext: [UInt8]
    /// The truncated HMAC-SHA-256 over every preceding byte.
    package let mac: [UInt8]
    /// The complete message as encoded.
    package let bytes: [UInt8]

    /// The only message version Olm v1 defines.
    static let version: UInt8 = 3
    /// The MAC length of Olm v1 (HMAC-SHA-256 truncated to 64 bits).
    static let macLength = 8

    /// Payload field numbers.
    private enum Field {
        /// Ratchet-Key, tag 0x0A.
        static let ratchetKey: UInt32 = 1
        /// Chain-Index, tag 0x10.
        static let chainIndex: UInt32 = 2
        /// Cipher-Text, tag 0x22.
        static let ciphertext: UInt32 = 4
    }

    /// Decodes and validates a message.
    package init(decoding bytes: [UInt8]) throws(OlmError) {
        guard bytes.first == Self.version else {
            throw .malformedMessage
        }
        guard bytes.count >= 1 + Self.macLength else {
            throw .malformedMessage
        }
        let fields: MessageFields
        let ratchetKeyBytes: [UInt8]
        do {
            fields = try MessageFields(decoding: bytes.dropFirst().dropLast(Self.macLength))
            ratchetKeyBytes = try fields.bytes(Field.ratchetKey)
            chainIndex = try fields.varint(Field.chainIndex)
            ciphertext = try fields.bytes(Field.ciphertext)
        } catch {
            throw .malformedMessage
        }
        ratchetKey = try Self.key(ratchetKeyBytes)
        mac = Array(bytes.suffix(Self.macLength))
        self.bytes = bytes
    }

    /// Decodes the unpadded Base64 body of an `m.olm.v1.curve25519-aes-sha2` ciphertext entry.
    package init(base64: String) throws(OlmError) {
        let decoded: [UInt8]
        do {
            decoded = try Base64.decode(base64)
        } catch {
            throw .malformedMessage
        }
        try self.init(decoding: decoded)
    }

    /// The unpadded Base64 form.
    package var base64: String { Base64.encode(bytes) }

    /// The bytes the MAC covers.
    var authenticatedBytes: ArraySlice<UInt8> { bytes.dropLast(Self.macLength) }

    /// The payload of a message about to be authenticated: version and fields, without the MAC.
    static func body(ratchetKey: Curve25519PublicKey, chainIndex: UInt64, ciphertext: [UInt8]) -> [UInt8] {
        var writer = FieldWriter()
        writer.append(Field.ratchetKey, bytes: ratchetKey.bytes)
        writer.append(Field.chainIndex, varint: chainIndex)
        writer.append(Field.ciphertext, bytes: ciphertext)
        return [version] + writer.bytes
    }

    /// A message assembled by the sender from its body and MAC.
    init(body: [UInt8], ratchetKey: Curve25519PublicKey, chainIndex: UInt64, ciphertext: [UInt8], mac: [UInt8]) {
        self.ratchetKey = ratchetKey
        self.chainIndex = chainIndex
        self.ciphertext = ciphertext
        self.mac = mac
        bytes = body + mac
    }

    /// Validates a key carried in a message: a wrong length is malformed, a low-order point is an invalid key.
    static func key(_ bytes: [UInt8]) throws(OlmError) -> Curve25519PublicKey {
        do {
            return try Curve25519PublicKey(validating: bytes)
        } catch .wrongLength {
            throw .malformedMessage
        } catch {
            throw .invalidKey(error)
        }
    }
}

/// An Olm pre-key message (`olm.md`, "Pre-Key Messages"): the keys that establish the session and an
/// embedded normal message.
///
/// The outer layer has no MAC of its own; its keys feed the triple Diffie-Hellman, so altering any of them
/// changes the derived keys and the embedded message's MAC fails.
package struct OlmPreKeyMessage: Sendable, Hashable {
    /// Bob's one-time (or fallback) key E(B) the sender claimed.
    package let oneTimeKey: Curve25519PublicKey
    /// The sender's single-use base key E(A).
    package let baseKey: Curve25519PublicKey
    /// The sender's identity key I(A).
    package let identityKey: Curve25519PublicKey
    /// The embedded normal message.
    package let message: OlmMessage
    /// The complete message as encoded.
    package let bytes: [UInt8]

    /// Payload field numbers.
    private enum Field {
        /// One-Time-Key, tag 0x0A.
        static let oneTimeKey: UInt32 = 1
        /// Base-Key, tag 0x12.
        static let baseKey: UInt32 = 2
        /// Identity-Key, tag 0x1A.
        static let identityKey: UInt32 = 3
        /// Message, tag 0x22.
        static let message: UInt32 = 4
    }

    /// Decodes and validates a pre-key message and its embedded message.
    package init(decoding bytes: [UInt8]) throws(OlmError) {
        guard bytes.first == OlmMessage.version else {
            throw .malformedMessage
        }
        let fields: MessageFields
        let oneTimeKeyBytes: [UInt8]
        let baseKeyBytes: [UInt8]
        let identityKeyBytes: [UInt8]
        let embedded: [UInt8]
        do {
            fields = try MessageFields(decoding: bytes.dropFirst())
            oneTimeKeyBytes = try fields.bytes(Field.oneTimeKey)
            baseKeyBytes = try fields.bytes(Field.baseKey)
            identityKeyBytes = try fields.bytes(Field.identityKey)
            embedded = try fields.bytes(Field.message)
        } catch {
            throw .malformedMessage
        }
        oneTimeKey = try OlmMessage.key(oneTimeKeyBytes)
        baseKey = try OlmMessage.key(baseKeyBytes)
        identityKey = try OlmMessage.key(identityKeyBytes)
        message = try OlmMessage(decoding: embedded)
        self.bytes = bytes
    }

    /// Decodes the unpadded Base64 body of a type-0 ciphertext entry.
    package init(base64: String) throws(OlmError) {
        let decoded: [UInt8]
        do {
            decoded = try Base64.decode(base64)
        } catch {
            throw .malformedMessage
        }
        try self.init(decoding: decoded)
    }

    /// The unpadded Base64 form.
    package var base64: String { Base64.encode(bytes) }

    /// The three public keys that identify the session this message belongs to.
    package var sessionKeys: OlmSessionKeys {
        OlmSessionKeys(identityKey: identityKey, baseKey: baseKey, oneTimeKey: oneTimeKey)
    }

    /// The pre-key message a sender builds around an encrypted message.
    init(keys: OlmSessionKeys, message: OlmMessage) {
        var writer = FieldWriter()
        writer.append(Field.oneTimeKey, bytes: keys.oneTimeKey.bytes)
        writer.append(Field.baseKey, bytes: keys.baseKey.bytes)
        writer.append(Field.identityKey, bytes: keys.identityKey.bytes)
        writer.append(Field.message, bytes: message.bytes)
        oneTimeKey = keys.oneTimeKey
        baseKey = keys.baseKey
        identityKey = keys.identityKey
        self.message = message
        bytes = [OlmMessage.version] + writer.bytes
    }
}

/// An Olm ciphertext as carried in `m.room.encrypted` to-device content: type 0 (pre-key) or 1 (normal).
package enum OlmCiphertext: Sendable, Hashable {
    /// Sent until the sender has decrypted a reply.
    case preKey(OlmPreKeyMessage)
    /// Sent once the session is established.
    case normal(OlmMessage)

    /// Decodes a ciphertext entry from its `type` and Base64 `body`.
    package init(type: OlmMessageType, base64: String) throws(OlmError) {
        self =
            switch type {
            case .preKey: .preKey(try OlmPreKeyMessage(base64: base64))
            case .normal: .normal(try OlmMessage(base64: base64))
            }
    }

    /// The wire type of the entry.
    package var type: OlmMessageType {
        switch self {
        case .preKey: .preKey
        case .normal: .normal
        }
    }

    /// The encoded message.
    package var bytes: [UInt8] {
        switch self {
        case .preKey(let message): message.bytes
        case .normal(let message): message.bytes
        }
    }

    /// The unpadded Base64 body.
    package var base64: String { Base64.encode(bytes) }
}

/// The `type` of an Olm ciphertext entry.
package enum OlmMessageType: Sendable, Hashable {
    /// Type 0.
    case preKey
    /// Type 1.
    case normal

    /// The type for a wire value; only 0 and 1 exist.
    package init(wire: Int) throws(OlmError) {
        switch wire {
        case 0: self = .preKey
        case 1: self = .normal
        default: throw .malformedMessage
        }
    }

    /// The wire value.
    package var wire: Int {
        switch self {
        case .preKey: 0
        case .normal: 1
        }
    }
}
