internal import FabricCore
package import FabricCrypto
internal import FabricJSON
internal import FabricProtocol

/// What `/keys/claim` produced for one device (EI 1.15).
///
/// A device whose server is listed in `failures` (or that timed out) is a transient failure and keeps its
/// shares pending under backoff; it is never read as "no keys", which would withhold keys from a device that
/// has them (element-web#24138). A device the server answered for without a usable key has none available.
///
/// ```swift
/// switch ClaimResult(for: recipient, in: result) {
/// case .key(let oneTimeKey): ...       // create an outbound session
/// case .noKeysAvailable: ...           // m.no_olm, retried after an hour or a list change
/// case .transientFailure: ...          // claimed again under backoff
/// }
/// ```
package enum ClaimResult: Sendable, Equatable {
    /// A one-time or fallback key signed by the device's own signing key.
    case key(Curve25519PublicKey)
    /// The server answered for the device and had no usable key.
    case noKeysAvailable
    /// The device's server could not be reached.
    case transientFailure

    /// The result for `device` in `result`: the first claimed `signed_curve25519` key whose signature by the
    /// device's signing key verifies over the bytes it arrived in (`fallback: true` accepted).
    package init(for device: ToDeviceRecipient, in result: KeysClaimResult) {
        guard !result.failedServers.contains(device.user.server.rawValue) else {
            self = .transientFailure
            return
        }
        let entries = result.keys[device.user]?[device.device] ?? []
        let verified = entries.lazy.compactMap { entry in Self.verifiedKey(entry, of: device) }.first
        self = verified.map(ClaimResult.key) ?? .noKeysAvailable
    }

    /// The key of `entry` when it is a signed Curve25519 key validly signed by `device`.
    private static func verifiedKey(_ entry: ClaimedKeyEntry, of device: ToDeviceRecipient) -> Curve25519PublicKey? {
        guard entry.id.hasPrefix(KeysClaim.algorithm + ":"), case .valid(.signed(let object), _) = entry.key,
            let key = try? Curve25519PublicKey(base64: object.key),
            let text = object.signatures.signature(by: device.user, key: KeyID(algorithm: .ed25519, identifier: device.device.rawValue)),
            let signature = try? Ed25519Signature(base64: text), let covered = try? object.signedBytes(),
            case .valid = device.ed25519.verifies(signature, over: covered)
        else {
            return nil
        }
        return key
    }
}
