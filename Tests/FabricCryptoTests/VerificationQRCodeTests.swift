import FabricCore
import FabricCrypto
import FabricTestTime
import Testing

/// The verification QR codec (EI 4.1 level L4: the spec's example bytes; the fuzz cases are the 4.3 rows).
struct VerificationQRCodeTests {
    /// The spec's example segment: "MATRIX", version 0x02, mode 0x00, a 45-byte ID starting `!ABCD`, the
    /// first key 00..1F, the second key 10..2F and the secret 20..27; the codec writes exactly those bytes,
    /// reads them back, and the keys and secret have the spec's Base64 forms.
    @Test func qrCodeMatchesTheSpecExampleBytes() throws {
        // Arrange
        let flowId = "!ABCD" + String(repeating: "x", count: 40)
        let first = try QRCodeKey(validating: Array(0x00...0x1F))
        let second = try QRCodeKey(validating: Array(0x10...0x2F))
        let secret = try QRSharedSecret(validating: Array(0x20...0x27))
        let expected: [UInt8] = [0x4D, 0x41, 0x54, 0x52, 0x49, 0x58, 0x02, 0x00, 0x00, 0x2D, 0x21, 0x41, 0x42, 0x43, 0x44]
            + Array(repeating: 0x78, count: 40) + Array(0x00...0x1F) + Array(0x10...0x2F) + Array(0x20...0x27)

        // Act
        let code = try VerificationQRCode(mode: .verifyingAnotherUser, flowId: flowId, firstKey: first, secondKey: second, sharedSecret: secret)
        let decoded = try VerificationQRCode(decoding: expected)

        // Assert
        #expect(code.encoded == expected)
        #expect(decoded == code)
        #expect(decoded.mode == .verifyingAnotherUser)
        #expect(decoded.flowId == flowId)
        #expect(decoded.firstKey.base64.hasPrefix("AAECAwQFBg"))
        #expect(decoded.secondKey.base64.hasPrefix("EBESExQVFh"))
        #expect(decoded.sharedSecret.base64 == "ICEiIyQlJic")
        #expect(decoded.sharedSecret.matches(base64: "ICEiIyQlJic=") == .equal)
        #expect(decoded.sharedSecret.matches(base64: "ICEiIyQlJig") == .different)
    }

    /// Each malformed segment fails with its own case: another prefix, version 0x01, mode 0x03, a cut-off
    /// ID, an empty ID, an ID that is not UTF-8, keys cut short, and a secret under eight bytes.
    @Test func malformedQrSegmentsFailWithTypedErrors() throws {
        // Arrange
        let valid = try VerificationQRCode(
            mode: .selfVerifyingUntrustedMaster, flowId: "txn1", firstKey: try QRCodeKey(validating: Array(repeating: 1, count: 32)),
            secondKey: try QRCodeKey(validating: Array(repeating: 2, count: 32)), sharedSecret: try QRSharedSecret(validating: Array(repeating: 3, count: 8))
        ).encoded
        let header = Array("MATRIX".utf8)
        let cases: [[UInt8]] = [
            Array("MATRIZ".utf8) + valid.dropFirst(6),
            header + [0x01] + valid.dropFirst(7),
            header + [0x02, 0x03] + valid.dropFirst(8),
            header + [0x02, 0x00, 0x00, 0x09] + Array("txn1".utf8),
            header + [0x02, 0x00, 0x00, 0x00] + valid.dropFirst(14),
            header + [0x02, 0x00, 0x00, 0x02, 0xC3, 0x28] + valid.dropFirst(14),
            Array(valid.prefix(14 + 40)),
            Array(valid.dropLast(1)),
        ]

        // Act
        let errors = cases.map(Self.error(decoding:))

        // Assert
        #expect(
            errors == [
                .notAVerificationCode, .unsupportedVersion(0x01), .unknownMode(0x03), .truncated, .emptyFlowId, .flowIdNotUTF8, .truncated,
                .sharedSecretTooShort(7),
            ])
    }

    /// Ten thousand random segments and single-byte mutations of valid ones never crash: each either fails
    /// with a `QRCodeError` or decodes to a code that re-encodes to exactly the input.
    @Test func fuzzedQrSegmentsDecodeToTypedErrorsOrRoundTrip() throws {
        // Arrange
        var generator = SplitMix64(seed: 0x9C0DE)
        let valid = try VerificationQRCode(
            mode: .selfVerifyingTrustedMaster, flowId: "$event:fabric.test", firstKey: try QRCodeKey(validating: Array(repeating: 9, count: 32)),
            secondKey: try QRCodeKey(validating: Array(repeating: 8, count: 32)), sharedSecret: QRSharedSecret.generate(using: &generator)
        ).encoded
        let inputs = (0..<10_000).map { index -> [UInt8] in
            guard index % 2 == 0 else {
                return Array("MATRIX".utf8) + RandomBytes.bytes(count: Int(generator.next() % 120), using: &generator)
            }
            let position = Int(generator.next() % UInt64(valid.count))
            let replacement = UInt8(truncatingIfNeeded: generator.next())
            return valid.enumerated().map { $0.offset == position ? replacement : $0.element }
        }

        // Act
        let outcomes = inputs.map { input -> Bool in
            do {
                return try VerificationQRCode(decoding: input).encoded == input
            } catch {
                return true
            }
        }
        let decodedCount = inputs.filter { (try? VerificationQRCode(decoding: $0)) != nil }.count

        // Assert
        #expect(outcomes.allSatisfy { $0 })
        #expect(decodedCount > 1_000)
        #expect(decodedCount < 10_000)
    }

    /// The error a segment decodes to, or nil when it decodes.
    private static func error(decoding bytes: [UInt8]) -> QRCodeError? {
        do {
            _ = try VerificationQRCode(decoding: bytes)
            return nil
        } catch {
            return error
        }
    }
}
