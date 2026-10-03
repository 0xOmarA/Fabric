internal import FabricCore

/// Olm's authenticated encryption, version 1 (`olm.md`, "Olm Authenticated Encryption"): AES-256-CBC with
/// PKCS#7 and HMAC-SHA-256 truncated to 8 bytes, keyed from the message key by HKDF with `OLM_KEYS`.
///
/// Decryption checks the MAC over the received bytes first, in constant time, and only then decrypts, so a
/// forged message never reaches the padding check.
enum OlmCipher {
    /// Encrypts `plaintext` with a message key and builds the authenticated message.
    static func encrypt(
        _ plaintext: [UInt8], messageKey: SecretBytes, ratchetKey: Curve25519PublicKey, chainIndex: UInt64
    ) throws(OlmError) -> OlmMessage {
        let keys: CipherKeys
        let ciphertext: [UInt8]
        do {
            keys = try CipherKeys(messageKey, info: "OLM_KEYS")
            ciphertext = try AESCBC.encrypt(key: keys.aesKey, iv: keys.iv, plaintext: plaintext)
        } catch {
            throw .cipher(error)
        }
        let body = OlmMessage.body(ratchetKey: ratchetKey, chainIndex: chainIndex, ciphertext: ciphertext)
        let mac = Array(HMACSHA256.tag(key: keys.macKey, message: body).prefix(OlmMessage.macLength))
        return OlmMessage(body: body, ratchetKey: ratchetKey, chainIndex: chainIndex, ciphertext: ciphertext, mac: mac)
    }

    /// Authenticates and decrypts a message with the message key of its index.
    static func decrypt(_ message: OlmMessage, messageKey: SecretBytes) throws(OlmError) -> SecretBytes {
        let keys: CipherKeys
        do {
            keys = try CipherKeys(messageKey, info: "OLM_KEYS")
        } catch {
            throw .cipher(error)
        }
        guard HMACSHA256.verify(message.mac, key: keys.macKey, message: Array(message.authenticatedBytes)) == .equal
        else {
            throw .badMac
        }
        do {
            return try AESCBC.decrypt(key: keys.aesKey, iv: keys.iv, ciphertext: message.ciphertext)
        } catch {
            throw .badCiphertext
        }
    }
}

/// The AES key, HMAC key and IV that HKDF derives from one message key or ratchet value (`OLM_KEYS`,
/// `MEGOLM_KEYS`).
struct CipherKeys {
    /// AES-256 key, bytes 0 to 31.
    let aesKey: AES256Key
    /// HMAC-SHA-256 key, bytes 32 to 63.
    let macKey: SecretBytes
    /// AES-CBC IV, bytes 64 to 79.
    let iv: AESBlock

    /// Derives the three parts from `input` with the default salt and `info`.
    init(_ input: SecretBytes, info: String) throws(CipherError) {
        let derived = HKDF.sha256(input: input, salt: .zero, info: Array(info.utf8), length: .cipherKeys)
        let parts = try derived.withSecretBytes { bytes throws(CipherError) in
            (
                try AES256Key(SecretBytes(Array(bytes.prefix(32)))), SecretBytes(Array(bytes.dropFirst(32).prefix(32))),
                try AESBlock(Array(bytes.dropFirst(64).prefix(16)))
            )
        }
        aesKey = parts.0
        macKey = parts.1
        iv = parts.2
    }
}
