package import FabricCore
package import FabricCrypto
package import FabricJSON
package import FabricProtocol

/// The attachment key of a history bundle as text (EI 1.29, 1.30): the `EncryptedFile` of the
/// `m.room_key_bundle` content, and the bundle's encryption as the sealed intent payload keeps it between
/// building the bundle and sending its notice.
///
/// The one file of `History/` that turns an attachment key into text (reveal allowlist, lint L5); the text goes
/// only into the sealed payload and into the Olm-encrypted notice.
///
/// ```swift
/// let file = EncryptedFileCoding.file(for: encryption, at: mxc)
/// let encryption = try EncryptedFileCoding.encryption(of: file)
/// ```
package enum EncryptedFileCoding {
    /// The `EncryptedFile` of a file encrypted with `encryption` and uploaded to `url`.
    package static func file(for encryption: AttachmentEncryption, at url: MxcUri) -> EncryptedFile {
        EncryptedFile(
            url: url, key: EncryptedFileKey(k: encryption.key.revealJWKKeyText(), keyOperations: ["encrypt", "decrypt"], extractable: true),
            iv: encryption.ivBase64, hashes: EncryptedFileHashes(sha256: encryption.sha256Base64))
    }

    /// The encryption an `EncryptedFile` describes; only `A256CTR` version 2 files are opened.
    package static func encryption(of file: EncryptedFile) throws(EncryptedFileCodingError) -> AttachmentEncryption {
        guard file.isSupported else {
            throw .unsupported
        }
        do {
            return try AttachmentEncryption(jwkKey: file.key.k, ivBase64: file.iv, sha256Base64: file.hashes.sha256)
        } catch {
            throw .malformed(error)
        }
    }

    /// The payload form of `encryption`: `{"k": jwk, "iv": b64, "sha256": b64}`.
    package static func payload(of encryption: AttachmentEncryption) -> JSONValue {
        ["k": .string(encryption.key.revealJWKKey()), "iv": .string(encryption.ivBase64), "sha256": .string(encryption.sha256Base64)]
    }

    /// Decodes the payload form.
    package static func encryption(payload view: JSONView) throws(JSONDecodingError) -> AttachmentEncryption {
        do {
            return try AttachmentEncryption(
                jwkKey: try view.decode(String.self, at: "k"), ivBase64: try view.decode(String.self, at: "iv"),
                sha256Base64: try view.decode(String.self, at: "sha256"))
        } catch let failure as JSONDecodingError {
            throw failure
        } catch {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "e2ee.historyBundle.encryption")))
        }
    }
}

/// Why an `EncryptedFile` cannot be opened.
package enum EncryptedFileCodingError: Error, Sendable, Equatable {
    /// Not an `A256CTR` version 2 file.
    case unsupported
    /// Its key, IV or hash does not decode.
    case malformed(AttachmentFormatError)
}

/// A received history bundle's `EncryptedFile` JSON as sealed crypto state (`PendingBundleStore`, `pending_bundle.file`):
/// here, beside the file's own coding, because restoring it reads the secret's bytes (lint L5).
struct BundleFileSecret: CryptoStateValue {
    /// The `EncryptedFile` JSON.
    let bytes: [UInt8]

    /// A secret of `bytes`.
    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The bytes as they are.
    var cryptoState: SecretBytes { SecretBytes(bytes) }

    /// Restores the bytes; an empty file is a defect.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        let bytes = cryptoState.withSecretBytes { Array($0) }
        guard !bytes.isEmpty else {
            throw CryptoStateDecodingError.truncated
        }
        self.bytes = bytes
    }
}
