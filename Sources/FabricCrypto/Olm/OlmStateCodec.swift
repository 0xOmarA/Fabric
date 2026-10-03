package import FabricCore

/// The persisted layout of an Olm session (format 1), the input of the sealed crypto-state codec (EI 1.5).
///
/// ```
/// 01 | identity key A | base key A | one-time key B          (32 bytes each)
///    | establishment (0 awaiting reply, 1 established)
///    | sending: 0 active  root | ratchet private | chain key | chain index (u64)
///    |          1 inactive root | remote ratchet key
///    | chain count (≤ 5), each: ratchet key | chain key | chain index (u64)
///    |                          | skipped count (≤ 40), each: index (u64) | message key
/// ```
extension OlmSessionState {
    /// The layout version written by this build.
    static let stateFormat: UInt8 = 1

    /// The state as secret bytes for the sealed store.
    package func serialized() -> SecretBytes {
        var writer = StateWriter(format: Self.stateFormat)
        writer.append(fixed: keys.identityKey.bytes + keys.baseKey.bytes + keys.oneTimeKey.bytes)
        writer.append(byte: establishment == .awaitingReply ? 0 : 1)
        switch ratchet.sending {
        case .active(let active):
            writer.append(byte: 0)
            writer.append(secret: active.rootKey)
            writer.append(secret: active.ratchetKey.secret)
            writer.append(secret: active.chain.key)
            writer.append(active.chain.index)
        case .inactive(let inactive):
            writer.append(byte: 1)
            writer.append(secret: inactive.rootKey)
            writer.append(fixed: inactive.remoteRatchetKey.bytes)
        }
        writer.append(byte: UInt8(truncatingIfNeeded: ratchet.receivingChains.count))
        for chain in ratchet.receivingChains {
            writer.append(fixed: chain.ratchetKey.bytes)
            writer.append(secret: chain.chain.key)
            writer.append(chain.chain.index)
            writer.append(byte: UInt8(truncatingIfNeeded: chain.skippedKeys.count))
            for skipped in chain.skippedKeys {
                writer.append(skipped.index)
                writer.append(secret: skipped.key)
            }
        }
        return writer.finish()
    }

    /// Restores a state written by `serialized()`.
    package init(serialized: SecretBytes) throws(CryptoStateDecodingError) {
        var reader = try StateReader(serialized, format: Self.stateFormat)
        let keys = OlmSessionKeys(
            identityKey: try reader.publicKey(), baseKey: try reader.publicKey(), oneTimeKey: try reader.publicKey())
        let establishment: OlmEstablishment =
            switch try reader.byte() {
            case 0: .awaitingReply
            case 1: .established
            case let tag: throw .invalidTag(tag)
            }
        let sending: OlmSendingRatchet =
            switch try reader.byte() {
            case 0:
                .active(
                    OlmActiveRatchet(
                        rootKey: try reader.secret(32), ratchetKey: try reader.privateKey(),
                        chain: OlmChainKey(key: try reader.secret(32), index: try reader.uint64())))
            case 1:
                .inactive(OlmInactiveRatchet(rootKey: try reader.secret(32), remoteRatchetKey: try reader.publicKey()))
            case let tag: throw .invalidTag(tag)
            }
        let chainCount = Int(try reader.byte())
        guard chainCount <= OlmRatchet.maxReceivingChains else {
            throw .limitExceeded
        }
        var chains: [OlmReceivingChain] = []
        for _ in 0..<chainCount {
            let ratchetKey = try reader.publicKey()
            let chain = OlmChainKey(key: try reader.secret(32), index: try reader.uint64())
            let skippedCount = Int(try reader.byte())
            guard skippedCount <= OlmReceivingChain.maxSkippedKeys else {
                throw .limitExceeded
            }
            var skipped: [OlmSkippedKey] = []
            for _ in 0..<skippedCount {
                skipped.append(OlmSkippedKey(index: try reader.uint64(), key: try reader.secret(32)))
            }
            chains.append(OlmReceivingChain(ratchetKey: ratchetKey, chain: chain, skippedKeys: skipped))
        }
        try reader.finish()
        self.init(
            keys: keys, ratchet: OlmRatchet(sending: sending, receivingChains: chains), establishment: establishment)
    }
}

/// The persisted layout of the device keys (format 1): the Curve25519 identity secret, then the Ed25519 seed.
extension OlmAccountSecrets {
    /// The layout version written by this build.
    static let stateFormat: UInt8 = 1

    /// The secrets as bytes for the sealed store.
    package func serialized() -> SecretBytes {
        var writer = StateWriter(format: Self.stateFormat)
        writer.append(secret: identityKey.secret)
        writer.append(secret: signingKey.seed)
        return writer.finish()
    }

    /// Restores secrets written by `serialized()`.
    package init(serialized: SecretBytes) throws(CryptoStateDecodingError) {
        var reader = try StateReader(serialized, format: Self.stateFormat)
        let identityKey = try reader.privateKey()
        let seed = try reader.secret(32)
        try reader.finish()
        do {
            self.init(identityKey: identityKey, signingKey: try Ed25519PrivateKey(seed: seed))
        } catch {
            throw .invalidKey(error)
        }
    }
}

extension StateReader {
    /// A stored Curve25519 public key.
    mutating func publicKey() throws(CryptoStateDecodingError) -> Curve25519PublicKey {
        let bytes = try fixed(Curve25519PublicKey.length)
        do {
            return try Curve25519PublicKey(validating: bytes)
        } catch {
            throw .invalidKey(error)
        }
    }

    /// A stored Curve25519 private key.
    mutating func privateKey() throws(CryptoStateDecodingError) -> Curve25519PrivateKey {
        let secret = try secret(Curve25519PublicKey.length)
        do {
            return try Curve25519PrivateKey(secret: secret)
        } catch {
            throw .invalidKey(error)
        }
    }
}
