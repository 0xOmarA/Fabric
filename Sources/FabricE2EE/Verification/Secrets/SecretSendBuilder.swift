internal import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol

/// Builds the content of an `m.secret.send` answer (EI 1.24 "Answering secret requests").
///
/// This file is on `scripts/reveal-allowlist.txt`: it is the one place a held private key leaves its wrapper,
/// as the unpadded Base64 the spec puts in `secret`, straight into the content that the to-device outbox
/// Olm-encrypts for the requesting device.
enum SecretSendBuilder {
    /// The content answering `requestID` with `key`.
    static func content(answering requestID: String, with key: PrivateKeyMaterial) -> JSONValue {
        let secret = key.secret.withSecretBytes { Base64.encode($0) }
        return SecretSendContent(requestId: requestID, secret: secret).jsonValue()
    }
}
