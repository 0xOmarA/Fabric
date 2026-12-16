import CryptoKit
import FabricCore
import FabricCrypto
import FabricTestTime
import Foundation
import Testing

/// Public-key validation and encodings (C65). Weaker oracle: the low-order point lists of RFC 7748 and
/// libsodium and CryptoKit's own behaviour; the vodozemac agreement for the same inputs is checked in
/// `FabricInteropTests` (`lowOrderAndZeroKeysRejectedLikeVodozemac`).
struct KeyValidationTests {
    /// The five canonical u-coordinates (or y-coordinates) of small-order points as integers, plus the
    /// non-canonical spellings p and p + 1, each with and without the top bit.
    private static func smallOrderEncodings(order8: [String]) -> [[UInt8]] {
        let minusOne = [UInt8(0xEC)] + Array(repeating: 0xFF, count: 30) + [0x7F]
        let p = [UInt8(0xED)] + Array(repeating: 0xFF, count: 30) + [0x7F]
        let pPlusOne = [UInt8(0xEE)] + Array(repeating: 0xFF, count: 30) + [0x7F]
        let zero = Array(repeating: UInt8(0), count: 32)
        let one = [UInt8(1)] + Array(repeating: 0, count: 31)
        let canonical = [zero, one, minusOne, p, pPlusOne] + order8.map(Hex.bytes)
        return canonical + canonical.map { Array($0.dropLast()) + [$0[31] | 0x80] }
    }

    /// Every encoding of a low-order Curve25519 point, canonical or not and with the top bit set or not,
    /// is refused as `lowOrderPoint`; a key of the wrong length is `wrongLength`.
    @Test func lowOrderCurve25519KeysAreRefusedInEveryEncoding() {
        // Arrange
        let encodings = Self.smallOrderEncodings(order8: [
            "e0eb7a7c3b41b8ae1656e3faf19fc46ada098deb9c32b1fd866205165f49b800",
            "5f9c95bca3508c24b1d0b1559c83ef5b04445cc4581c8e86d8224eddd09f1157",
        ])

        // Act
        let outcomes = encodings.map { bytes in
            Result { () throws(KeyValidationError) in try Curve25519PublicKey(validating: bytes) }
        }
        let short = Result { () throws(KeyValidationError) in try Curve25519PublicKey(validating: [1, 2, 3]) }

        // Assert
        #expect(outcomes.count == 14)
        #expect(outcomes.allSatisfy { Self.error(of: $0) == .lowOrderPoint })
        #expect(Self.error(of: short) == .wrongLength(expected: 32, found: 3))
    }

    /// Random Curve25519 keys and generated public keys are accepted and keep their exact bytes.
    @Test func ordinaryCurve25519KeysAreAcceptedVerbatim() throws {
        // Arrange
        var generator = SplitMix64(seed: 25519)
        let random = (0..<200).map { _ in RandomBytes.bytes(count: 32, using: &generator) }

        // Act
        let keys = try random.map { try Curve25519PublicKey(validating: $0) }

        // Assert
        #expect(keys.map(\.bytes) == random)
    }

    /// CryptoKit alone accepts the identity point as an Ed25519 key and verifies the universal forgery
    /// (R = identity, S = 0) for any message; Fabric parses the key, as vodozemac does, but every
    /// small-order key fails verification, so the forgery is refused.
    @Test func smallOrderEd25519KeysParseButNeverVerify() throws {
        // Arrange
        let encodings = Self.smallOrderEncodings(order8: [
            "26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05",
            "c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a",
        ])
        let identity = [UInt8(1)] + Array(repeating: 0, count: 31)
        let forgery = identity + Array(repeating: 0, count: 32)
        let cryptoKitVerdict = try Curve25519.Signing.PublicKey(rawRepresentation: identity)
            .isValidSignature(forgery, for: Data("any message".utf8))

        // Act
        let verdicts = try encodings.map { bytes in
            try Ed25519PublicKey(validating: bytes)
                .verifies(try Ed25519Signature(validating: forgery), over: Array("any message".utf8))
        }

        // Assert
        #expect(cryptoKitVerdict)
        #expect(verdicts.count == 14)
        #expect(verdicts.allSatisfy { $0 == .invalid })
    }

    /// An Ed25519 encoding with no curve point (y = 2) is refused when parsed, as vodozemac refuses it;
    /// a real key round-trips through Base64.
    @Test func ed25519EncodingWithoutACurvePointIsRefused() throws {
        // Arrange
        let notOnCurve = [UInt8(2)] + Array(repeating: 0, count: 31)
        let real = try Ed25519PrivateKey.generate().publicKey

        // Act
        let refused = Result { () throws(KeyValidationError) in try Ed25519PublicKey(validating: notOnCurve) }
        let reparsed = try Ed25519PublicKey(base64: real.base64)

        // Assert
        #expect(Self.error(of: refused) == .notOnCurve)
        #expect(reparsed == real)
    }

    /// Base64 accepts padded and unpadded input and refuses non-canonical trailing bits, URL-safe and
    /// whitespace characters, partial or excess padding and impossible lengths.
    @Test func base64AcceptsBothPaddingsAndRefusesEverythingElse() {
        // Arrange
        let accepted = ["", "AA", "AA==", "AAA", "AAA=", "3q0", "3q0=", "/+8", "AAAA"]
        let refused: [(String, Base64Error)] = [
            ("AB", .nonCanonicalTrailingBits), ("AAB", .nonCanonicalTrailingBits), ("A", .invalidLength),
            ("AA=", .invalidPadding), ("AA===", .invalidPadding), ("A===", .invalidPadding), ("-_8", .invalidCharacter),
            (" AA", .invalidCharacter), ("AA\n", .invalidCharacter), ("AA=A", .invalidCharacter), ("Ä", .invalidCharacter),
        ]

        // Act
        let decoded = accepted.map { try? Base64.decode($0) }
        let errors = refused.map { text, _ in
            Result { () throws(Base64Error) in try Base64.decode(text) }
        }

        // Assert
        #expect(decoded.map { $0.map(Hex.string) } == ["", "00", "00", "0000", "0000", "dead", "dead", "ffef", "000000"])
        #expect(errors.map(Self.error) == refused.map(\.1))
    }

    /// The branch-free encoder and decoder agree with Foundation on 2,000 random byte strings of every
    /// length from 0 to 99.
    @Test func base64AgreesWithFoundationOnRandomData() throws {
        // Arrange
        var generator = SplitMix64(seed: 64)
        let samples = (0..<2_000).map { RandomBytes.bytes(count: $0 % 100, using: &generator) }

        // Act
        let encoded = samples.map(Base64.encode)
        let decoded = try encoded.map { try Base64.decode($0) }
        let secretDecoded = try encoded.map { try ConstantTime.decodeBase64($0).revealed }

        // Assert
        #expect(encoded == samples.map { Data($0).base64EncodedString().replacingOccurrences(of: "=", with: "") })
        #expect(decoded == samples)
        #expect(secretDecoded == samples)
    }

    /// Constant-time comparison distinguishes equal, different and different-length inputs, and the
    /// secret Base64 encoder matches the public one.
    @Test func constantTimeComparisonAndSecretEncodingAreCorrect() {
        // Arrange
        let secret = SecretBytes([1, 2, 3, 4])

        // Act
        let verdicts = [
            ConstantTime.equal(secret, [1, 2, 3, 4]), ConstantTime.equal(secret, [1, 2, 3, 5]),
            ConstantTime.equal(secret, [1, 2, 3]),
        ]
        let encoded = String(decoding: ConstantTime.encodeBase64(secret).revealed, as: UTF8.self)

        // Assert
        #expect(verdicts == [.equal, .different, .different])
        #expect(encoded == Base64.encode([1, 2, 3, 4]))
    }

    /// The error of a failed result, or nil when it succeeded.
    private static func error<Success, Failure: Error>(of result: Result<Success, Failure>) -> Failure? {
        switch result {
        case .success: nil
        case .failure(let error): error
        }
    }
}
