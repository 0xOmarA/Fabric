internal import FabricCore
package import FabricCrypto
package import FabricJSON
package import FabricProtocol

/// The secret-storage cryptography of EI 1.25 over FabricCrypto's cipher: a held private key encrypted as a
/// secret under a key, an entry decrypted back to a private key, a key description with its check, and the
/// check of a typed key against a description.
///
/// The secret a client stores for a private key is the unpadded Base64 of its 32 bytes (spec "Secrets",
/// cross-signing and backup secrets), so encryption Base64-encodes inside `SecretBytes` and decryption decodes
/// the plaintext back. This file is on `scripts/reveal-allowlist.txt`: decryption must read the decrypted
/// Base64 text to decode it, the one place a decrypted secret leaves its wrapper.
///
/// ```swift
/// let copy = try SecretStorageCrypto.encrypt(held.material, as: .crossSigningMaster, under: id, key: key)
/// let material = try SecretStorageCrypto.decrypt(entry, as: .crossSigningMaster, key: key)
/// ```
package enum SecretStorageCrypto {
    /// `material` encrypted as `secret` under `key`, as the entry stored under `keyId`.
    package static func encrypt(
        _ material: PrivateKeyMaterial, as secret: SecretName, under keyId: SecretStorageKeyId, key: SecretStorageKey
    ) throws(SecretStorageCryptoError) -> SecretEntryCopy {
        let ciphertext: SecretStorageCiphertext
        do {
            ciphertext = try SecretStorageCipher.encrypt(ConstantTime.encodeBase64(material.secret), name: secret.wireValue, key: key)
        } catch {
            throw .cipher(error)
        }
        let object = JSONObject(members: [
            JSONObject.Member(key: "iv", value: .string(ciphertext.ivBase64)),
            JSONObject.Member(key: "ciphertext", value: .string(ciphertext.ciphertextBase64)),
            JSONObject.Member(key: "mac", value: .string(ciphertext.macBase64)),
        ])
        return SecretEntryCopy(keyId: keyId, encrypted: object)
    }

    /// The private key an entry of `secret` holds, decrypted with `key`; a wrong key is `badMac`.
    package static func decrypt(_ entry: EncryptedSecret, as secret: SecretName, key: SecretStorageKey) throws(SecretStorageCryptoError)
        -> PrivateKeyMaterial
    {
        let plaintext: SecretBytes
        do {
            let stored = try SecretStorageCiphertext(ivBase64: entry.iv, ciphertextBase64: entry.ciphertext, macBase64: entry.mac)
            plaintext = try SecretStorageCipher.decrypt(stored, name: secret.wireValue, key: key)
        } catch {
            throw .cipher(error)
        }
        do {
            let text = plaintext.withSecretBytes { String(decoding: $0, as: UTF8.self) }
            return try PrivateKeyMaterial(try ConstantTime.decodeBase64(text))
        } catch {
            throw .notAPrivateKey
        }
    }

    /// The content of `m.secret_storage.key.<id>` describing `key`: the algorithm, the key check, and the
    /// passphrase parameters when the key derives from one.
    package static func describe(_ key: SecretStorageKey, derivation: KeyDerivation) throws(SecretStorageCryptoError) -> JSONObject {
        let check: SecretStorageKeyCheck
        do {
            check = try SecretStorageCipher.keyCheck(for: key)
        } catch {
            throw .cipher(error)
        }
        var members = [
            JSONObject.Member(key: "algorithm", value: .string(SecretStorageAlgorithm.aesHmacSha2V1.wireValue)),
            JSONObject.Member(key: "iv", value: .string(check.ivBase64)),
            JSONObject.Member(key: "mac", value: .string(check.macBase64)),
        ]
        if case .passphrase(let parameters) = derivation {
            let passphrase: JSONValue = [
                "algorithm": .string(PassphraseAlgorithm.pbkdf2.wireValue), "salt": .string(parameters.salt),
                "iterations": .number(JSONNumber(Int64(parameters.iterations))), "bits": .number(JSONNumber(Int64(parameters.bits))),
            ]
            members.append(JSONObject.Member(key: "passphrase", value: passphrase))
        }
        return JSONObject(members: members)
    }

    /// Whether `key` passes the description's key check; a description without `iv` and `mac` cannot say.
    package static func check(_ key: SecretStorageKey, against description: SecretStorageKeyDescription) -> KeyCheckResult {
        guard let iv = description.iv, let mac = description.mac else {
            return .noCheck
        }
        guard let stored = try? SecretStorageKeyCheck(ivBase64: iv, macBase64: mac) else {
            return .fails
        }
        switch try? SecretStorageCipher.verify(stored, key: key) {
        case .some(.equal): return .passes
        case .some(.different), .none: return .fails
        }
    }

    /// Whether `key` opens `entry` (its MAC checks out), without keeping the plaintext.
    package static func opens(_ entry: EncryptedSecret, as secret: SecretName, key: SecretStorageKey) -> Bool {
        guard let stored = try? SecretStorageCiphertext(ivBase64: entry.iv, ciphertextBase64: entry.ciphertext, macBase64: entry.mac) else {
            return false
        }
        return (try? SecretStorageCipher.decrypt(stored, name: secret.wireValue, key: key)) != nil
    }
}

/// How a secret-storage key came about, which its description records.
package enum KeyDerivation: Sendable {
    /// A random key, shown to the user as a recovery key.
    case random
    /// A key derived from a passphrase with these parameters.
    case passphrase(FabricCrypto.SecretStoragePassphrase)
}

/// The outcome of a description's key check.
package enum KeyCheckResult: Sendable, Equatable {
    /// The key produces the description's MAC.
    case passes
    /// It does not, or the check does not decode.
    case fails
    /// The description carries no check.
    case noCheck
}

/// Why a secret-storage cryptographic operation failed.
package enum SecretStorageCryptoError: Error, Sendable, Equatable {
    /// The cipher refused (a wrong key is `badMac`).
    case cipher(SecretStorageError)
    /// The plaintext is not the Base64 of a 32-byte private key.
    case notAPrivateKey
}
