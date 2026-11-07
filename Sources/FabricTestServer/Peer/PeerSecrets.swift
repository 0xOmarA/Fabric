import FabricCore
import FabricCrypto
import FabricJSON

/// The one file of FabricTestServer that reads secret bytes (reveal allowlist, lint L5): an in-process peer is a test
/// counterpart whose decrypted payloads and shared session keys are the test's to read, and it reads them only here.
enum PeerSecrets {
    /// The session key of `session` at its current index as the `session_key` text of `m.room_key`.
    static func sessionKeyText(_ session: MegolmOutboundState) throws(MegolmError) -> String {
        let key = try Megolm.sessionKey(session)
        return key.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
    }

    /// The exported key (version 1) of `session` at index 0 as the `session_key` text of a bundled session.
    static func exportedKeyText(_ session: MegolmInboundState) throws(MegolmError) -> String {
        let key = try Megolm.export(session, at: MessageIndex(0))
        return key.base64.withSecretBytes { String(decoding: $0, as: UTF8.self) }
    }

    /// The JSON Web Key text (`k`) of an attachment key, as an `EncryptedFile` carries it.
    static func jwkText(_ key: AttachmentKey) -> String {
        key.revealJWKKey()
    }

    /// The decrypted plaintext `secret` parsed as JSON; absent when it is not JSON.
    static func json(of secret: SecretBytes) -> JSONValue? {
        let bytes = secret.withSecretBytes { Array($0) }
        do {
            return try JSONDocument.parse(bytes).root.value()
        } catch {
            return nil
        }
    }
}
