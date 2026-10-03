package import FabricCore

/// The double ratchet of one Olm session (`olm.md`, "The Olm Algorithm"): the sending side and up to five
/// receiving chains.
///
/// The limits are vodozemac 0.10's, checked by `olmLimitsMatchVodozemac`: five receiving chains (a message
/// on an older chain is undecryptable, V8), forty skipped message keys per chain (the oldest is dropped,
/// V1) and a gap of at most 2,000 within one chain (V2). Values only: every operation returns a new
/// ratchet, and the caller commits it with whatever the message produced (EI E2).
package struct OlmRatchet: Sendable, CustomReflectable {
    /// The sending side.
    package let sending: OlmSendingRatchet
    /// Receiving chains, oldest first.
    package let receivingChains: [OlmReceivingChain]

    /// Receiving chains kept.
    package static let maxReceivingChains = 5

    /// A ratchet from its parts; more than five receiving chains keeps the newest five.
    package init(sending: OlmSendingRatchet, receivingChains: [OlmReceivingChain]) {
        self.sending = sending
        self.receivingChains = Array(receivingChains.suffix(Self.maxReceivingChains))
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// The root step of `olm.md`, "Advancing the root key": HKDF over the agreement of the two ratchet keys
    /// with the previous root key as salt.
    static func advanceRoot(_ rootKey: SecretBytes, ours: Curve25519PrivateKey, theirs: Curve25519PublicKey)
        throws(OlmError) -> OlmRootStep
    {
        let shared: SecretBytes
        do {
            shared = try KeyAgreement.agree(ours, theirs)
        } catch {
            throw .invalidKey(.lowOrderPoint)
        }
        return OlmRootStep(
            HKDF.sha256(input: shared, salt: .key(rootKey), info: Array("OLM_RATCHET".utf8), length: .rootAndChain))
    }
}

/// The sending side of the ratchet.
package enum OlmSendingRatchet: Sendable {
    /// A sending chain exists: messages use it until a new ratchet key from the peer arrives.
    case active(OlmActiveRatchet)
    /// No sending chain: the next encryption creates a ratchet key and a chain from the peer's latest key.
    case inactive(OlmInactiveRatchet)
}

/// A sending side with a chain.
package struct OlmActiveRatchet: Sendable, CustomReflectable {
    /// The root key R(i).
    package let rootKey: SecretBytes
    /// Our ratchet key T(i).
    package let ratchetKey: Curve25519PrivateKey
    /// The sending chain C(i, j).
    package let chain: OlmChainKey

    /// A sending side from its parts.
    package init(rootKey: SecretBytes, ratchetKey: Curve25519PrivateKey, chain: OlmChainKey) {
        self.rootKey = rootKey
        self.ratchetKey = ratchetKey
        self.chain = chain
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A sending side waiting for our next ratchet turn.
package struct OlmInactiveRatchet: Sendable, CustomReflectable {
    /// The root key R(i).
    package let rootKey: SecretBytes
    /// The peer's latest ratchet key T(i), which our next ratchet key is agreed with.
    package let remoteRatchetKey: Curve25519PublicKey

    /// A waiting sending side from its parts.
    package init(rootKey: SecretBytes, remoteRatchetKey: Curve25519PublicKey) {
        self.rootKey = rootKey
        self.remoteRatchetKey = remoteRatchetKey
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A chain key C(i, j) and its index j.
package struct OlmChainKey: Sendable, CustomReflectable {
    /// The 32-byte chain key.
    package let key: SecretBytes
    /// The index j of the message key this chain key produces next.
    package let index: UInt64

    /// A chain key from its parts.
    package init(key: SecretBytes, index: UInt64) {
        self.key = key
        self.index = index
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// The message key M(i, j) = HMAC(C(i, j), 0x01).
    var messageKey: SecretBytes { HMACSHA256.derive(key: key, message: [0x01]) }

    /// The next chain key C(i, j + 1) = HMAC(C(i, j), 0x02).
    func advanced() throws(OlmError) -> OlmChainKey {
        let (next, overflow) = index.addingReportingOverflow(1)
        guard !overflow else {
            throw .chainExhausted
        }
        return OlmChainKey(key: HMACSHA256.derive(key: key, message: [0x02]), index: next)
    }
}

/// A receiving chain for one ratchet key of the peer, with the message keys it skipped.
package struct OlmReceivingChain: Sendable, CustomReflectable {
    /// The peer's ratchet key this chain belongs to.
    package let ratchetKey: Curve25519PublicKey
    /// The chain key for the next index not yet received.
    package let chain: OlmChainKey
    /// Message keys of skipped indices, oldest first, at most forty.
    package let skippedKeys: [OlmSkippedKey]

    /// Skipped message keys kept per chain.
    package static let maxSkippedKeys = 40
    /// The largest accepted distance between the chain's next index and a message's index.
    package static let maxChainGap: UInt64 = 2_000

    /// A receiving chain from its parts; more than forty skipped keys keeps the newest forty.
    package init(ratchetKey: Curve25519PublicKey, chain: OlmChainKey, skippedKeys: [OlmSkippedKey]) {
        self.ratchetKey = ratchetKey
        self.chain = chain
        self.skippedKeys = Array(skippedKeys.suffix(Self.maxSkippedKeys))
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }

    /// Decrypts a message of this chain: from a skipped key when its index is behind the chain, otherwise
    /// by advancing the chain and keeping the keys it passes.
    func decrypt(_ message: OlmMessage) throws(OlmError) -> OlmChainDecryption {
        guard message.chainIndex >= chain.index else {
            guard let skipped = skippedKeys.first(where: { $0.index == message.chainIndex }) else {
                throw .messageKeyUnavailable
            }
            let plaintext = try OlmCipher.decrypt(message, messageKey: skipped.key)
            let remaining = skippedKeys.filter { $0.index != message.chainIndex }
            return OlmChainDecryption(
                chain: OlmReceivingChain(ratchetKey: ratchetKey, chain: chain, skippedKeys: remaining),
                plaintext: plaintext)
        }
        let gap = message.chainIndex - chain.index
        guard gap <= Self.maxChainGap else {
            throw .gapTooLarge(gap)
        }
        var walk = OlmChainWalk(chain: chain)
        for _ in 0..<gap {
            walk.skipped.append(OlmSkippedKey(index: walk.chain.index, key: walk.chain.messageKey))
            walk.chain = try walk.chain.advanced()
        }
        let plaintext = try OlmCipher.decrypt(message, messageKey: walk.chain.messageKey)
        return OlmChainDecryption(
            chain: OlmReceivingChain(
                ratchetKey: ratchetKey, chain: try walk.chain.advanced(), skippedKeys: skippedKeys + walk.skipped),
            plaintext: plaintext)
    }
}

/// The message key of an index the receiving chain passed without a message.
package struct OlmSkippedKey: Sendable, CustomReflectable {
    /// The chain index j.
    package let index: UInt64
    /// The message key M(i, j).
    package let key: SecretBytes

    /// A skipped key from its parts.
    package init(index: UInt64, key: SecretBytes) {
        self.index = index
        self.key = key
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// The new root key and chain key of a root step.
struct OlmRootStep {
    /// R(i).
    let rootKey: SecretBytes
    /// C(i, 0).
    let chainKey: SecretBytes

    /// Splits 64 HKDF output bytes into the root key and the chain key.
    init(_ derived: SecretBytes) {
        let halves = derived.withSecretBytes { bytes in
            (SecretBytes(Array(bytes.prefix(32))), SecretBytes(Array(bytes.dropFirst(32).prefix(32))))
        }
        rootKey = halves.0
        chainKey = halves.1
    }
}

/// A receiving chain after a decryption, with the plaintext.
struct OlmChainDecryption {
    /// The chain to keep.
    let chain: OlmReceivingChain
    /// The decrypted payload.
    let plaintext: SecretBytes
}

/// The state of a chain walk over skipped indices.
private struct OlmChainWalk {
    /// The chain key reached so far.
    var chain: OlmChainKey
    /// The message keys passed so far.
    var skipped: [OlmSkippedKey] = []
}
