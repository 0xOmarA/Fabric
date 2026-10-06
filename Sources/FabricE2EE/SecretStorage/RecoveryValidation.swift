package import FabricCore
package import FabricCrypto
internal import FabricProtocol

/// The result of checking a recovery key or passphrase (backup report mode 8, EI 1.25).
package enum RecoveryValidation: Sendable, Equatable {
    /// Secret-storage account data is not loaded yet; the UI waits instead of rejecting.
    case notLoaded
    /// The input unlocks the default key.
    case valid(SecretStorageKeyId)
    /// The input unlocks a key, but the secrets are encrypted with another key: a key that is not the default,
    /// or the default when no held secret has a copy under it.
    case validButSecretsUseOtherKey(SecretStorageKeyId)
    /// The input decodes but unlocks no key description.
    case wrongKey
    /// The recovery key text is malformed (bad character, prefix, parity or length).
    case malformed(RecoveryKeyFormatError)
}

/// What the user typed on the recovery sheet.
package enum RecoveryInput: Sendable {
    /// A recovery key, whitespace and line breaks ignored.
    case recoveryKey(RecoveryKeyText)
    /// A passphrase, derived with each description's PBKDF2 parameters.
    case passphrase(Passphrase)
}

/// Whether DC has loaded secret storage's account data (the first sync batch committed it), the input that keeps
/// the recovery check and the verdict at `notLoaded`/`loading` instead of judging an empty store.
package enum SecretStorageLoad: Sendable, Equatable {
    /// Not loaded yet.
    case notLoaded
    /// Loaded.
    case loaded
}

/// A recovery input that unlocked a key: the key ID and the key itself. Unloggable (the key).
package struct UnlockedSecretStorageKey: Sendable, CustomReflectable {
    /// The key it unlocked.
    package let keyId: SecretStorageKeyId
    /// The key.
    package let key: SecretStorageKey

    /// An unlocked key from its parts.
    package init(keyId: SecretStorageKeyId, key: SecretStorageKey) {
        self.keyId = keyId
        self.key = key
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Checks a recovery input against secret storage (EI 1.25), a pure function over the synced contents.
///
/// A recovery key is decoded by `RecoveryKeyCodec`; a passphrase derives a key per description with that
/// description's salt and iterations (accepted up to 10,000,000, so a hostile description cannot stall the
/// app). Derivation is CPU-bound (500,000 iterations cost 153 ms here, EI B1), so callers run `validate` off
/// the main thread. A key matches a description when the description's `iv`/`mac` check passes (either Base64
/// form); without them, when it opens a secret encrypted under that key ID, or, when no such secret exists, by
/// the spec's rule (it is accepted).
///
/// ```swift
/// let validation = RecoveryValidator.validate(.recoveryKey(typed), against: contents, load: .loaded)
/// let unlocked = RecoveryValidator.unlock(.recoveryKey(typed), against: contents)   // for an operation's material
/// ```
package enum RecoveryValidator {
    /// The validation the sheet shows.
    package static func validate(_ input: RecoveryInput, against contents: SecretStorageContents, load: SecretStorageLoad)
        -> RecoveryValidation
    {
        guard case .loaded = load else {
            return .notLoaded
        }
        switch unlock(input, against: contents) {
        case .failure(.malformed(let error)):
            return .malformed(error)
        case .failure(.wrongKey):
            return .wrongKey
        case .success(let unlocked):
            guard case .key(let defaultId) = contents.defaultKey, defaultId == unlocked.keyId else {
                return .validButSecretsUseOtherKey(unlocked.keyId)
            }
            let anyCopy = SecretName.held.contains { !contents.entries(of: $0).entries.isEmpty }
            let underDefault = SecretName.held.contains { contents.entries(of: $0).contains(defaultId) }
            return anyCopy && !underDefault ? .validButSecretsUseOtherKey(defaultId) : .valid(defaultId)
        }
    }

    /// The key the input unlocks, the default key's description tried first, then every other described key in
    /// key-ID order.
    package static func unlock(_ input: RecoveryInput, against contents: SecretStorageContents) -> Result<UnlockedSecretStorageKey, UnlockFailure> {
        let candidates = orderedDescriptions(of: contents)
        switch input {
        case .recoveryKey(let text):
            let key: SecretStorageKey
            do {
                key = try SecretStorageKey(recoveryKey: text)
            } catch {
                return .failure(.malformed(error))
            }
            for candidate in candidates where matches(key, id: candidate.id, description: candidate.description, contents: contents) {
                return .success(UnlockedSecretStorageKey(keyId: candidate.id, key: key))
            }
            return .failure(.wrongKey)
        case .passphrase(let passphrase):
            for candidate in candidates {
                guard let parameters = candidate.description.passphrase, parameters.algorithm == .pbkdf2,
                    let validated = try? FabricCrypto.SecretStoragePassphrase(
                        salt: parameters.salt, iterations: Int(clamping: parameters.iterations), bits: Int(clamping: parameters.effectiveBits)),
                    let key = try? SecretStorageKey.derive(from: passphrase, parameters: validated)
                else {
                    continue
                }
                if matches(key, id: candidate.id, description: candidate.description, contents: contents) {
                    return .success(UnlockedSecretStorageKey(keyId: candidate.id, key: key))
                }
            }
            return .failure(.wrongKey)
        }
    }

    /// Whether `key` is the key `description` (stored under `id`) describes.
    static func matches(_ key: SecretStorageKey, id: SecretStorageKeyId, description: SecretStorageKeyDescription, contents: SecretStorageContents) -> Bool {
        switch SecretStorageCrypto.check(key, against: description) {
        case .passes: return true
        case .fails: return false
        case .noCheck:
            let holders = SecretName.held.filter { contents.entries(of: $0).contains(id) }
            return holders.isEmpty
                || holders.contains { secret in
                    guard case .copy(let entry) = contents.entries(of: secret).entries[id] else {
                        return false
                    }
                    return SecretStorageCrypto.opens(entry, as: secret, key: key)
                }
        }
    }

    /// The usable descriptions, the default first, the rest in key-ID order.
    private static func orderedDescriptions(of contents: SecretStorageContents) -> [DescribedKey] {
        let described = contents.descriptions.compactMap { id, read -> DescribedKey? in
            guard case .described(let description) = read else {
                return nil
            }
            return DescribedKey(id: id, description: description)
        }
        let defaultId: SecretStorageKeyId? =
            switch contents.defaultKey {
            case .key(let id): id
            case .none, .undecodable: nil
            }
        return described.sorted { lhs, rhs in
            switch (lhs.id == defaultId, rhs.id == defaultId) {
            case (true, false): true
            case (false, true): false
            case (true, true), (false, false): lhs.id < rhs.id
            }
        }
    }
}

/// A key ID with its usable description.
private struct DescribedKey {
    /// The key ID.
    let id: SecretStorageKeyId
    /// Its description.
    let description: SecretStorageKeyDescription
}

/// Why a recovery input unlocked nothing.
package enum UnlockFailure: Error, Sendable, Equatable {
    /// The recovery key text does not decode.
    case malformed(RecoveryKeyFormatError)
    /// It decodes (or derives) but matches no description.
    case wrongKey
}
