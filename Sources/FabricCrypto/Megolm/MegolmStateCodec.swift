package import FabricCore

/// The persisted layout of an outbound Megolm session (format 1): `01 | index (u32) | ratchet (128) |
/// signing seed (32)`.
extension MegolmOutboundState {
    /// The layout version written by this build.
    static let stateFormat: UInt8 = 1

    /// The state as secret bytes for the sealed store.
    package func serialized() -> SecretBytes {
        var writer = StateWriter(format: Self.stateFormat)
        writer.append(ratchet.index.value)
        writer.append(secret: ratchet.parts)
        writer.append(secret: signingKey.seed)
        return writer.finish()
    }

    /// Restores a state written by `serialized()`.
    package init(serialized: SecretBytes) throws(CryptoStateDecodingError) {
        var reader = try StateReader(serialized, format: Self.stateFormat)
        let index = MessageIndex(try reader.uint32())
        let parts = try reader.secret(MegolmRatchet.length)
        let seed = try reader.secret(Ed25519PublicKey.length)
        try reader.finish()
        let signingKey: Ed25519PrivateKey
        do {
            signingKey = try Ed25519PrivateKey(seed: seed)
        } catch {
            throw .invalidKey(error)
        }
        self.init(ratchet: try MegolmRatchet(decoded: parts, index: index), signingKey: signingKey)
    }
}

/// The persisted layout of an inbound Megolm copy (format 1): `01 | origin (0 signed, 1 exported) | index
/// (u32) | ratchet (128) | signing public key (32)`.
extension MegolmInboundState {
    /// The layout version written by this build.
    static let stateFormat: UInt8 = 1

    /// The state as secret bytes for the sealed store.
    package func serialized() -> SecretBytes {
        var writer = StateWriter(format: Self.stateFormat)
        writer.append(byte: origin == .signedSessionKey ? 0 : 1)
        writer.append(ratchet.index.value)
        writer.append(secret: ratchet.parts)
        writer.append(fixed: signingKey.bytes)
        return writer.finish()
    }

    /// Restores a state written by `serialized()`.
    package init(serialized: SecretBytes) throws(CryptoStateDecodingError) {
        var reader = try StateReader(serialized, format: Self.stateFormat)
        let origin: MegolmInboundOrigin =
            switch try reader.byte() {
            case 0: .signedSessionKey
            case 1: .exportedKey
            case let tag: throw .invalidTag(tag)
            }
        let index = MessageIndex(try reader.uint32())
        let parts = try reader.secret(MegolmRatchet.length)
        let keyBytes = try reader.fixed(Ed25519PublicKey.length)
        try reader.finish()
        let signingKey: Ed25519PublicKey
        do {
            signingKey = try Ed25519PublicKey(validating: keyBytes)
        } catch {
            throw .invalidKey(error)
        }
        self.init(signingKey: signingKey, ratchet: try MegolmRatchet(decoded: parts, index: index), origin: origin)
    }
}

extension MegolmRatchet {
    /// A ratchet read from storage, where a wrong length is a decoding failure.
    init(decoded parts: SecretBytes, index: MessageIndex) throws(CryptoStateDecodingError) {
        do {
            try self.init(parts: parts, index: index)
        } catch {
            throw .truncated
        }
    }
}
