package import FabricCore
package import FabricCrypto
internal import FabricJSON
package import FabricProtocol

/// The export-shaped plaintexts of a held Megolm session, both ways (spec "Server-side key backups", "Key
/// exports", "Sharing keys between users"; EI 1.27, 1.30, 1.31): `BackedUpSessionData` for the backup,
/// `ExportedSessionData` for a key export file and `HistoricRoomKey` for a history bundle.
///
/// This is the one file of `Backup/`, `Export/` and `History/` that reads key bytes (reveal allowlist, lint
/// L5): a session is exported at the held copy's first index into the plaintext, which leaves only encrypted
/// (backup cipher, export file cipher, attachment cipher), and a decrypted plaintext is parsed here into a
/// copy whose key never leaves its wrapper again.
///
/// Decoding follows EI 1.27's import strictness: `sender_claimed_keys` is optional and a forwarding chain
/// written as a string is accepted, while the session key must parse exactly as vodozemac parses it and must
/// be the session it is filed under.
///
/// ```swift
/// let plaintext = try SessionKeyCoding.backupPlaintext(of: stored)
/// switch SessionKeyCoding.backupCopy(plaintext, filedAs: sessionId) { case .success(let copy): ...; case .failure: ... }
/// ```
package enum SessionKeyCoding {
    /// The `BackedUpSessionData` JSON of `stored`, exported at its first index.
    package static func backupPlaintext(of stored: StoredInboundSession) throws(MegolmError) -> SecretBytes {
        SecretBytes(try backupData(of: stored).jsonValue().encoded())
    }

    /// The `ExportedSessionData` JSON of `stored` of `room`, exported at its first index.
    package static func exportElement(of stored: StoredInboundSession, room: RoomId) throws(SessionKeyCodingError) -> SecretBytes {
        let session = try sessionText(of: stored)
        let data: BackupSessionData
        do {
            data = try backupData(of: stored)
        } catch {
            throw .export(error)
        }
        return SecretBytes(ExportedSessionData(session: data, roomId: room, sessionId: session).jsonValue().encoded())
    }

    /// The `HistoricRoomKey` of `stored` of `room` for a history bundle, exported at its first index.
    package static func historicKey(of stored: StoredInboundSession, room: RoomId) throws(SessionKeyCodingError) -> BundledSession {
        let session = try sessionText(of: stored)
        let key: String
        do {
            key = try exportedKeyText(of: stored)
        } catch {
            throw .export(error)
        }
        return BundledSession(
            algorithm: .megolmV1, roomId: room, senderKey: stored.sender.curve.base64, sessionId: session, sessionKey: key,
            senderClaimedKeys: AlgorithmKeyMap(entries: [AlgorithmKeyEntry(algorithm: .ed25519, key: stored.sender.claimedEd25519.base64)]))
    }

    /// The copy a decrypted `BackedUpSessionData` holds, which must be the session `filedAs` names.
    package static func backupCopy(_ plaintext: SecretBytes, filedAs session: FabricCore.MegolmSessionId)
        -> Result<SessionKeyCopy, SessionKeyRefusal>
    {
        guard let data = plaintext.withSecretBytes({ bytes in try? BackupSessionData(json: try JSONDocument.parse(bytes).root) })
        else {
            return .failure(.malformed)
        }
        return copy(
            algorithm: data.algorithm, sessionKey: data.sessionKey, senderKey: data.senderKey, claimed: data.senderClaimedKeys,
            sharedHistory: data.sharedHistory == true ? .shared : .notShared, filedAs: session)
    }

    /// The room and copy of one decrypted key export element.
    package static func exportCopy(_ element: SecretBytes) -> Result<RoomSessionKeyCopy, SessionKeyRefusal> {
        guard let data = element.withSecretBytes({ bytes in try? ExportedSessionData(json: try JSONDocument.parse(bytes).root) }) else {
            return .failure(.malformed)
        }
        let copy = copy(
            algorithm: data.session.algorithm, sessionKey: data.session.sessionKey, senderKey: data.session.senderKey,
            claimed: data.session.senderClaimedKeys, sharedHistory: data.session.sharedHistory == true ? .shared : .notShared,
            filedAs: data.sessionId)
        return copy.map { RoomSessionKeyCopy(room: data.roomId, copy: $0) }
    }

    /// The copy of one session of a history bundle: bundled keys are shareable by definition (spec "Shareable
    /// encryption sessions").
    package static func bundleCopy(_ session: BundledSession) -> Result<RoomSessionKeyCopy, SessionKeyRefusal> {
        copy(
            algorithm: session.algorithm, sessionKey: session.sessionKey, senderKey: session.senderKey, claimed: session.senderClaimedKeys,
            sharedHistory: .shared, filedAs: session.sessionId
        ).map { RoomSessionKeyCopy(room: session.roomId, copy: $0) }
    }

    /// The decrypted bundle file `plaintext`, or `nil` when it is not a `RoomKeyBundle`.
    package static func bundle(_ plaintext: [UInt8]) -> RoomKeyBundle? {
        try? RoomKeyBundle(json: try JSONDocument.parse(plaintext).root)
    }

    /// Builds and validates a copy from the decoded members of any of the formats.
    private static func copy(
        algorithm: EncryptionAlgorithm, sessionKey: String, senderKey: String, claimed: AlgorithmKeyMap?, sharedHistory: SharedHistory,
        filedAs session: FabricCore.MegolmSessionId
    ) -> Result<SessionKeyCopy, SessionKeyRefusal> {
        guard case .megolmV1 = algorithm else {
            return .failure(.unsupportedAlgorithm)
        }
        guard let exported = try? MegolmExportedKey(base64: sessionKey), let state = try? Megolm.inbound(importing: exported) else {
            return .failure(.malformedKey)
        }
        guard state.sessionId.value == session.rawValue else {
            return .failure(.sessionMismatch)
        }
        guard let sender = try? Curve25519PublicKey(base64: senderKey) else {
            return .failure(.malformed)
        }
        var claimedKey: Ed25519PublicKey?
        if let claimedText = claimed?[.ed25519] {
            guard let key = try? Ed25519PublicKey(base64: claimedText) else {
                return .failure(.invalidClaimedKey)
            }
            claimedKey = key
        }
        return .success(SessionKeyCopy(state: state, session: session, senderKey: sender, claimedEd25519: claimedKey, sharedHistory: sharedHistory))
    }

    /// The `BackedUpSessionData` of `stored`: its creator's keys, its key exported at its first index, and its
    /// shared-history flag.
    private static func backupData(of stored: StoredInboundSession) throws(MegolmError) -> BackupSessionData {
        BackupSessionData(
            algorithm: .megolmV1, forwardingChain: .list([]), senderKey: stored.sender.curve.base64,
            senderClaimedKeys: AlgorithmKeyMap(entries: [AlgorithmKeyEntry(algorithm: .ed25519, key: stored.sender.claimedEd25519.base64)]),
            sessionKey: try exportedKeyText(of: stored), sharedHistory: stored.sharedHistory == .shared)
    }

    /// The Base64 text of `stored` exported at its first index.
    private static func exportedKeyText(of stored: StoredInboundSession) throws(MegolmError) -> String {
        let exported = try Megolm.export(stored.state, at: stored.state.firstKnownIndex)
        return exported.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
    }

    /// The text session ID of `stored`.
    private static func sessionText(of stored: StoredInboundSession) throws(SessionKeyCodingError) -> FabricCore.MegolmSessionId {
        do {
            return try FabricCore.MegolmSessionId(stored.state.sessionId.value)
        } catch {
            throw .sessionIdNotText
        }
    }
}

/// A session key decoded from one of the export-shaped formats. Unloggable: it holds the ratchet.
package struct SessionKeyCopy: Sendable, CustomReflectable {
    /// The imported ratchet at the exported index.
    package let state: MegolmInboundState
    /// The session ID it was filed under, which the ratchet's signing key derives.
    package let session: FabricCore.MegolmSessionId
    /// The creating device's identity key, as the format claims.
    package let senderKey: Curve25519PublicKey
    /// The creating device's signing key, when the format names one (a copy naming an invalid one is refused).
    package let claimedEd25519: Ed25519PublicKey?
    /// Whether the keys may be shared with later joiners.
    package let sharedHistory: SharedHistory

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A decoded copy with the room the format files it under. Unloggable: it holds the ratchet.
package struct RoomSessionKeyCopy: Sendable, CustomReflectable {
    /// The room.
    package let room: RoomId
    /// The copy.
    package let copy: SessionKeyCopy

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Why a decrypted plaintext holds no usable copy.
package enum SessionKeyRefusal: Error, Sendable, Equatable {
    /// The plaintext is not the format's JSON object, or its sender key is not a Curve25519 key.
    case malformed
    /// The session is not `m.megolm.v1.aes-sha2`.
    case unsupportedAlgorithm
    /// The session key does not parse as a session export.
    case malformedKey
    /// The session key is another session than the one it is filed under.
    case sessionMismatch
    /// The copy names a signing key for its creating device that is not an Ed25519 key. Read as naming none, the copy
    /// could be bound to whoever sends the session's first message, so it is refused instead.
    case invalidClaimedKey
}

/// Why a held session could not be encoded.
package enum SessionKeyCodingError: Error, Sendable, Equatable {
    /// The session could not be exported at its first index.
    case export(MegolmError)
    /// The session ID is not opaque text (never for a key-derived ID).
    case sessionIdNotText
}
