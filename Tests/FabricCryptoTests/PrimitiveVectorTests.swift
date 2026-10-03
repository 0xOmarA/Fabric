import FabricCore
import FabricCrypto
import Testing

/// Static vectors for the primitives (EI 4.1 level L4, the weakest oracle: arithmetic and encodings only,
/// nothing about protocol use). The vectors are the ones printed in RFC 5869, RFC 7748, RFC 8032 and NIST
/// SP 800-38A; the PBKDF2-HMAC-SHA-512 vectors were also recomputed with Python's `hashlib`.
struct PrimitiveVectorTests {
    /// One HKDF vector of RFC 5869 appendix A.
    private struct HKDFVector {
        /// Input keying material.
        let ikm: String
        /// Salt; empty means the default salt.
        let salt: String
        /// Context information.
        let info: String
        /// Output length.
        let length: Int
        /// Expected output keying material.
        let okm: String
    }

    /// RFC 5869 test cases 1 to 3 (SHA-256).
    private static let hkdfVectors = [
        HKDFVector(
            ikm: String(repeating: "0b", count: 22), salt: "000102030405060708090a0b0c", info: "f0f1f2f3f4f5f6f7f8f9",
            length: 42,
            okm: "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"),
        HKDFVector(
            ikm: (0x00...0x4F).map { Hex.string([UInt8($0)]) }.joined(),
            salt: (0x60...0xAF).map { Hex.string([UInt8($0)]) }.joined(),
            info: (0xB0...0xFF).map { Hex.string([UInt8($0)]) }.joined(), length: 82,
            okm: "b11e398dc80327a1c8e7f78c596a49344f012eda2d4efad8a050cc4c19afa97c59045a99cac7827271cb41c65e590e09da3275600c2f09b8367793a9aca3db71cc30c58179ec3e87c14c01d5c1f3434f1d87"
        ),
        HKDFVector(
            ikm: String(repeating: "0b", count: 22), salt: "", info: "", length: 42,
            okm: "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8"),
    ]

    /// HKDF-SHA-256 reproduces the three SHA-256 test cases of RFC 5869, including the empty salt that
    /// means HashLen zero bytes.
    @Test func hkdfMatchesRfc5869() throws {
        // Arrange
        let vectors = Self.hkdfVectors

        // Act
        let outputs = try vectors.map { vector in
            let salt: HKDFSalt = vector.salt.isEmpty ? .zero : .key(SecretBytes(Hex.bytes(vector.salt)))
            return HKDF.sha256(
                input: SecretBytes(Hex.bytes(vector.ikm)), salt: salt, info: Hex.bytes(vector.info),
                length: try HKDFOutputLength(vector.length)
            ).revealed
        }

        // Assert
        #expect(outputs.map(Hex.string) == vectors.map(\.okm))
    }

    /// HMAC-SHA-256 reproduces RFC 4231 test cases 1, 2 and 6 (a key longer than the block, hashed first),
    /// and verification accepts the 8-byte truncation Olm uses and refuses a changed or empty tag.
    @Test func hmacMatchesRfc4231() {
        // Arrange
        let cases = [
            (Array(repeating: UInt8(0x0B), count: 20), "Hi There", "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7"),
            (Array("Jefe".utf8), "what do ya want for nothing?", "5bdcc146bf60754e6a042426089575c75a003f089d2739839dec58b964ec3843"),
            (
                Array(repeating: UInt8(0xAA), count: 131), "Test Using Larger Than Block-Size Key - Hash Key First",
                "60e431591ee0b67f0d8a26aacbf5b77f8e0bc6213728c5140546040f0ee37f54"
            ),
        ]
        let key = SecretBytes(Array("Jefe".utf8))
        let message = Array("what do ya want for nothing?".utf8)

        // Act
        let tags = cases.map { HMACSHA256.tag(key: SecretBytes($0.0), message: Array($0.1.utf8)) }
        let truncated = HMACSHA256.verify(Hex.bytes("5bdcc146bf60754e"), key: key, message: message)
        let changed = HMACSHA256.verify(Hex.bytes("5bdcc146bf60754f"), key: key, message: message)
        let empty = HMACSHA256.verify([], key: key, message: message)

        // Assert
        #expect(tags.map(Hex.string) == cases.map(\.2))
        #expect([truncated, changed, empty] == [.equal, .different, .different])
    }

    /// HKDF refuses output lengths outside what RFC 5869 allows for SHA-256.
    @Test func hkdfRefusesLengthsOutsideTheRfcRange() {
        // Arrange
        let lengths = [0, -1, 8_161]

        // Act
        let failures = lengths.map { length in
            Result { () throws(HKDFError) in try HKDFOutputLength(length) }
        }

        // Assert
        #expect(failures.map { try? $0.get() }.allSatisfy { $0 == nil })
        #expect((try? HKDFOutputLength(8_160))?.value == 8_160)
    }

    /// X25519 reproduces RFC 7748 section 5.2 (including a u-coordinate with its top bit set), the
    /// Alice and Bob exchange of section 6.1, and the first iteration of the iterated test.
    @Test func x25519MatchesRfc7748Vectors() throws {
        // Arrange
        let scalarVectors = [
            (
                "a546e36bf0527c9d3b16154b82465edd62144c0ac1fc5a18506a2244ba449ac4",
                "e6db6867583030db3594c1a424b15f7c726624ec26b3353b10a903a6d0ab1c4c",
                "c3da55379de9c6908e94ea4df28d084f32eccf03491c71f754b4075577a28552"
            ),
            (
                "4b66e9d4d1b4673c5ad22691957d6af5c11b6421e0ea01d42ca4169e7918ba0d",
                "e5210f12786811d3f4b7959d0538ae2c31dbe7106fc03c3efc4cd549c715a493",
                "95cbde9476e8907d7aade45cb4b873f88b595a68799fa152e6f8f7647aac7957"
            ),
            (
                "0900000000000000000000000000000000000000000000000000000000000000",
                "0900000000000000000000000000000000000000000000000000000000000000",
                "422c8e7a6227d7bca1350b3e2bb7279f7897b87bb6854b783c60e80311ae3079"
            ),
        ]
        let alice = try Curve25519PrivateKey(
            secret: SecretBytes(Hex.bytes("77076d0a7318a57d3c16c17251b26645df4c2f87ebc0992ab177fba51db92c2a")))
        let bob = try Curve25519PrivateKey(
            secret: SecretBytes(Hex.bytes("5dab087e624a8a4b79e17f8b83800ee66f3bb1292618b6fd1c2f8b27ff88e0eb")))

        // Act
        let outputs = try scalarVectors.map { vector in
            try KeyAgreement.agree(
                try Curve25519PrivateKey(secret: SecretBytes(Hex.bytes(vector.0))),
                try Curve25519PublicKey(validating: Hex.bytes(vector.1))
            ).revealed
        }
        let aliceShared = try KeyAgreement.agree(alice, bob.publicKey).revealed
        let bobShared = try KeyAgreement.agree(bob, alice.publicKey).revealed

        // Assert
        #expect(outputs.map(Hex.string) == scalarVectors.map(\.2))
        #expect(Hex.string(alice.publicKey.bytes) == "8520f0098930a754748b7ddcb43ef75a0dbf3a0d26381af4eba4a98eaa9b4e6a")
        #expect(Hex.string(bob.publicKey.bytes) == "de9edb7d7b7dc1b4d35b61c2ece435373f8343c85b78674dadfc7e146f882b4f")
        #expect(Hex.string(aliceShared) == "4a5d9d5ba4ce2de1728e3bf480350f25e07e21c947d19e3376f09b3c1e161742")
        #expect(aliceShared == bobShared)
    }

    /// The 1,000-iteration test of RFC 7748 section 5.2 (k and u both start at 9; each round k becomes
    /// X25519(k, u) and u the old k).
    @Test func x25519ThousandIterationsMatchRfc7748() throws {
        // Arrange
        let start = Hex.bytes("0900000000000000000000000000000000000000000000000000000000000000")

        // Act
        let final = try (0..<1_000).reduce((k: start, u: start)) { state, _ in
            let output = try KeyAgreement.agree(
                try Curve25519PrivateKey(secret: SecretBytes(state.k)), try Curve25519PublicKey(validating: state.u)
            ).revealed
            return (k: output, u: state.k)
        }

        // Assert
        #expect(Hex.string(final.k) == "684cf59ba83309552800ef566f2f4d3c1c3887c49360e3875f2eb94d99532c51")
    }

    /// Ed25519 derives the public keys of RFC 8032 section 7.1 tests 1 to 3 from their seeds, accepts the
    /// printed signatures, rejects them after one flipped bit or over another message, and verifies its
    /// own (randomised) signatures.
    @Test func ed25519MatchesRfc8032Vectors() throws {
        // Arrange
        let vectors = [
            (
                "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
                "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a", "",
                "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
            ),
            (
                "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
                "3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c", "72",
                "92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00"
            ),
            (
                "c5aa8df43f9f837bedb7442f31dcb7b166d38535076f094b85ce3a2e0b4458f7",
                "fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025", "af82",
                "6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a"
            ),
        ]

        // Act
        let results = try vectors.map { vector in
            let key = try Ed25519PrivateKey(seed: SecretBytes(Hex.bytes(vector.0)))
            let message = Hex.bytes(vector.2)
            let printed = try Ed25519Signature(validating: Hex.bytes(vector.3))
            let flipped = try Ed25519Signature(validating: [printed.bytes[0] ^ 0x01] + printed.bytes.dropFirst())
            let own = try key.sign(message)
            return [
                Hex.string(key.publicKey.bytes) == vector.1,
                key.publicKey.verifies(printed, over: message) == .valid,
                key.publicKey.verifies(flipped, over: message) == .invalid,
                key.publicKey.verifies(printed, over: message + [0]) == .invalid,
                key.publicKey.verifies(own, over: message) == .valid,
            ]
        }

        // Assert
        #expect(results == Array(repeating: [true, true, true, true, true], count: 3))
    }

    /// AES-256-CBC reproduces NIST SP 800-38A F.2.5 (the four blocks precede the PKCS#7 padding block) and
    /// decrypts its own output back to the plaintext.
    @Test func aesCbcMatchesNistSp80038aVectors() throws {
        // Arrange
        let key = try AES256Key(SecretBytes(Hex.bytes(Self.nistKey)))
        let iv = try AESBlock(Hex.bytes("000102030405060708090a0b0c0d0e0f"))
        let plaintext = Hex.bytes(Self.nistPlaintext)

        // Act
        let ciphertext = try AESCBC.encrypt(key: key, iv: iv, plaintext: plaintext)
        let decrypted = try AESCBC.decrypt(key: key, iv: iv, ciphertext: ciphertext).revealed

        // Assert
        #expect(
            Hex.string(Array(ciphertext.prefix(64)))
                == "f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d39f23369a9d9bacfa530e26304231461b2eb05e2c39be9fcda6c19078c6a9d1b"
        )
        #expect(ciphertext.count == 80)
        #expect(decrypted == plaintext)
    }

    /// AES-256-CBC refuses malformed PKCS#7 padding, empty input and partial blocks instead of guessing.
    @Test func aesCbcRefusesMalformedPaddingAndLengths() throws {
        // Arrange
        let key = try AES256Key(SecretBytes(Hex.bytes(Self.nistKey)))
        let iv = try AESBlock(Array(repeating: 7, count: 16))
        let unpadded = Hex.bytes(
            "f58c4c04d6e5f1ba779eabfb5f7bfbd69cfc4e967edb808d679f777bc6702c7d39f23369a9d9bacfa530e26304231461b2eb05e2c39be9fcda6c19078c6a9d1b"
        )

        // Act
        let outcomes = [unpadded, [], Array(unpadded.prefix(20))].map { ciphertext in
            Result { () throws(CipherError) in try AESCBC.decrypt(key: key, iv: iv, ciphertext: ciphertext) }
                .map(\.revealed)
        }

        // Assert
        #expect(outcomes.map(Self.failure) == [.badPadding, .invalidCiphertextLength(0), .invalidCiphertextLength(20)])
    }

    /// AES-256-CTR reproduces NIST SP 800-38A F.5.5, and processing the same stream in uneven chunks at
    /// explicit offsets yields the same bytes.
    @Test func aesCtrMatchesNistSp80038aVectorsInAnyChunking() throws {
        // Arrange
        let key = try AES256Key(SecretBytes(Hex.bytes(Self.nistKey)))
        let counter = try AESBlock(Hex.bytes("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff"))
        let plaintext = Hex.bytes(Self.nistPlaintext)
        let cuts = [0, 5, 16, 17, 40, 64]

        // Act
        let whole = try AESCTR.apply(key: key, iv: counter, to: plaintext)
        let chunked = try zip(cuts, cuts.dropFirst()).flatMap { start, end in
            try AESCTR.apply(key: key, iv: counter, offset: UInt64(start), to: Array(plaintext[start..<end]))
        }

        // Assert
        #expect(
            Hex.string(whole)
                == "601ec313775789a5b7a7f504bbf3d228f443e3ca4d62b59aca84e990cacaf5c52b0930daa23de94ce87017ba2d84988ddfc9c58db67aada613c2dd08457941a6"
        )
        #expect(chunked == whole)
    }

    /// The CTR counter is a full 128-bit big-endian counter: crossing the low 64 bits carries into the
    /// high half, as CommonCrypto's one-shot stream does.
    @Test func aesCtrCounterCarriesAcross64Bits() throws {
        // Arrange
        let key = try AES256Key(SecretBytes(Array(repeating: 0x42, count: 32)))
        let counter = try AESBlock(Array(repeating: 0, count: 7) + [1] + Array(repeating: 0xFF, count: 8))
        let input = Array(repeating: UInt8(0), count: 48)

        // Act
        let stream = try AESCTR.apply(key: key, iv: counter, to: input)
        let third = try AESCTR.apply(key: key, iv: counter, offset: 32, to: Array(repeating: 0, count: 16))
        let restarted = try AESCTR.apply(
            key: key, iv: try AESBlock(Array(repeating: 0, count: 7) + [2] + Array(repeating: 0, count: 7) + [1]),
            to: Array(repeating: 0, count: 16))

        // Assert
        #expect(Array(stream.suffix(16)) == third)
        #expect(third == restarted)
    }

    /// PBKDF2-HMAC-SHA-512 reproduces the published "password"/"salt" vectors for 1, 2 and 4,096 rounds.
    @Test func pbkdf2Sha512MatchesReferenceVectors() throws {
        // Arrange
        let expected = [
            1: "867f70cf1ade02cff3752599a3a53dc4af34c7a669815ae5d513554e1c8cf252c02d470a285a0501bad999bfe943c08f050235d7d68b1da55e63f73b60a57fce",
            2: "e1d9c16aa681708a45f5c7c4e215ceb66e011a2e9f0040713f18aefdb866d53cf76cab2868a39b9f7840edce4fef5a82be67335c77a6068e04112754f27ccf4e",
            4_096: "d197b1b33db0143e018b12f3d1d1479e6cdebdcc97c5c0f87f6902e072f457b5143f30602641b3d55cd335988cb36b84376060ecd532e039b742a239434af2d5",
        ]

        // Act
        let derived = try expected.keys.sorted().map { rounds in
            try PBKDF2.sha512(
                password: SecretBytes(Array("password".utf8)), salt: Array("salt".utf8), rounds: try PBKDF2Rounds(rounds),
                length: 64
            ).revealed
        }

        // Assert
        #expect(derived.map(Hex.string) == expected.keys.sorted().compactMap { expected[$0] })
    }

    /// The NIST SP 800-38A AES-256 key.
    private static let nistKey = "603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4"
    /// The NIST SP 800-38A four-block plaintext.
    private static let nistPlaintext =
        "6bc1bee22e409f96e93d7e117393172aae2d8a571e03ac9c9eb76fac45af8e5130c81c46a35ce411e5fbc1191a0a52eff69f2445df4f9b17ad2b417be66c3710"

    /// The error of a failed result, or nil when it succeeded.
    private static func failure<Success>(_ result: Result<Success, CipherError>) -> CipherError? {
        switch result {
        case .success: nil
        case .failure(let error): error
        }
    }
}
