import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import Testing

/// Reading `/keys/claim` results per device (EI 1.15): a key counts only with a valid signature by the
/// device's own signing key, a failed server is transient and never "no keys".
struct ClaimResultTests {
    /// The device whose keys are claimed, with its signing key.
    private struct Claimed {
        /// The address.
        let recipient: ToDeviceRecipient
        /// The signing key.
        let signer: Ed25519PrivateKey
    }

    /// A new device of `@bob:remote.test`.
    private static func device() throws -> Claimed {
        let signer = try Ed25519PrivateKey.generate()
        let recipient = ToDeviceRecipient(
            user: try UserId("@bob:remote.test"), device: try DeviceId("BOBDEVICE"),
            curve25519: try Curve25519PrivateKey.generate().publicKey, ed25519: signer.publicKey)
        return Claimed(recipient: recipient, signer: signer)
    }

    /// A claim response carrying `keyObject` for `device`, and `failures` naming `failed`.
    private static func response(_ device: ToDeviceRecipient, keyObject: JSONValue?, failed: [String]) throws -> KeysClaimResult {
        let keys: JSONValue = keyObject.map { object in
            [JSONKey(device.user.rawValue): [JSONKey(device.device.rawValue): ["signed_curve25519:AAAAAAAAAAE": object]]]
        } ?? [:]
        let failures = JSONObject(members: failed.map { JSONObject.Member(key: JSONKey($0), value: [:]) })
        let body: JSONValue = ["one_time_keys": keys, "failures": .object(failures)]
        return try KeysClaimResult(json: try JSONDocument.parse(body.encoded()).root)
    }

    /// A fallback key object for `key`, signed by `signer` for `device` (or by another key when `forged`).
    private static func signedKey(_ key: Curve25519PublicKey, device: ToDeviceRecipient, signer: Ed25519PrivateKey) throws -> JSONValue {
        let unsigned: JSONValue = ["key": .string(key.base64), "fallback": true]
        let signature = try signer.sign(try CanonicalJSON.encode(unsigned))
        return [
            "key": .string(key.base64), "fallback": true,
            "signatures": [JSONKey(device.user.rawValue): [JSONKey("ed25519:\(device.device.rawValue)"): .string(signature.base64)]],
        ]
    }

    /// A validly signed fallback key is a key; the same key signed by another key, an empty answer and a
    /// failed server are no keys, no keys and a transient failure.
    @Test func onlyAKeySignedByTheDeviceCountsAndFailedServersAreTransient() throws {
        // Arrange
        let claimed = try Self.device()
        let key = try Curve25519PrivateKey.generate().publicKey
        let valid = try Self.response(
            claimed.recipient, keyObject: try Self.signedKey(key, device: claimed.recipient, signer: claimed.signer), failed: [])
        let forged = try Self.response(
            claimed.recipient, keyObject: try Self.signedKey(key, device: claimed.recipient, signer: try Ed25519PrivateKey.generate()), failed: [])
        let empty = try Self.response(claimed.recipient, keyObject: nil, failed: [])
        let failed = try Self.response(claimed.recipient, keyObject: nil, failed: ["remote.test"])

        // Act
        let results = [valid, forged, empty, failed].map { ClaimResult(for: claimed.recipient, in: $0) }

        // Assert
        #expect(results == [.key(key), .noKeysAvailable, .noKeysAvailable, .transientFailure])
    }
}
