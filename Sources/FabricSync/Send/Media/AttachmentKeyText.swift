internal import FabricCore
internal import FabricCrypto
internal import FabricJSON

/// The one file of the send pipeline that turns an attachment key into text (lint L5, backbone 7.3): the sealed
/// payload form of a staged file and the `EncryptedFile` an encrypted room's event carries (EI 1.29, spec
/// "Sending encrypted attachments").
///
/// The key leaves this file only inside JSON that is sealed (inbox envelope, intent payload) or encrypted
/// with Megolm (the event content of an encrypted room); a room confirmed unencrypted never receives it.
///
/// ```swift
/// let json = AttachmentKeyText.encode(staged)                       // sealed payload member
/// let file = AttachmentKeyText.encryptedFile(staged.encryption, url: mxc)   // "file" of the event
/// ```
enum AttachmentKeyText {
    /// The payload form of a staged file.
    static func encode(_ staged: StagedUpload) -> JSONValue {
        [
            "name": .string(staged.name), "size": .number(JSONNumber(staged.size)), "mimetype": .string(staged.mimeType),
            "key": .string(staged.encryption.key.revealJWKKey()), "iv": .string(staged.encryption.ivBase64),
            "sha256": .string(staged.encryption.sha256Base64),
        ]
    }

    /// The encryption of a staged file's payload form.
    static func decode(_ json: JSONView) throws(JSONDecodingError) -> AttachmentEncryption {
        do {
            return try AttachmentEncryption(
                jwkKey: try json.decode(String.self, at: "key"), ivBase64: try json.decode(String.self, at: "iv"),
                sha256Base64: try json.decode(String.self, at: "sha256"))
        } catch let failure as JSONDecodingError {
            throw failure
        } catch {
            throw SendText.violation("sync.send.attachmentKey")
        }
    }

    /// The `EncryptedFile` of an upload of the staged ciphertext to `url`: `v2`, the JWK (`A256CTR`, extractable,
    /// encrypt and decrypt), the IV and the ciphertext's SHA-256.
    static func encryptedFile(_ encryption: AttachmentEncryption, url: MxcUri) -> JSONValue {
        [
            "url": .string(url.rawValue),
            "key": [
                "kty": "oct", "key_ops": ["encrypt", "decrypt"], "alg": "A256CTR", "k": .string(encryption.key.revealJWKKey()), "ext": true,
            ],
            "iv": .string(encryption.ivBase64), "hashes": ["sha256": .string(encryption.sha256Base64)], "v": "v2",
        ]
    }
}
