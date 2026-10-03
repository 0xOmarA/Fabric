package import FabricCore

/// The ID of a Megolm session: the unpadded Base64 of its Ed25519 public signing key (`megolm.md`).
package struct MegolmSessionId: Sendable, Hashable {
    /// The unpadded Base64 text.
    package let value: String

    /// The ID of the session signed by `signingKey`.
    package init(signingKey: Ed25519PublicKey) {
        value = signingKey.base64
    }
}

/// The signed session-sharing key (version 2) sent in `m.room_key` (`megolm.md`, "Session sharing format").
///
/// ```
/// 02 | index (u32 BE) | R(i,0..3) (128) | signing public key (32) | Ed25519 signature (64)   = 229 bytes
/// ```
///
/// Secret: whoever holds it can decrypt the session from its index on.
package struct MegolmSessionKey: Sendable, CustomReflectable {
    /// The 229 encoded bytes.
    package let bytes: SecretBytes

    /// The encoded length.
    static let length = 229
    /// The format version byte.
    static let version: UInt8 = 2

    /// Checks length and version; the signature is checked by `Megolm.inbound(from:)`.
    package init(decoding bytes: SecretBytes) throws(MegolmError) {
        guard bytes.count == Self.length, bytes.withSecretBytes({ $0.first }) == Self.version else {
            throw .malformedSessionKey
        }
        self.bytes = bytes
    }

    /// Decodes the unpadded Base64 `session_key` of an `m.room_key`, in constant time; padded input is
    /// refused, as vodozemac refuses it.
    package init(base64: String) throws(MegolmError) {
        let decoded: SecretBytes
        do {
            decoded = try ConstantTime.decodeBase64(base64, padding: .forbidden)
        } catch {
            throw .malformedSessionKey
        }
        try self.init(decoding: decoded)
    }

    /// The unpadded Base64 form, itself secret.
    package var base64: SecretBytes { ConstantTime.encodeBase64(bytes) }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The unsigned session export (version 1) used for forwarding, backup, key export and history bundles
/// (`megolm.md`, "Session export format").
///
/// ```
/// 01 | index (u32 BE) | R(i,0..3) (128) | signing public key (32)   = 165 bytes
/// ```
package struct MegolmExportedKey: Sendable, CustomReflectable {
    /// The 165 encoded bytes.
    package let bytes: SecretBytes

    /// The encoded length.
    static let length = 165
    /// The format version byte.
    static let version: UInt8 = 1

    /// Checks the version and reads the first 165 bytes. Bytes after them are ignored, as vodozemac ignores
    /// them (checked by `malformedInputsAcceptRejectAgreeWithVodozemac`), so an export another client
    /// accepts is never refused here; the stored value is exactly the 165 bytes, so nothing extra travels on.
    package init(decoding bytes: SecretBytes) throws(MegolmError) {
        guard bytes.count >= Self.length, bytes.withSecretBytes({ $0.first }) == Self.version else {
            throw .malformedSessionKey
        }
        self.bytes = bytes.count == Self.length ? bytes : bytes.withSecretBytes { SecretBytes(Array($0.prefix(Self.length))) }
    }

    /// Decodes a Base64 exported key (padded or unpadded), in constant time.
    package init(base64: String) throws(MegolmError) {
        let decoded: SecretBytes
        do {
            decoded = try ConstantTime.decodeBase64(base64)
        } catch {
            throw .malformedSessionKey
        }
        try self.init(decoding: decoded)
    }

    /// The unpadded Base64 form, itself secret.
    package var base64: SecretBytes { ConstantTime.encodeBase64(bytes) }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The parts shared by the session-sharing and export formats after the version byte.
struct MegolmKeyParts {
    /// The ratchet at the encoded index.
    let ratchet: MegolmRatchet
    /// The session's public signing key.
    let signingKey: Ed25519PublicKey

    /// Reads index, ratchet and public key from bytes 1 to 164 of either format.
    init(_ encoded: SecretBytes) throws(MegolmError) {
        let fields = encoded.withSecretBytes { bytes in
            (
                index: bytes.dropFirst(1).prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) },
                ratchet: SecretBytes(Array(bytes.dropFirst(5).prefix(MegolmRatchet.length))),
                key: Array(bytes.dropFirst(5 + MegolmRatchet.length).prefix(Ed25519PublicKey.length))
            )
        }
        ratchet = try MegolmRatchet(parts: fields.ratchet, index: MessageIndex(fields.index))
        do {
            signingKey = try Ed25519PublicKey(validating: fields.key)
        } catch {
            throw .malformedSessionKey
        }
    }

    /// Encodes version, index, ratchet and public key (the signed prefix of a session key, or a whole export).
    static func encode(version: UInt8, ratchet: MegolmRatchet, signingKey: Ed25519PublicKey) -> [UInt8] {
        let index = (0..<4).reversed().map { UInt8(truncatingIfNeeded: ratchet.index.value >> ($0 * 8)) }
        return ratchet.parts.withSecretBytes { [version] + index + $0 + signingKey.bytes }
    }
}
