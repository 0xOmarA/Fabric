internal import FabricCore

/// The binary segment of a verification QR code (spec "QR code format"; EI 1.3, 1.24).
///
/// ```
/// "MATRIX" | 0x02 | mode | ID length (u16 BE) | flow ID (UTF-8) | first key (32) | second key (32) | secret (rest)
/// ```
///
/// The codec only moves bytes: what the keys must equal is decided by the verification machine, which
/// compares them with the keys stored from `/keys/query`. Decoding refuses every malformed payload with a
/// typed `QRCodeError`, so a scanned image of anything else never reaches the machine.
///
/// ```swift
/// let code = try VerificationQRCode(decoding: scannedBytes)
/// guard code.secondKey == QRCodeKey(ourMasterKey) else { ... }
/// ```
package struct VerificationQRCode: Sendable, Equatable {
    /// Which keys the code carries.
    package let mode: QRVerificationMode
    /// The flow ID: the request's event ID (in-room) or `transaction_id` (to-device).
    package let flowId: String
    /// The displaying device's own key: its user's master key (modes 0x00 and 0x01) or its device key
    /// (mode 0x02).
    package let firstKey: QRCodeKey
    /// The key the displaying device believes the other side has: the other user's master key (0x00), the
    /// other device's key (0x01) or its own user's master key (0x02).
    package let secondKey: QRCodeKey
    /// The secret the scanning device returns in `m.reciprocate.v1`.
    package let sharedSecret: QRSharedSecret

    /// The ASCII prefix `MATRIX`.
    static let prefix: [UInt8] = Array("MATRIX".utf8)
    /// The only format version.
    static let version: UInt8 = 0x02

    /// A code to display; the flow ID must be 1 to 65,535 UTF-8 bytes.
    package init(
        mode: QRVerificationMode, flowId: String, firstKey: QRCodeKey, secondKey: QRCodeKey, sharedSecret: QRSharedSecret
    ) throws(QRCodeError) {
        try Self.validate(flowIdLength: flowId.utf8.count)
        self.mode = mode
        self.flowId = flowId
        self.firstKey = firstKey
        self.secondKey = secondKey
        self.sharedSecret = sharedSecret
    }

    /// Decodes a scanned segment.
    package init(decoding bytes: [UInt8]) throws(QRCodeError) {
        guard bytes.starts(with: Self.prefix) else {
            throw .notAVerificationCode
        }
        var reader = ByteReader(bytes.dropFirst(Self.prefix.count))
        let version = try reader.byte()
        guard version == Self.version else {
            throw .unsupportedVersion(version)
        }
        let modeByte = try reader.byte()
        guard let mode = QRVerificationMode(rawValue: modeByte) else {
            throw .unknownMode(modeByte)
        }
        let length = try reader.bytes(2).reduce(0) { ($0 << 8) | Int($1) }
        try Self.validate(flowIdLength: length)
        guard let flowId = String(validating: try reader.bytes(length), as: UTF8.self) else {
            throw .flowIdNotUTF8
        }
        self.mode = mode
        self.flowId = flowId
        firstKey = try QRCodeKey(validating: try reader.bytes(QRCodeKey.length))
        secondKey = try QRCodeKey(validating: try reader.bytes(QRCodeKey.length))
        sharedSecret = try QRSharedSecret(validating: reader.rest)
    }

    /// The segment to render into the QR image (byte mode, one segment).
    package var encoded: [UInt8] {
        let id = Array(flowId.utf8)
        let length = [UInt8(truncatingIfNeeded: id.count >> 8), UInt8(truncatingIfNeeded: id.count)]
        return Self.prefix + [Self.version, mode.rawValue] + length + id + firstKey.bytes + secondKey.bytes
            + sharedSecret.bytes
    }

    /// Refuses an empty flow ID and one whose length does not fit the two length bytes.
    private static func validate(flowIdLength: Int) throws(QRCodeError) {
        guard flowIdLength > 0 else {
            throw .emptyFlowId
        }
        guard flowIdLength <= Int(UInt16.max) else {
            throw .flowIdTooLong(flowIdLength)
        }
    }
}

/// The verification mode byte.
package enum QRVerificationMode: UInt8, Sendable, Equatable, CaseIterable {
    /// 0x00: verifying another user with cross-signing.
    case verifyingAnotherUser = 0x00
    /// 0x01: self-verification by a device that trusts the master key.
    case selfVerifyingTrustedMaster = 0x01
    /// 0x02: self-verification by a device that does not yet trust the master key.
    case selfVerifyingUntrustedMaster = 0x02
}

/// A 32-byte Ed25519 public key as the code carries it.
///
/// Kept as bytes, not as a validated `Ed25519PublicKey`: the scanner's only question is whether the bytes
/// equal a key it already holds, and a code naming a non-point simply matches nothing.
package struct QRCodeKey: Sendable, Hashable {
    /// The key bytes.
    package let bytes: [UInt8]

    /// The key length.
    package static let length = 32

    /// Checks the length.
    package init(validating bytes: [UInt8]) throws(QRCodeError) {
        guard bytes.count == Self.length else {
            throw .truncated
        }
        self.bytes = bytes
    }

    /// The bytes of a held Ed25519 key.
    package init(_ key: Ed25519PublicKey) {
        bytes = key.bytes
    }

    /// The unpadded Base64 form, as the key appears in key objects.
    package var base64: String { Base64.encode(bytes) }
}

/// The random secret of a code, echoed by the scanning device in `m.key.verification.start` with method
/// `m.reciprocate.v1`.
package struct QRSharedSecret: Sendable, Equatable {
    /// The secret bytes.
    package let bytes: [UInt8]

    /// The shortest secret accepted from a scanned code; the spec suggests about eight bytes.
    package static let minimumLength = 8
    /// The length Fabric generates.
    package static let generatedLength = 16

    /// Checks the minimum length.
    package init(validating bytes: [UInt8]) throws(QRCodeError) {
        guard bytes.count >= Self.minimumLength else {
            throw .sharedSecretTooShort(bytes.count)
        }
        self.bytes = bytes
    }

    /// A fresh secret from the system CSPRNG.
    package static func generate() -> QRSharedSecret {
        var generator = SystemRandomNumberGenerator()
        return generate(using: &generator)
    }

    /// A fresh secret drawn from `generator`.
    package static func generate(using generator: inout some RandomNumberGenerator) -> QRSharedSecret {
        QRSharedSecret(checked: RandomBytes.bytes(count: generatedLength, using: &generator))
    }

    /// The unpadded Base64 form sent in the reciprocate message.
    package var base64: String { Base64.encode(bytes) }

    /// Whether the `secret` of a reciprocate message (padded or unpadded Base64) is this secret, compared in
    /// constant time.
    package func matches(base64 text: String) -> ByteEquality {
        guard let received = try? Base64.decode(text) else {
            return .different
        }
        return ConstantTime.equal(bytes, received)
    }

    /// Wraps generated bytes of the generated length.
    private init(checked bytes: [UInt8]) {
        self.bytes = bytes
    }
}

/// A cursor over the bytes after the prefix.
private struct ByteReader {
    /// The bytes not read yet.
    private(set) var rest: [UInt8]

    /// A reader over `bytes`.
    init(_ bytes: ArraySlice<UInt8>) {
        rest = Array(bytes)
    }

    /// The next byte.
    mutating func byte() throws(QRCodeError) -> UInt8 {
        guard let first = rest.first else {
            throw .truncated
        }
        rest.removeFirst()
        return first
    }

    /// The next `count` bytes.
    mutating func bytes(_ count: Int) throws(QRCodeError) -> [UInt8] {
        guard rest.count >= count else {
            throw .truncated
        }
        defer { rest.removeFirst(count) }
        return Array(rest.prefix(count))
    }
}

/// Why a scanned segment is not a usable verification code.
package enum QRCodeError: Error, Sendable, Equatable {
    /// The segment does not start with `MATRIX`.
    case notAVerificationCode
    /// The version byte is not 0x02.
    case unsupportedVersion(UInt8)
    /// The mode byte is not 0x00, 0x01 or 0x02.
    case unknownMode(UInt8)
    /// The segment ends before the flow ID or the keys are complete.
    case truncated
    /// The flow ID length is zero.
    case emptyFlowId
    /// The flow ID does not fit the two length bytes.
    case flowIdTooLong(Int)
    /// The flow ID bytes are not UTF-8.
    case flowIdNotUTF8
    /// Fewer than eight bytes remain for the shared secret.
    case sharedSecretTooShort(Int)
}
