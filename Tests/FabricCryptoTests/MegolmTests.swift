import FabricCore
import FabricCrypto
import Testing

/// Megolm behaviour of Fabric against itself (weaker oracle; vodozemac checks the same session keys,
/// exports and messages in `FabricInteropTests`).
struct MegolmTests {
    /// A ratchet at `index` with fixed contents.
    private static func ratchet(at index: UInt32, fill: UInt8) throws -> MegolmRatchet {
        try MegolmRatchet(parts: SecretBytes(Array(repeating: fill, count: 128)), index: MessageIndex(index))
    }

    /// Jumping the ratchet gives the same value as stepping one index at a time, for every jump between two
    /// indices of the 33 around a part boundary: R3 carrying into R2 (2^8), a later R2 carry (512), R2 into R1
    /// (2^16) and R1 into R0 (2^24). The enumeration starts inside and outside every carry, so each digit of the
    /// counter is both stepped and skipped; the long jumps are checked against vodozemac below.
    @Test(arguments: [256, 512, 65_536, 16_777_216] as [UInt32]) func ratchetJumpEqualsStepByStep(boundary: UInt32) throws {
        // Arrange
        let first = try Self.ratchet(at: boundary - 16, fill: 0x5A)
        let stepped = (0..<32).reduce(into: [first]) { ratchets, _ in
            ratchets.append(ratchets[ratchets.count - 1].advanced())
        }
        let pairs = stepped.indices.flatMap { from in stepped.indices[from...].map { to in JumpPair(from: from, to: to) } }

        // Act
        let mismatched = pairs.filter { pair in
            let jumped = stepped[pair.from].advanced(to: stepped[pair.to].index)
            return jumped.index != stepped[pair.to].index || jumped.parts.revealed != stepped[pair.to].parts.revealed
        }

        // Assert
        #expect(stepped.map(\.index.value) == Array((boundary - 16)...(boundary + 16)))
        #expect(pairs.count == 561)
        #expect(mismatched.isEmpty, "jumps that differ from stepping: \(mismatched.prefix(5))")
    }

    /// Long jumps from index 250, across up to three R2 carries, the 2^16 boundary and the 2^24 boundary, give the
    /// ratchet vodozemac gives (third-party oracle): the values were written once by `InboundGroupSession.export_at`
    /// on a session imported at index 250 with every byte 0x5A, so no long walk runs here.
    @Test func ratchetLongJumpsMatchVodozemacKnownAnswers() throws {
        // Arrange
        let start = try Self.ratchet(at: 250, fill: 0x5A)
        let expected: [(UInt32, String)] = [
            (1_000, "5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"
                + "c6071a41ec8150614d39fc44629b62bd2870bee00d68d14fa308e94727628f8f80014fbf235cb538a36812f3eff1576aad5f75b6c0bb4aa924b7c927c08e1d89"),
            (65_535, "5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a"
                + "cf35a5f295ab497df605c53b37313bb645bfe032d2b4c2b99634699d80c6c5bde1278548b56e2811b0e8808a54d6518b596e29a185bdbad89c0bd7419b50524a"),
            (65_536, "5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5ad135461faae19c2be32a6ae43db70d12e1c6666a5756c6cad05426e6217cc1c6"
                + "e434e3e5b00ff7f5cee416e79ea8f37ee8412270ba41fa4dc9d1c76972b16260fa154d2a44bc5922767cbf65e40c9bbaeed5eda4db819f566afb539975b8d32d"),
            (65_800, "5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5a5ad135461faae19c2be32a6ae43db70d12e1c6666a5756c6cad05426e6217cc1c6"
                + "4c0cfb42c33ed66e6edf5c5432baac1c2d35c45618cdbf56ac26571668736c78648e8d92da022039ac0f31e275d82258f87f2dc579c5fb6d74f1d1e8669d36d0"),
            (16_777_300, "dee608825e1622b7903718ab16e2cedfea7737f626b1966ff864b2005b26cb18d135461faae19c2be32a6ae43db70d12e1c6666a5756c6cad05426e6217cc1c6"
                + "e434e3e5b00ff7f5cee416e79ea8f37ee8412270ba41fa4dc9d1c76972b16260f807108709c883315cd477fdab503046594834051a5ce6a2033e4fa37852058b")
        ]

        // Act
        let jumped = expected.map { start.advanced(to: MessageIndex($0.0)) }

        // Assert
        #expect(jumped.map(\.index.value) == expected.map(\.0))
        #expect(jumped.map { Hex.string($0.parts.revealed) } == expected.map(\.1))
    }

    /// Jumping in two hops through the 2^24 boundary equals one jump, and a jump can start from any index.
    @Test func ratchetJumpsComposeAcrossTheTopBoundary() throws {
        // Arrange
        let start = try Self.ratchet(at: 16_777_000, fill: 0xA5)
        let target = MessageIndex(16_777_300)

        // Act
        let direct = start.advanced(to: target)
        let viaBoundary = start.advanced(to: MessageIndex(16_777_216)).advanced(to: target)
        let stepped = (0..<300).reduce(start) { ratchet, _ in ratchet.advanced() }

        // Assert
        #expect(direct.parts.revealed == viaBoundary.parts.revealed)
        #expect(direct.parts.revealed == stepped.parts.revealed)
    }

    /// The own inbound copy and a copy made from the signed session key decrypt every message; the index
    /// advances once per message and the plaintext and index come back.
    @Test func outboundMessagesDecryptWithSessionKeyAndOwnCopy() async throws {
        // Arrange
        var generator = SeededGenerator(seed: 11)
        let outbound = try Megolm.newOutbound(using: &generator)
        let fromKey = try Megolm.inbound(from: try Megolm.sessionKey(outbound))
        let ownCopy = Megolm.inbound(fromOutbound: outbound)
        let encryptions = try (0..<5).reduce(into: [MegolmEncryption]()) { list, number in
            list.append(try Megolm.encrypt(list.last?.successor ?? outbound, Array("event \(number)".utf8)))
        }
        let cache = MegolmRatchetCache()

        // Act
        var decrypted: [MegolmDecryption] = []
        for encryption in encryptions.reversed() {
            decrypted.append(try await Megolm.decrypt(fromKey, encryption.message, cache: cache))
        }
        let own = try Megolm.decryptNow(ownCopy, encryptions[3].message, cache: MegolmRatchetCache())

        // Assert
        #expect(encryptions.map(\.index.value) == [0, 1, 2, 3, 4])
        #expect(decrypted.map(\.index.value) == [4, 3, 2, 1, 0])
        #expect(decrypted.map(\.plaintext.revealed) == (0..<5).reversed().map { Array("event \($0)".utf8) })
        #expect(own.plaintext.revealed == Array("event 3".utf8))
        #expect(fromKey.sessionId == outbound.sessionId)
        #expect(fromKey.origin == .signedSessionKey)
    }

    /// An export at index 2 decrypts index 2 onwards and refuses index 1, and an export below the copy's
    /// first index is refused.
    @Test func exportStartsAtItsIndex() throws {
        // Arrange
        var generator = SeededGenerator(seed: 12)
        let outbound = try Megolm.newOutbound(using: &generator)
        let inbound = Megolm.inbound(fromOutbound: outbound)
        let first = try Megolm.encrypt(outbound, Array("zero".utf8))
        let second = try Megolm.encrypt(first.successor, Array("one".utf8))
        let third = try Megolm.encrypt(second.successor, Array("two".utf8))

        // Act
        let exported = try Megolm.inbound(importing: try Megolm.export(inbound, at: MessageIndex(2)))
        let decrypted = try Megolm.decryptNow(exported, third.message, cache: MegolmRatchetCache())
        let tooEarly = Result { () throws(MegolmError) in
            try Megolm.decryptNow(exported, second.message, cache: MegolmRatchetCache())
        }
        let exportBelow = Result { () throws(MegolmError) in try Megolm.export(exported, at: MessageIndex(1)) }

        // Assert
        #expect(exported.firstKnownIndex == MessageIndex(2))
        #expect(exported.origin == .exportedKey)
        #expect(decrypted.plaintext.revealed == Array("two".utf8))
        #expect(OlmTests.error(of: tooEarly) == .unknownMessageIndex(firstKnown: MessageIndex(2)))
        #expect(OlmTests.error(of: exportBelow) == .unknownMessageIndex(firstKnown: MessageIndex(2)))
    }

    /// A session key with a tampered signature or ratchet is refused, a message signed by another session
    /// fails the signature check and a flipped ciphertext byte fails the signature before the MAC.
    @Test func tamperedKeysAndMessagesAreRefused() throws {
        // Arrange
        var generator = SeededGenerator(seed: 13)
        let outbound = try Megolm.newOutbound(using: &generator)
        let other = try Megolm.newOutbound(using: &generator)
        let keyBytes = try Megolm.sessionKey(outbound).bytes.revealed
        let tamperedSignature = keyBytes.enumerated().map { $0.offset == 228 ? $0.element ^ 1 : $0.element }
        let tamperedRatchet = keyBytes.enumerated().map { $0.offset == 10 ? $0.element ^ 1 : $0.element }
        let inbound = Megolm.inbound(fromOutbound: outbound)
        let foreign = try Megolm.encrypt(other, Array("x".utf8)).message
        let message = try Megolm.encrypt(outbound, Array("y".utf8)).message
        let flipped = message.bytes.enumerated().map { $0.offset == 6 ? $0.element ^ 1 : $0.element }

        // Act
        let keyOutcomes = [tamperedSignature, tamperedRatchet].map { bytes in
            Result { () throws(MegolmError) in try Megolm.inbound(from: try MegolmSessionKey(decoding: SecretBytes(bytes))) }
        }
        let foreignOutcome = Result { () throws(MegolmError) in
            try Megolm.decryptNow(inbound, foreign, cache: MegolmRatchetCache())
        }
        let flippedOutcome = Result { () throws(MegolmError) in
            try Megolm.decryptNow(inbound, try MegolmMessage(decoding: flipped), cache: MegolmRatchetCache())
        }

        // Assert
        #expect(keyOutcomes.map(OlmTests.error) == [.badSignature, .badSignature])
        #expect(OlmTests.error(of: foreignOutcome) == .badSignature)
        #expect(OlmTests.error(of: flippedOutcome) == .badSignature)
    }

    /// The cache serves the copy it was filled from and misses for a different copy of the same session,
    /// so a better copy never decrypts with a ratchet derived from another one.
    @Test func ratchetCacheServesOnlyTheCopyItWasFilledFrom() throws {
        // Arrange
        var generator = SeededGenerator(seed: 14)
        let outbound = try Megolm.newOutbound(using: &generator)
        let early = Megolm.inbound(fromOutbound: outbound)
        let encryptions = try (0..<4).reduce(into: [MegolmEncryption]()) { list, number in
            list.append(try Megolm.encrypt(list.last?.successor ?? outbound, Array("e\(number)".utf8)))
        }
        let late = try Megolm.inbound(importing: try Megolm.export(early, at: MessageIndex(2)))
        let cache = MegolmRatchetCache()

        // Act
        let fromEarly = try Megolm.decryptNow(early, encryptions[3].message, cache: cache)
        let fromLate = try Megolm.decryptNow(late, encryptions[3].message, cache: cache)
        let backwards = try Megolm.decryptNow(early, encryptions[1].message, cache: cache)

        // Assert
        #expect(cache.count == 2)
        #expect(fromEarly.plaintext.revealed == Array("e3".utf8))
        #expect(fromLate.plaintext.revealed == Array("e3".utf8))
        #expect(backwards.plaintext.revealed == Array("e1".utf8))
        #expect(Megolm.connection(from: early, to: late) == .connects)
        #expect(Megolm.connection(from: late, to: early) == .disjoint)
    }

    /// Outbound and inbound states survive their persisted layouts: the restored outbound session
    /// encrypts at the same index with the same key, and the restored inbound copy decrypts it.
    @Test func persistedMegolmStatesRoundTrip() throws {
        // Arrange
        var generator = SeededGenerator(seed: 15)
        let outbound = try Megolm.encrypt(try Megolm.newOutbound(using: &generator), Array("a".utf8)).successor
        let inbound = try Megolm.inbound(importing: try Megolm.export(Megolm.inbound(fromOutbound: outbound), at: MessageIndex(1)))

        // Act
        let restoredOutbound = try MegolmOutboundState(serialized: outbound.serialized())
        let restoredInbound = try MegolmInboundState(serialized: inbound.serialized())
        let encryption = try Megolm.encrypt(restoredOutbound, Array("b".utf8))
        let decrypted = try Megolm.decryptNow(restoredInbound, encryption.message, cache: MegolmRatchetCache())

        // Assert
        #expect(restoredOutbound.sessionId == outbound.sessionId)
        #expect(encryption.index == MessageIndex(1))
        #expect(restoredInbound.origin == .exportedKey)
        #expect(restoredInbound.firstKnownIndex == MessageIndex(1))
        #expect(decrypted.plaintext.revealed == Array("b".utf8))
    }
}

/// Two positions in a list of stepped ratchets: a jump from the first to the second's index.
private struct JumpPair: CustomStringConvertible {
    /// The position jumped from.
    let from: Int
    /// The position jumped to.
    let to: Int

    /// `from->to`, for a failure message.
    var description: String {
        "\(from)->\(to)"
    }
}
