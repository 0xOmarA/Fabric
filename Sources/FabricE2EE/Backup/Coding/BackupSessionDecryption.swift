package import FabricAPI
package import FabricCore
package import FabricCrypto
internal import FabricJSON
internal import FabricProtocol

/// Decrypts and validates one backed-up session, independently of every other (EI 1.27, backup report mode
/// 4): a session that fails never stops the others.
///
/// Strict for the cipher exactly as vodozemac's `PkDecryption` decides (MAC, padding, key lengths,
/// element-meta#2338), lenient where the format allows it (`sender_claimed_keys` absent, a forwarding chain
/// written as a string). Runs off the writer: restore chunks call it in their `compute`.
///
/// ```swift
/// switch BackupSessionDecryption.decrypt(data, filedAs: sessionId, with: key) {
/// case .copy(let copy): ...
/// case .failed(let failure): ...   // shown on the session's events as backupCopyUnusable
/// }
/// ```
package enum BackupSessionDecryption {
    /// The copy `data` holds for `session`, or why it holds none.
    package static func decrypt(_ data: KeyBackupData, filedAs session: FabricCore.MegolmSessionId, with key: BackupPrivateKey)
        -> BackupSessionOutcome
    {
        guard let encrypted = try? BackedUpSessionData(json: try JSONDocument.parse(JSONValue.object(data.sessionData).encoded()).root)
        else {
            return .failed(.malformedSessionData)
        }
        let plaintext: SecretBytes
        do {
            plaintext = try BackupCipher.decrypt(
                try BackupCiphertext(ephemeralBase64: encrypted.ephemeral, ciphertextBase64: encrypted.ciphertext, macBase64: encrypted.mac),
                with: key)
        } catch {
            return .failed(.decryptionFailed)
        }
        switch SessionKeyCoding.backupCopy(plaintext, filedAs: session) {
        case .success(let copy): return .copy(copy)
        case .failure(.sessionMismatch): return .failed(.sessionMismatch)
        case .failure(.invalidClaimedKey): return .failed(.invalidClaimedKey)
        case .failure(.malformed), .failure(.unsupportedAlgorithm), .failure(.malformedKey): return .failed(.malformedSessionData)
        }
    }
}

/// What one backed-up session held.
package enum BackupSessionOutcome: Sendable {
    /// A valid copy of the session it is filed under.
    case copy(SessionKeyCopy)
    /// No usable copy, for this reason.
    case failed(BackupImportFailure)
}
