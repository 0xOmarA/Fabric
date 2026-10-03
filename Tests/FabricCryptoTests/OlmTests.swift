import FabricCore
import FabricCrypto
import Testing

/// Olm ratchet behaviour of Fabric against itself (weaker oracle; vodozemac checks the same limits and
/// messages in `FabricInteropTests`): session establishment, ordering, the vodozemac limits V1, V2, V8,
/// replay, the successor discipline and the persisted layout.
struct OlmTests {
    /// The plaintexts of `count` numbered messages.
    private static func numbered(_ count: Int) -> [[UInt8]] {
        (0..<count).map { Array("m\($0)".utf8) }
    }

    /// Messages encrypted in a row and the sender's session afterwards.
    private struct Sent {
        /// The sender's session after the last message.
        let session: OlmSessionState
        /// The messages in sending order.
        let messages: [OlmCiphertext]
    }

    /// Encrypts `plaintexts` in order on the sender's current chain.
    private static func send(_ plaintexts: [[UInt8]], from session: OlmSessionState, using generator: inout SeededGenerator)
        throws -> Sent
    {
        try plaintexts.reduce(Sent(session: session, messages: [])) { sent, plaintext in
            let encryption = try Olm.encrypt(sent.session, plaintext, using: &generator)
            return Sent(session: encryption.successor, messages: sent.messages + [encryption.message])
        }
    }

    /// Both sides derive the same session ID from the same three keys, the first messages are pre-key
    /// messages and, after a reply, normal messages flow both ways.
    @Test func sessionEstablishesAndSwitchesToNormalMessagesAfterReply() throws {
        // Arrange
        var generator = SeededGenerator(seed: 1)
        let unreplied = try OlmPair.established(using: &generator, replied: .no)

        // Act
        let secondFromAlice = try Olm.encrypt(unreplied.alice, Array("again".utf8), using: &generator)
        let replied = try OlmPair.established(using: &generator)
        let fromAlice = try Olm.encrypt(replied.alice, Array("normal".utf8), using: &generator)
        let decrypted = try Olm.decrypt(replied.bob, fromAlice.message)

        // Assert
        #expect(unreplied.alice.sessionId == unreplied.bob.sessionId)
        #expect(secondFromAlice.message.type == .preKey)
        #expect(fromAlice.message.type == .normal)
        #expect(decrypted.plaintext.revealed == Array("normal".utf8))
        #expect(unreplied.alice.establishment == .awaitingReply)
        #expect(unreplied.bob.establishment == .established)
    }

    /// Messages delivered newest first decrypt while at most forty keys were skipped: with 41 or 50
    /// skipped, exactly forty older messages remain decryptable and the oldest are lost (V1).
    @Test func skippedKeysAreBoundedAtFortyPerChain() throws {
        // Arrange
        var generator = SeededGenerator(seed: 2)
        let skips = [39, 40, 41, 50]

        // Act
        let recovered = try skips.map { skip in
            let pair = try OlmPair.established(using: &generator)
            let sent = try Self.send(Self.numbered(skip + 1), from: pair.alice, using: &generator)
            let newest = try Olm.decrypt(pair.bob, sent.messages[skip])
            return sent.messages.prefix(skip).reduce((session: newest.successor, count: 0)) { state, message in
                guard let decryption = try? Olm.decrypt(state.session, message) else {
                    return state
                }
                return (session: decryption.successor, count: state.count + 1)
            }.count
        }

        // Assert
        #expect(recovered == [39, 40, 40, 40])
    }

    /// A message 2,000 indices ahead of its chain decrypts and one 2,001 ahead is refused with the gap (V2).
    @Test func chainGapAbove2000IsRefused() throws {
        // Arrange
        var generator = SeededGenerator(seed: 3)
        let pair = try OlmPair.established(using: &generator)
        let sent = try Self.send(Self.numbered(2_002), from: pair.alice, using: &generator)

        // Act
        let accepted = Result { try Olm.decrypt(pair.bob, sent.messages[2_000]) }.map(\.plaintext.revealed)
        let refused = Result { () throws(OlmError) in try Olm.decrypt(pair.bob, sent.messages[2_001]) }

        // Assert
        #expect(try accepted.get() == Array("m2000".utf8))
        #expect(OlmTests.error(of: refused) == .gapTooLarge(2_001))
    }

    /// A held message survives five ratchet round trips and is lost after six, because only five
    /// receiving chains are kept (V8).
    @Test func receivingChainsAreBoundedAtFive() throws {
        // Arrange
        var generator = SeededGenerator(seed: 4)
        let turns = [3, 4, 5, 6, 8]

        // Act
        let outcomes = try turns.map { count in
            var pair = try OlmPair.established(using: &generator)
            let held = try Olm.encrypt(pair.alice, Array("held".utf8), using: &generator)
            pair.alice = held.successor
            for _ in 0..<count {
                let fromAlice = try Olm.encrypt(pair.alice, Array("a".utf8), using: &generator)
                pair.alice = fromAlice.successor
                pair.bob = try Olm.decrypt(pair.bob, fromAlice.message).successor
                let fromBob = try Olm.encrypt(pair.bob, Array("b".utf8), using: &generator)
                pair.bob = fromBob.successor
                pair.alice = try Olm.decrypt(pair.alice, fromBob.message).successor
            }
            return (try? Olm.decrypt(pair.bob, held.message))?.plaintext.revealed
        }

        // Assert
        #expect(outcomes == [Array("held".utf8), Array("held".utf8), Array("held".utf8), nil, nil])
    }

    /// Decrypting the same message a second time is refused as an unavailable message key (V3), and the
    /// refused attempt leaves the caller's state able to decrypt the next message.
    @Test func replayedMessageIsRefusedAndLeavesStateUsable() throws {
        // Arrange
        var generator = SeededGenerator(seed: 5)
        let pair = try OlmPair.established(using: &generator)
        let sent = try Self.send(Self.numbered(2), from: pair.alice, using: &generator)
        let first = try Olm.decrypt(pair.bob, sent.messages[0])

        // Act
        let replay = Result { () throws(OlmError) in try Olm.decrypt(first.successor, sent.messages[0]) }
        let next = try Olm.decrypt(first.successor, sent.messages[1])

        // Assert
        #expect(OlmTests.error(of: replay) == .messageKeyUnavailable)
        #expect(next.plaintext.revealed == Array("m1".utf8))
    }

    /// A flipped ciphertext byte fails the MAC, a pre-key message for another session is refused, and the
    /// wrong one-time key or sender key never creates a session.
    @Test func corruptedAndMisdirectedMessagesAreRefused() throws {
        // Arrange
        var generator = SeededGenerator(seed: 6)
        let pair = try OlmPair.established(using: &generator)
        let other = try OlmPair.established(using: &generator, replied: .no)
        let message = try Olm.encrypt(pair.alice, Array("x".utf8), using: &generator).message
        let flippedBytes = message.bytes.enumerated().map { $0.offset == message.bytes.count - 12 ? $0.element ^ 1 : $0.element }
        let foreignPreKey = try Olm.encrypt(other.alice, Array("y".utf8), using: &generator).message
        guard case .preKey(let preKey) = foreignPreKey else {
            throw OlmPair.PairError.unexpectedMessageType
        }
        let wrongKey = try Curve25519PrivateKey.generate(using: &generator)

        // Act
        let corrupted = Result { () throws(OlmError) in try Olm.decrypt(pair.bob, try OlmMessage(decoding: flippedBytes)) }
        let misdirected = Result { () throws(OlmError) in try Olm.decrypt(pair.bob, foreignPreKey) }
        let unknownKey = Result { () throws(OlmError) in
            try Olm.createInbound(
                other.bobAccount, peerIdentity: other.aliceAccount.identityKey.publicKey, message: preKey,
                oneTimeKey: wrongKey)
        }
        let wrongSender = Result { () throws(OlmError) in
            try Olm.createInbound(
                other.bobAccount, peerIdentity: pair.aliceAccount.identityKey.publicKey, message: preKey,
                oneTimeKey: wrongKey)
        }

        // Assert
        #expect(OlmTests.error(of: corrupted) == .badMac)
        #expect(OlmTests.error(of: misdirected) == .sessionMismatch)
        #expect(OlmTests.error(of: unknownKey) == .unknownOneTimeKey)
        #expect(OlmTests.error(of: wrongSender) == .identityKeyMismatch)
        #expect(Olm.matches(other.bob, preKey) == .matches)
        #expect(Olm.matches(pair.bob, preKey) == .differs)
    }

    /// A session restored from its persisted layout continues exactly where the original was: with the
    /// same random draws it produces byte-identical messages and decrypts the same skipped message.
    @Test func persistedSessionContinuesIdentically() throws {
        // Arrange
        var generator = SeededGenerator(seed: 7)
        let pair = try OlmPair.established(using: &generator)
        let sent = try Self.send(Self.numbered(3), from: pair.alice, using: &generator)
        let bobAfterNewest = try Olm.decrypt(pair.bob, sent.messages[2]).successor
        var originalDraws = SeededGenerator(seed: 70)
        var restoredDraws = SeededGenerator(seed: 70)

        // Act
        let restoredBob = try OlmSessionState(serialized: bobAfterNewest.serialized())
        let original = try Olm.encrypt(bobAfterNewest, Array("z".utf8), using: &originalDraws)
        let restored = try Olm.encrypt(restoredBob, Array("z".utf8), using: &restoredDraws)
        let skipped = try Olm.decrypt(restoredBob, sent.messages[0])
        let accountRoundTrip = try OlmAccountSecrets(serialized: pair.bobAccount.serialized())

        // Assert
        #expect(restoredBob.sessionId == bobAfterNewest.sessionId)
        #expect(restored.message == original.message)
        #expect(restored.successor.serialized().revealed == original.successor.serialized().revealed)
        #expect(skipped.plaintext.revealed == Array("m0".utf8))
        #expect(accountRoundTrip.identityKey.publicKey == pair.bobAccount.identityKey.publicKey)
        #expect(accountRoundTrip.signingKey.publicKey == pair.bobAccount.signingKey.publicKey)
    }

    /// A persisted layout of an unknown format, cut short, or with trailing bytes is refused rather than
    /// read as a different state.
    @Test func damagedPersistedSessionIsRefused() throws {
        // Arrange
        var generator = SeededGenerator(seed: 8)
        let pair = try OlmPair.established(using: &generator)
        let bytes = pair.bob.serialized().revealed

        // Act
        let outcomes = [[UInt8(9)] + bytes.dropFirst(), Array(bytes.dropLast(5)), bytes + [0]].map { damaged in
            Result { () throws(CryptoStateDecodingError) in try OlmSessionState(serialized: SecretBytes(damaged)) }
        }

        // Assert
        #expect(outcomes.map(OlmTests.error) == [.unknownFormat(9), .truncated, .trailingBytes])
    }

    /// The error of a failed result, or nil when it succeeded.
    static func error<Success, Failure: Error>(of result: Result<Success, Failure>) -> Failure? {
        switch result {
        case .success: nil
        case .failure(let error): error
        }
    }
}
