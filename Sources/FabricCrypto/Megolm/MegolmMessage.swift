/// A Megolm message (`megolm.md`, "Message format"): version 3, the payload fields, an 8-byte MAC and a
/// 64-byte Ed25519 signature.
///
/// The exact bytes are kept so the MAC and the signature are checked over what arrived. Decoding follows
/// vodozemac's rules (`MessageFields`), including its 32-bit reading of the index field.
///
/// ```swift
/// let message = try MegolmMessage(base64: content.ciphertext)
/// ```
package struct MegolmMessage: Sendable, Hashable {
    /// The ratchet index i the message was encrypted at.
    package let index: MessageIndex
    /// The AES-256-CBC ciphertext X(i).
    package let ciphertext: [UInt8]
    /// The truncated HMAC-SHA-256 over version and payload.
    package let mac: [UInt8]
    /// The session's signature over everything before it.
    package let signature: Ed25519Signature
    /// The complete message as encoded.
    package let bytes: [UInt8]

    /// The only message version Megolm v1 defines.
    static let version: UInt8 = 3
    /// The MAC length.
    static let macLength = 8

    /// Payload field numbers.
    private enum Field {
        /// Message-Index, tag 0x08.
        static let index: UInt32 = 1
        /// Cipher-Text, tag 0x12.
        static let ciphertext: UInt32 = 2
    }

    /// Decodes a message.
    package init(decoding bytes: [UInt8]) throws(MegolmError) {
        let suffix = Self.macLength + Ed25519Signature.length
        guard bytes.first == Self.version, bytes.count >= 1 + suffix else {
            throw .malformedMessage
        }
        do {
            let fields = try MessageFields(decoding: bytes.dropFirst().dropLast(suffix))
            index = MessageIndex(UInt32(truncatingIfNeeded: try fields.varint(Field.index)))
            ciphertext = try fields.bytes(Field.ciphertext)
            signature = try Ed25519Signature(validating: Array(bytes.suffix(Ed25519Signature.length)))
        } catch {
            throw .malformedMessage
        }
        mac = Array(bytes.dropLast(Ed25519Signature.length).suffix(Self.macLength))
        self.bytes = bytes
    }

    /// Decodes the unpadded Base64 `ciphertext` of an `m.megolm.v1.aes-sha2` event.
    package init(base64: String) throws(MegolmError) {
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

    /// The bytes the MAC covers: version and payload.
    var authenticatedBytes: [UInt8] { Array(bytes.dropLast(Self.macLength + Ed25519Signature.length)) }

    /// The bytes the signature covers: version, payload and MAC.
    var signedBytes: [UInt8] { Array(bytes.dropLast(Ed25519Signature.length)) }

    /// The version and payload of a message about to be authenticated and signed.
    static func body(index: MessageIndex, ciphertext: [UInt8]) -> [UInt8] {
        var writer = FieldWriter()
        writer.append(Field.index, varint: UInt64(index.value))
        writer.append(Field.ciphertext, bytes: ciphertext)
        return [version] + writer.bytes
    }

    /// A message assembled by the sender.
    init(body: [UInt8], index: MessageIndex, ciphertext: [UInt8], mac: [UInt8], signature: Ed25519Signature) {
        self.index = index
        self.ciphertext = ciphertext
        self.mac = mac
        self.signature = signature
        bytes = body + mac + signature.bytes
    }
}
