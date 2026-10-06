internal import FabricCore
internal import FabricCrypto
internal import FabricJSON

/// The plaintext of `verification_flow.phase` (EI 1.5): the machine state's JSON and the flow's own secrets,
/// sealed together so the ephemeral SAS key survives a handover and never leaves the sealed column.
///
/// Layout (inside `CryptoStateCodec`'s versioned envelope): `JSON length (u32 BE) ‖ JSON ‖ ephemeral Curve25519
/// private key (32) ‖ QR shared secret (rest)`. This file is on `scripts/reveal-allowlist.txt`: it is the one
/// place a flow's secrets are read out of their wrappers, to be sealed.
struct SealedFlow: CryptoStateValue {
    /// The JSON of the machine state and the in-room flow's room.
    let json: [UInt8]
    /// The flow's secrets.
    let secrets: FlowSecrets

    /// A value from its parts.
    init(json: [UInt8], secrets: FlowSecrets) {
        self.json = json
        self.secrets = secrets
    }

    /// The layout.
    var cryptoState: SecretBytes {
        let length = UInt32(clamping: json.count)
        let header = (0..<4).reversed().map { UInt8(truncatingIfNeeded: length >> ($0 * 8)) }
        let key = secrets.ephemeral.secret.withSecretBytes { $0 }
        return SecretBytes(header + json + key + secrets.qrSecret.bytes)
    }

    /// Restores the value; any defect is a decoding error.
    init(cryptoState: SecretBytes) throws(CryptoStateDecodingError) {
        let bytes = cryptoState.withSecretBytes { $0 }
        guard bytes.count >= 4 else {
            throw .truncated
        }
        let length = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
        let keyStart = 4 + length
        guard bytes.count >= keyStart + Curve25519PublicKey.length + QRSharedSecret.minimumLength else {
            throw .truncated
        }
        json = Array(bytes[4..<keyStart])
        do {
            let ephemeral = try Curve25519PrivateKey(secret: SecretBytes(Array(bytes[keyStart..<(keyStart + Curve25519PublicKey.length)])))
            let qr = try QRSharedSecret(validating: Array(bytes[(keyStart + Curve25519PublicKey.length)...]))
            secrets = FlowSecrets(ephemeral: ephemeral, qrSecret: qr)
        } catch {
            throw .truncated
        }
    }
}
