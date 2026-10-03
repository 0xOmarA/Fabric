internal import FabricCore

/// Megolm operations (`content/olm-megolm/megolm.md`), value in and successor out (EI 1.3, E2).
///
/// Decryption checks, in vodozemac's order, the session signature over the message, the index against the
/// first known index, the MAC, and only then the padding. Replays are not detected here: vodozemac
/// decrypts a message twice as well (V5), and the replay guard keyed by (session, index) belongs to the
/// store (EI 1.20).
///
/// ```swift
/// let session = try Megolm.newOutbound()
/// let encryption = try Megolm.encrypt(session, payload)
/// // commit encryption.successor, then send encryption.message
/// ```
package enum Megolm {
    /// A new outbound session from the system CSPRNG.
    package static func newOutbound() throws(MegolmError) -> MegolmOutboundState {
        var generator = SystemRandomNumberGenerator()
        return try newOutbound(using: &generator)
    }

    /// A new outbound session whose ratchet and signing key are drawn from `generator`.
    package static func newOutbound(using generator: inout some RandomNumberGenerator) throws(MegolmError)
        -> MegolmOutboundState
    {
        let ratchet = MegolmRatchet.random(using: &generator)
        do {
            return MegolmOutboundState(ratchet: ratchet, signingKey: try Ed25519PrivateKey.generate(using: &generator))
        } catch {
            throw .keyGeneration(error)
        }
    }

    /// Encrypts one payload at the session's next index.
    package static func encrypt(_ session: MegolmOutboundState, _ plaintext: [UInt8]) throws(MegolmError)
        -> MegolmEncryption
    {
        let keys = try session.ratchet.cipherKeys()
        let ciphertext: [UInt8]
        do {
            ciphertext = try AESCBC.encrypt(key: keys.aesKey, iv: keys.iv, plaintext: plaintext)
        } catch {
            throw .cipher(error)
        }
        let index = session.nextIndex
        let body = MegolmMessage.body(index: index, ciphertext: ciphertext)
        let mac = Array(HMACSHA256.tag(key: keys.macKey, message: body).prefix(MegolmMessage.macLength))
        let signature: Ed25519Signature
        do {
            signature = try session.signingKey.sign(body + mac)
        } catch {
            throw .signingFailed
        }
        return MegolmEncryption(
            successor: MegolmOutboundState(ratchet: session.ratchet.advanced(), signingKey: session.signingKey),
            message: MegolmMessage(body: body, index: index, ciphertext: ciphertext, mac: mac, signature: signature),
            index: index)
    }

    /// The signed session key (version 2) at the current index, for `m.room_key`.
    package static func sessionKey(_ session: MegolmOutboundState) throws(MegolmError) -> MegolmSessionKey {
        let prefix = MegolmKeyParts.encode(
            version: MegolmSessionKey.version, ratchet: session.ratchet, signingKey: session.signingKey.publicKey)
        let signature: Ed25519Signature
        do {
            signature = try session.signingKey.sign(prefix)
        } catch {
            throw .signingFailed
        }
        return try MegolmSessionKey(decoding: SecretBytes(prefix + signature.bytes))
    }

    /// The inbound copy of a received session key, after checking the creator's signature over it.
    package static func inbound(from sessionKey: MegolmSessionKey) throws(MegolmError) -> MegolmInboundState {
        let parts = try MegolmKeyParts(sessionKey.bytes)
        let signed = sessionKey.bytes.withSecretBytes { bytes in
            (prefix: Array(bytes.prefix(MegolmExportedKey.length)), signature: Array(bytes.suffix(Ed25519Signature.length)))
        }
        let signature: Ed25519Signature
        do {
            signature = try Ed25519Signature(validating: signed.signature)
        } catch {
            throw .malformedSessionKey
        }
        guard parts.signingKey.verifies(signature, over: signed.prefix) == .valid else {
            throw .badSignature
        }
        return MegolmInboundState(signingKey: parts.signingKey, ratchet: parts.ratchet, origin: .signedSessionKey)
    }

    /// The inbound copy of an unsigned export (forwarded keys, backup, key export, history bundles).
    package static func inbound(importing exported: MegolmExportedKey) throws(MegolmError) -> MegolmInboundState {
        let parts = try MegolmKeyParts(exported.bytes)
        return MegolmInboundState(signingKey: parts.signingKey, ratchet: parts.ratchet, origin: .exportedKey)
    }

    /// The device's own inbound copy of an outbound session, at its current index.
    package static func inbound(fromOutbound session: MegolmOutboundState) -> MegolmInboundState {
        MegolmInboundState(signingKey: session.signingKey.publicKey, ratchet: session.ratchet, origin: .signedSessionKey)
    }

    /// The unsigned exported key (version 1) of an inbound session at an index, for forwarding, backup,
    /// export, bundles.
    package static func export(_ session: MegolmInboundState, at index: MessageIndex) throws(MegolmError)
        -> MegolmExportedKey
    {
        guard index >= session.firstKnownIndex else {
            throw .unknownMessageIndex(firstKnown: session.firstKnownIndex)
        }
        let encoded = MegolmKeyParts.encode(
            version: MegolmExportedKey.version, ratchet: session.ratchet.advanced(to: index),
            signingKey: session.signingKey)
        return try MegolmExportedKey(decoding: SecretBytes(encoded))
    }

    /// Whether `later` (a copy starting at a higher or equal index) is the same session as `earlier`.
    package static func connection(from earlier: MegolmInboundState, to later: MegolmInboundState) -> RatchetConnection {
        guard earlier.signingKey == later.signingKey, earlier.firstKnownIndex <= later.firstKnownIndex else {
            return .disjoint
        }
        return earlier.ratchet.advanced(to: later.firstKnownIndex).equals(later.ratchet) == .equal ? .connects : .disjoint
    }

    /// Decrypts; `cache` holds advanced ratchets (an optimisation, never state).
    @concurrent package static func decrypt(
        _ session: MegolmInboundState, _ message: MegolmMessage, cache: MegolmRatchetCache
    ) async throws(MegolmError) -> MegolmDecryption {
        try decryptNow(session, message, cache: cache)
    }

    /// Decrypts on the calling thread, for decryption inside a write transaction (EI 1.20: a session that
    /// changed since pre-decryption is decrypted again there).
    package static func decryptNow(_ session: MegolmInboundState, _ message: MegolmMessage, cache: MegolmRatchetCache)
        throws(MegolmError) -> MegolmDecryption
    {
        guard session.signingKey.verifies(message.signature, over: message.signedBytes) == .valid else {
            throw .badSignature
        }
        guard message.index >= session.firstKnownIndex else {
            throw .unknownMessageIndex(firstKnown: session.firstKnownIndex)
        }
        let keys = try cache.ratchet(for: session, at: message.index).cipherKeys()
        guard HMACSHA256.verify(message.mac, key: keys.macKey, message: message.authenticatedBytes) == .equal else {
            throw .badMac
        }
        do {
            return MegolmDecryption(
                plaintext: try AESCBC.decrypt(key: keys.aesKey, iv: keys.iv, ciphertext: message.ciphertext),
                index: message.index)
        } catch {
            throw .badCiphertext
        }
    }
}

/// Why a Megolm operation failed.
package enum MegolmError: Error, Sendable, Equatable {
    /// Message bytes do not parse (version, length, fields).
    case malformedMessage
    /// A session key or export of the wrong length or version, or with an invalid signing key.
    case malformedSessionKey
    /// The session key or message signature does not verify with the session's signing key.
    case badSignature
    /// The MAC check failed.
    case badMac
    /// The MAC verified but the ciphertext does not decrypt (length or PKCS#7 padding).
    case badCiphertext
    /// The held copy starts after the message's index.
    case unknownMessageIndex(firstKnown: MessageIndex)
    /// A new signing key could not be created.
    case keyGeneration(KeyValidationError)
    /// The signing key failed to sign.
    case signingFailed
    /// The cipher primitives refused their input.
    case cipher(CipherError)
}
