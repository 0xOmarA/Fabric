package import FabricCore
package import FabricCrypto
package import FabricStore
internal import os

/// Olm session selection, creation and use inside the caller's fenced transaction (EI 1.15, E1, E2).
///
/// Receiving: a pre-key message is tried against the peer's existing sessions first (V9, the spec's rule) and
/// otherwise creates an inbound session with the one-time or fallback private key it names; the one-time key
/// is deleted in the same transaction that stores the session. A normal message is tried against the peer's
/// sessions by recency. Every success stores the successor, which also records this commit as the session's
/// last use (S10).
///
/// Sending: the session with the peer that most recently decrypted a message (or was created) encrypts, its
/// successor is stored and the custody watermark advances in the same transaction, so the ciphertext the
/// caller commits with it can leave the process only after both are durable (E2). At most eight sessions per
/// peer are kept, pruned by last use (the spec asks for at least four).
///
/// ```swift
/// switch try OlmSessionManager.decrypt(ciphertext, from: senderKey, account: account, in: &txn) {
/// case .decrypted(let inbound): ...   // inbound.plaintext, inbound.consumed
/// case .failed(let failure): ...      // schedules channel repair
/// }
/// ```
package enum OlmSessionManager {
    /// Sessions kept per peer identity key.
    package static let sessionsPerPeer: Int64 = 8

    /// Decrypts `ciphertext` sent by the device whose identity key is `peer`.
    package static func decrypt(
        _ ciphertext: FabricCrypto.OlmCiphertext, from peer: Curve25519PublicKey, account: StoredOlmAccount,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> OlmInboundResult {
        let interval = Signposts.begin(.cryptoOlm)
        defer { interval.end() }
        let sessions = try OlmSessionStore.sessions(with: peer, in: txn)
        switch ciphertext {
        case .preKey(let message):
            if let session = sessions.first(where: { Olm.matches($0.state, message) == .matches }) {
                return try decrypt(.preKey(message), with: session, in: &txn)
            }
            return try createInbound(message, from: peer, account: account, in: &txn)
        case .normal(let message):
            var lastFailure = OlmInboundFailure.noSession
            for session in sessions {
                switch try decrypt(.normal(message), with: session, in: &txn) {
                case .decrypted(let inbound): return .decrypted(inbound)
                case .failed(let failure): lastFailure = failure
                }
            }
            return .failed(lastFailure)
        }
    }

    /// Encrypts `plaintext` for the device whose identity key is `peer` with its most recently used session.
    package static func encrypt(
        _ plaintext: [UInt8], to peer: Curve25519PublicKey, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> OlmOutboundResult {
        let interval = Signposts.begin(.cryptoOlm)
        defer { interval.end() }
        guard let session = try OlmSessionStore.sessions(with: peer, in: txn).first else {
            return .noSession
        }
        let encryption: OlmEncryption
        do {
            encryption = try Olm.encrypt(session.state, plaintext)
        } catch {
            Log.crypto.error("olm encryption failed: \(String(describing: error), privacy: .public)")
            return .failed(error)
        }
        let watermark = try OlmSessionStore.storeEncrypted(encryption.successor, in: &txn)
        return .encrypted(OlmOutbound(message: encryption.message, session: session.sessionId, watermark: watermark))
    }

    /// Creates an outbound session with the device whose identity key is `peer` from a claimed one-time or
    /// fallback key (already checked against the device's signing key), making it the session to send with.
    package static func establish(
        with peer: Curve25519PublicKey, oneTimeKey: Curve25519PublicKey, account: StoredOlmAccount,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> OlmEstablishment {
        let interval = Signposts.begin(.cryptoOlm)
        defer { interval.end() }
        let session: OlmSessionState
        do {
            session = try Olm.createOutbound(account.secrets, peerIdentity: peer, peerOneTimeKey: oneTimeKey)
        } catch {
            Log.crypto.error("olm session creation failed: \(String(describing: error), privacy: .public)")
            return .failed(error)
        }
        let watermark = try OlmSessionStore.insertOutbound(session, peer: peer, in: &txn)
        try prune(peer: peer, in: &txn)
        return .established(OlmOutboundSession(session: session.sessionId, watermark: watermark))
    }

    /// Tries one stored session.
    private static func decrypt(
        _ ciphertext: FabricCrypto.OlmCiphertext, with session: StoredOlmSession, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> OlmInboundResult {
        let decryption: OlmDecryption
        do {
            decryption = try Olm.decrypt(session.state, ciphertext)
        } catch {
            return .failed(.olm(error))
        }
        try OlmSessionStore.storeDecrypted(decryption.successor, in: &txn)
        return .decrypted(OlmInbound(plaintext: decryption.plaintext, session: session.sessionId, consumed: .none))
    }

    /// Creates an inbound session from a pre-key message no stored session matches.
    private static func createInbound(
        _ message: OlmPreKeyMessage, from peer: Curve25519PublicKey, account: StoredOlmAccount,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> OlmInboundResult {
        guard case .found(let key) = try PreKeyStore.key(publicKey: message.oneTimeKey, in: txn) else {
            return .failed(.olm(.unknownOneTimeKey))
        }
        let creation: InboundCreation
        do {
            creation = try Olm.createInbound(account.secrets, peerIdentity: peer, message: message, oneTimeKey: key.privateKey)
        } catch {
            return .failed(.olm(error))
        }
        try OlmSessionStore.insertInbound(creation.session, peer: peer, in: &txn)
        let consumed: PreKeyConsumption
        switch key.record.kind {
        case .oneTime:
            try PreKeyStore.remove(key.record.id, in: &txn)
            consumed = .oneTime(key.record.id)
        case .fallback:
            consumed = .fallback(key.record.id)
        }
        try prune(peer: peer, in: &txn)
        return .decrypted(OlmInbound(plaintext: creation.plaintext, session: creation.session.sessionId, consumed: consumed))
    }

    /// Keeps the eight most recently used sessions with `peer`.
    private static func prune(peer: Curve25519PublicKey, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(SessionPrune.prune, Parameters(peer.bytes, sessionsPerPeer), effect: .bookkeeping)
    }
}

/// The result of decrypting one Olm message.
package enum OlmInboundResult: Sendable {
    /// Decrypted; the successor (or new session) is stored in the transaction.
    case decrypted(OlmInbound)
    /// No session decrypted it; nothing was stored.
    case failed(OlmInboundFailure)
}

/// A decrypted Olm message. Unloggable: it holds the plaintext.
package struct OlmInbound: Sendable, CustomReflectable {
    /// The payload bytes.
    package let plaintext: SecretBytes
    /// The session that decrypted it.
    package let session: OlmSessionId
    /// The pre-key the message consumed, when it created the session.
    package let consumed: PreKeyConsumption

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Which pre-key a pre-key message used to create its session.
package enum PreKeyConsumption: Sendable, Equatable {
    /// An existing session decrypted it.
    case none
    /// This one-time key, now deleted (V9).
    case oneTime(PreKeyId)
    /// This fallback key, which stays until its retention ends.
    case fallback(PreKeyId)
}

/// The result of encrypting for one device.
package enum OlmOutboundResult: Sendable {
    /// Encrypted; the successor is stored and the watermark advanced in the transaction.
    case encrypted(OlmOutbound)
    /// No session with the device exists: a key must be claimed first.
    case noSession
    /// The Olm operation failed (a primitive fault).
    case failed(OlmError)
}

/// One encrypted message with the state it depends on.
package struct OlmOutbound: Sendable {
    /// The message to release only after the transaction commits.
    package let message: FabricCrypto.OlmCiphertext
    /// The session used.
    package let session: OlmSessionId
    /// The custody watermark the message's request must see mirrored (EI 1.7).
    package let watermark: CustodyWatermark
}

/// The result of creating an outbound session.
package enum OlmEstablishment: Sendable {
    /// Stored and selected for sending.
    case established(OlmOutboundSession)
    /// The claimed key was refused by the Olm operation.
    case failed(OlmError)
}

/// A newly created outbound session.
package struct OlmOutboundSession: Sendable, Equatable {
    /// Its ID.
    package let session: OlmSessionId
    /// The watermark the transaction advanced to.
    package let watermark: CustodyWatermark
}

/// Removes a peer's sessions beyond the newest eight.
private enum SessionPrune: StoreStatement {
    /// The prune.
    case prune

    /// The peer identity key and the number kept.
    typealias Bindings = Parameters<[UInt8], Int64>

    /// The SQL; the order matches the selection order of `OlmSessionStore.sessions(with:)`.
    var sql: StaticString {
        """
        DELETE FROM olm_session WHERE peer_curve = ?1 AND session_id NOT IN (
          SELECT session_id FROM olm_session WHERE peer_curve = ?1 ORDER BY last_used_seq DESC, session_id LIMIT ?2)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Why an Olm message could not be decrypted.
package enum OlmInboundFailure: Error, Sendable, Equatable {
    /// No session with the peer exists for a normal message.
    case noSession
    /// The Olm operation refused the message.
    case olm(OlmError)
}
