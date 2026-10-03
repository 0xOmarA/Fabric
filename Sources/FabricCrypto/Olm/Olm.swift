internal import FabricCore

/// Olm protocol operations (`content/olm-megolm/olm.md`), value in and successor out (EI 1.3, E2).
///
/// Every operation is pure: a failed decryption leaves the caller's state untouched because the caller
/// still holds it, so a forged or replayed message can never advance a ratchet.
///
/// ```swift
/// let outbound = try Olm.createOutbound(account, peerIdentity: theirIdentity, peerOneTimeKey: claimed)
/// let encryption = try Olm.encrypt(outbound, payload)
/// // commit encryption.successor, then send encryption.message
/// ```
package enum Olm {
    /// Skipped message keys kept per receiving chain (vodozemac 0.10, V1).
    package static let maxSkippedKeysPerChain = OlmReceivingChain.maxSkippedKeys
    /// Largest accepted chain gap (V2).
    package static let maxChainGap = OlmReceivingChain.maxChainGap
    /// Receiving chains kept (V8).
    package static let maxReceivingChains = OlmRatchet.maxReceivingChains

    /// Creates an outbound session from the peer's identity key and a claimed one-time or fallback key.
    package static func createOutbound(
        _ account: OlmAccountSecrets, peerIdentity: Curve25519PublicKey, peerOneTimeKey: Curve25519PublicKey
    ) throws(OlmError) -> OlmSessionState {
        var generator = SystemRandomNumberGenerator()
        return try createOutbound(account, peerIdentity: peerIdentity, peerOneTimeKey: peerOneTimeKey, using: &generator)
    }

    /// Creates an outbound session, drawing the base key and the first ratchet key from `generator`.
    package static func createOutbound(
        _ account: OlmAccountSecrets, peerIdentity: Curve25519PublicKey, peerOneTimeKey: Curve25519PublicKey,
        using generator: inout some RandomNumberGenerator
    ) throws(OlmError) -> OlmSessionState {
        let baseKey = try generateKey(using: &generator)
        let ratchetKey = try generateKey(using: &generator)
        let root = try sharedRoot(
            agreements: [
                Agreement(ours: account.identityKey, theirs: peerOneTimeKey),
                Agreement(ours: baseKey, theirs: peerIdentity),
                Agreement(ours: baseKey, theirs: peerOneTimeKey),
            ])
        let keys = OlmSessionKeys(
            identityKey: account.identityKey.publicKey, baseKey: baseKey.publicKey, oneTimeKey: peerOneTimeKey)
        let sending = OlmActiveRatchet(
            rootKey: root.rootKey, ratchetKey: ratchetKey, chain: OlmChainKey(key: root.chainKey, index: 0))
        return OlmSessionState(
            keys: keys, ratchet: OlmRatchet(sending: .active(sending), receivingChains: []), establishment: .awaitingReply)
    }

    /// Creates an inbound session; the caller supplies the private one-time key and deletes it in the same
    /// transaction. `peerIdentity` is the sender key the message arrived under and must be the message's
    /// identity key, as vodozemac requires.
    package static func createInbound(
        _ account: OlmAccountSecrets, peerIdentity: Curve25519PublicKey, message: OlmPreKeyMessage,
        oneTimeKey: Curve25519PrivateKey
    ) throws(OlmError) -> InboundCreation {
        guard message.identityKey == peerIdentity else {
            throw .identityKeyMismatch
        }
        guard oneTimeKey.publicKey == message.oneTimeKey else {
            throw .unknownOneTimeKey
        }
        let root = try sharedRoot(
            agreements: [
                Agreement(ours: oneTimeKey, theirs: message.identityKey),
                Agreement(ours: account.identityKey, theirs: message.baseKey),
                Agreement(ours: oneTimeKey, theirs: message.baseKey),
            ])
        let remoteRatchetKey = message.message.ratchetKey
        let chain = OlmReceivingChain(
            ratchetKey: remoteRatchetKey, chain: OlmChainKey(key: root.chainKey, index: 0), skippedKeys: [])
        let decryption = try chain.decrypt(message.message)
        let ratchet = OlmRatchet(
            sending: .inactive(OlmInactiveRatchet(rootKey: root.rootKey, remoteRatchetKey: remoteRatchetKey)),
            receivingChains: [decryption.chain])
        return InboundCreation(
            session: OlmSessionState(keys: message.sessionKeys, ratchet: ratchet, establishment: .established),
            plaintext: decryption.plaintext)
    }

    /// Whether a pre-key message belongs to an existing session (checked before `createInbound`, V9).
    package static func matches(_ session: OlmSessionState, _ message: OlmPreKeyMessage) -> SessionMatch {
        session.keys == message.sessionKeys ? .matches : .differs
    }

    /// Encrypts with the sending chain, creating a new ratchet key when the previous turn was the peer's.
    package static func encrypt(_ session: OlmSessionState, _ plaintext: [UInt8]) throws(OlmError) -> OlmEncryption {
        var generator = SystemRandomNumberGenerator()
        return try encrypt(session, plaintext, using: &generator)
    }

    /// Encrypts, drawing a new ratchet key from `generator` when one is needed.
    package static func encrypt(
        _ session: OlmSessionState, _ plaintext: [UInt8], using generator: inout some RandomNumberGenerator
    ) throws(OlmError) -> OlmEncryption {
        let active: OlmActiveRatchet =
            switch session.ratchet.sending {
            case .active(let active): active
            case .inactive(let inactive): try activate(inactive, using: &generator)
            }
        let message = try OlmCipher.encrypt(
            plaintext, messageKey: active.chain.messageKey, ratchetKey: active.ratchetKey.publicKey,
            chainIndex: active.chain.index)
        let advanced = OlmActiveRatchet(
            rootKey: active.rootKey, ratchetKey: active.ratchetKey, chain: try active.chain.advanced())
        let successor = OlmSessionState(
            keys: session.keys,
            ratchet: OlmRatchet(sending: .active(advanced), receivingChains: session.ratchet.receivingChains),
            establishment: session.establishment)
        let ciphertext: OlmCiphertext =
            switch session.establishment {
            case .awaitingReply: .preKey(OlmPreKeyMessage(keys: session.keys, message: message))
            case .established: .normal(message)
            }
        return OlmEncryption(successor: successor, message: ciphertext)
    }

    /// Decrypts, storing skipped keys up to the limits.
    package static func decrypt(_ session: OlmSessionState, _ message: OlmMessage) throws(OlmError) -> OlmDecryption {
        let chains = session.ratchet.receivingChains
        if let position = chains.firstIndex(where: { $0.ratchetKey == message.ratchetKey }) {
            let decryption = try chains[position].decrypt(message)
            let updated = chains.enumerated().map { $0.offset == position ? decryption.chain : $0.element }
            return OlmDecryption(
                successor: OlmSessionState(
                    keys: session.keys, ratchet: OlmRatchet(sending: session.ratchet.sending, receivingChains: updated),
                    establishment: .established),
                plaintext: decryption.plaintext)
        }
        switch session.ratchet.sending {
        case .inactive:
            /* No ratchet key of ours exists to agree a chain for an unknown key with: nothing can authenticate it. */
            throw .badMac
        case .active(let active):
            let step = try OlmRatchet.advanceRoot(active.rootKey, ours: active.ratchetKey, theirs: message.ratchetKey)
            let chain = OlmReceivingChain(
                ratchetKey: message.ratchetKey, chain: OlmChainKey(key: step.chainKey, index: 0), skippedKeys: [])
            let decryption = try chain.decrypt(message)
            let ratchet = OlmRatchet(
                sending: .inactive(OlmInactiveRatchet(rootKey: step.rootKey, remoteRatchetKey: message.ratchetKey)),
                receivingChains: chains + [decryption.chain])
            return OlmDecryption(
                successor: OlmSessionState(keys: session.keys, ratchet: ratchet, establishment: .established),
                plaintext: decryption.plaintext)
        }
    }

    /// Decrypts a ciphertext entry with an existing session; a pre-key message must belong to the session.
    package static func decrypt(_ session: OlmSessionState, _ ciphertext: OlmCiphertext) throws(OlmError)
        -> OlmDecryption
    {
        switch ciphertext {
        case .normal(let message):
            return try decrypt(session, message)
        case .preKey(let message):
            guard matches(session, message) == .matches else {
                throw .sessionMismatch
            }
            return try decrypt(session, message.message)
        }
    }

    /// The sending side after our ratchet turn: a new ratchet key agreed with the peer's latest key.
    private static func activate(_ inactive: OlmInactiveRatchet, using generator: inout some RandomNumberGenerator)
        throws(OlmError) -> OlmActiveRatchet
    {
        let ratchetKey = try generateKey(using: &generator)
        let step = try OlmRatchet.advanceRoot(inactive.rootKey, ours: ratchetKey, theirs: inactive.remoteRatchetKey)
        return OlmActiveRatchet(
            rootKey: step.rootKey, ratchetKey: ratchetKey, chain: OlmChainKey(key: step.chainKey, index: 0))
    }

    /// R(0) and C(0, 0) from the triple Diffie-Hellman: HKDF with the default salt and `OLM_ROOT`.
    private static func sharedRoot(agreements: [Agreement]) throws(OlmError) -> OlmRootStep {
        var secrets: [SecretBytes] = []
        for agreement in agreements {
            do {
                secrets.append(try KeyAgreement.agree(agreement.ours, agreement.theirs))
            } catch {
                throw .invalidKey(.lowOrderPoint)
            }
        }
        var concatenated = secrets.flatMap { secret in secret.withSecretBytes { $0 } }
        defer { concatenated.replaceSubrange(concatenated.indices, with: repeatElement(0, count: concatenated.count)) }
        return OlmRootStep(
            HKDF.sha256(
                input: SecretBytes(concatenated), salt: .zero, info: Array("OLM_ROOT".utf8), length: .rootAndChain))
    }

    /// A fresh Curve25519 key for a base or ratchet key.
    private static func generateKey(using generator: inout some RandomNumberGenerator) throws(OlmError)
        -> Curve25519PrivateKey
    {
        do {
            return try Curve25519PrivateKey.generate(using: &generator)
        } catch {
            throw .invalidKey(error)
        }
    }
}

/// One Diffie-Hellman of the triple agreement.
private struct Agreement {
    /// Our private key.
    let ours: Curve25519PrivateKey
    /// The peer's public key.
    let theirs: Curve25519PublicKey
}

/// Why an Olm operation failed; the classification feeds the undecryptable and unwedge logic.
package enum OlmError: Error, Sendable, Equatable {
    /// Message bytes do not parse (version, varints, field lengths, MAC length).
    case malformedMessage
    /// MAC check failed, or the message names a ratchet key no chain of ours can authenticate.
    case badMac
    /// The MAC verified but the ciphertext does not decrypt (length or PKCS#7 padding).
    case badCiphertext
    /// The message key was already used or dropped (replay, or beyond 40 skipped keys).
    case messageKeyUnavailable
    /// The chain gap exceeds 2,000.
    case gapTooLarge(UInt64)
    /// The pre-key message names a one-time key whose private half was not supplied.
    case unknownOneTimeKey
    /// The pre-key message's identity key is not the sender key it arrived under.
    case identityKeyMismatch
    /// A pre-key message given to a session it does not belong to.
    case sessionMismatch
    /// A key in the message is invalid or yields a non-contributory agreement.
    case invalidKey(KeyValidationError)
    /// A chain index would pass 2^64 − 1.
    case chainExhausted
    /// The cipher primitives refused their input.
    case cipher(CipherError)
}
