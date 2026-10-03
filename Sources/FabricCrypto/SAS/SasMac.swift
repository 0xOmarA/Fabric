package import FabricCore

/// The MACs of `m.key.verification.mac` (spec "MAC calculation"; EI 1.24).
///
/// Each MAC is HMAC-SHA-256 under a key that HKDF derives from the shared secret with an info naming the
/// two devices, the flow and the key ID (or `KEY_IDS` for the sorted, comma-joined list of key IDs). The two
/// methods differ only in how the 32 MAC bytes become text: `hkdf-hmac-sha256.v2` is unpadded Base64, the
/// deprecated `hkdf-hmac-sha256` is libolm's in-place encoding (`LibolmMacEncoding`), which vodozemac
/// reproduces as `calculate_mac_invalid_base64`.
///
/// ```swift
/// let mac = Sas.mac(secret, method: .hkdfHmacSha256V2, context: context, keyId: "ed25519:DEVICE", key: deviceKey.base64)
/// guard Sas.verifyMac(received, secret, method: method, context: peerContext, keyId: keyId, key: stored) == .equal else { ... }
/// ```
extension Sas {
    /// The MAC of one public key (its algorithm's text form, for Ed25519 the unpadded Base64).
    package static func mac(
        _ secret: SasSharedSecret, method: SasMacMethod, context: SasMacContext, keyId: String, key: String
    ) -> String {
        method.encode(tag(secret, info: context.info(suffix: keyId), input: Array(key.utf8)))
    }

    /// The MAC of the key ID list: the IDs sorted by their UTF-8 bytes and joined with commas.
    package static func keyListMac(
        _ secret: SasSharedSecret, method: SasMacMethod, context: SasMacContext, keyIds: [String]
    ) -> String {
        method.encode(tag(secret, info: context.info(suffix: "KEY_IDS"), input: keyList(keyIds)))
    }

    /// Whether a received key MAC is the one we compute for our stored copy of the key.
    package static func verifyMac(
        _ received: String, _ secret: SasSharedSecret, method: SasMacMethod, context: SasMacContext, keyId: String,
        key: String
    ) -> ByteEquality {
        method.verify(received, expected: tag(secret, info: context.info(suffix: keyId), input: Array(key.utf8)))
    }

    /// Whether a received key-list MAC is the one we compute for the key IDs the message names.
    package static func verifyKeyListMac(
        _ received: String, _ secret: SasSharedSecret, method: SasMacMethod, context: SasMacContext, keyIds: [String]
    ) -> ByteEquality {
        method.verify(received, expected: tag(secret, info: context.info(suffix: "KEY_IDS"), input: keyList(keyIds)))
    }

    /// HMAC-SHA-256 of `input` under the HKDF-derived MAC key.
    private static func tag(_ secret: SasSharedSecret, info: [UInt8], input: [UInt8]) -> [UInt8] {
        HMACSHA256.tag(key: HKDF.sha256(input: secret.bytes, salt: .zero, info: info, length: .key), message: input)
    }

    /// The sorted, comma-joined key ID list.
    private static func keyList(_ keyIds: [String]) -> [UInt8] {
        Array(keyIds.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }.joined(separator: ",").utf8)
    }
}

/// The MAC methods Fabric can run (the `message_authentication_code` of the accept message).
///
/// `hkdf-hmac-sha256.v2` is used whenever both devices offer it (the spec forbids the old method then); the
/// deprecated `hkdf-hmac-sha256` only with a peer that offers nothing else (EI 1.24, N1).
package enum SasMacMethod: Sendable, Equatable, CaseIterable {
    /// `hkdf-hmac-sha256.v2`: unpadded Base64 of the 32 MAC bytes.
    case hkdfHmacSha256V2
    /// `hkdf-hmac-sha256`: libolm's faulty in-place Base64 of the MAC bytes.
    case hkdfHmacSha256

    /// The MAC text this method sends.
    func encode(_ tag: [UInt8]) -> String {
        switch self {
        case .hkdfHmacSha256V2: Base64.encode(tag)
        case .hkdfHmacSha256: LibolmMacEncoding.encode(tag)
        }
    }

    /// Compares a received MAC with the expected bytes in constant time. The v2 form is decoded first, so a
    /// padded spelling is accepted as vodozemac's `verify_mac` accepts it; the legacy text is not Base64 of
    /// the tag at all, so it is compared as text.
    func verify(_ received: String, expected: [UInt8]) -> ByteEquality {
        switch self {
        case .hkdfHmacSha256V2:
            guard let decoded = try? Base64.decode(received) else {
                return .different
            }
            return ConstantTime.equal(decoded, expected)
        case .hkdfHmacSha256:
            return ConstantTime.equal(Array(received.utf8), Array(LibolmMacEncoding.encode(expected).utf8))
        }
    }
}

/// The two devices and the flow a MAC belongs to. The sender MACs its own keys, so the user named first in
/// the info is the sender's.
package struct SasMacContext: Sendable, Equatable {
    /// The user who sends the MAC message (whose keys are MACed).
    package let senderUser: UserId
    /// The device that sends the MAC message.
    package let senderDevice: DeviceId
    /// The other user.
    package let receiverUser: UserId
    /// The device that receives the MAC message.
    package let receiverDevice: DeviceId
    /// The flow ID as sent on the wire.
    package let flowId: String

    /// A context.
    package init(senderUser: UserId, senderDevice: DeviceId, receiverUser: UserId, receiverDevice: DeviceId, flowId: String) {
        self.senderUser = senderUser
        self.senderDevice = senderDevice
        self.receiverUser = receiverUser
        self.receiverDevice = receiverDevice
        self.flowId = flowId
    }

    /// The HKDF info: `MATRIX_KEY_VERIFICATION_MAC`, the sender's user and device, the receiver's user and
    /// device, the flow ID and the key ID or `KEY_IDS`, without separators.
    func info(suffix: String) -> [UInt8] {
        Array(
            [
                "MATRIX_KEY_VERIFICATION_MAC", senderUser.rawValue, senderDevice.rawValue, receiverUser.rawValue,
                receiverDevice.rawValue, flowId, suffix,
            ].joined().utf8)
    }
}

/// libolm's MAC text for `hkdf-hmac-sha256`: its Base64 encoder ran in place over the 32 MAC bytes, so every
/// output group after the first overwrote input bytes not yet read, and the text encodes a progressively
/// overwritten buffer instead of the MAC.
///
/// The encoder reads three bytes and writes four characters per group, then two bytes and three characters
/// for the remainder; replaying that over one buffer gives the same 43 characters as libolm and vodozemac's
/// `calculate_mac_invalid_base64` (checked by `sasBytesAndMacsMatchVodozemac`).
enum LibolmMacEncoding {
    /// The standard Base64 alphabet.
    private static let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

    /// The faulty encoding of `tag`.
    static func encode(_ tag: [UInt8]) -> String {
        let groups = tag.count / 3
        let outputLength = groups * 4 + [0, 2, 3][tag.count % 3]
        let initial = tag + Array(repeating: 0, count: max(outputLength - tag.count, 0))
        let afterGroups = (0..<groups).reduce(into: initial) { buffer, group in
            let value = buffer[3 * group..<3 * group + 3].reduce(0) { ($0 << 8) | Int($1) }
            buffer.replaceSubrange(4 * group..<4 * group + 4, with: (0..<4).map { symbol(value >> (18 - 6 * $0)) })
        }
        let remainder = remainderSymbols(Array(afterGroups[3 * groups..<tag.count]))
        let final = afterGroups.prefix(4 * groups) + remainder
        return String(decoding: final, as: UTF8.self)
    }

    /// The characters of the last one or two input bytes, read after the groups overwrote them.
    private static func remainderSymbols(_ bytes: [UInt8]) -> [UInt8] {
        switch bytes.count {
        case 1:
            let value = Int(bytes[0]) << 4
            return [symbol(value >> 6), symbol(value)]
        case 2:
            let value = (Int(bytes[0]) << 8 | Int(bytes[1])) << 2
            return [symbol(value >> 12), symbol(value >> 6), symbol(value)]
        default:
            return []
        }
    }

    /// The character for the low six bits of `value`.
    private static func symbol(_ value: Int) -> UInt8 {
        alphabet[value & 0x3F]
    }
}
