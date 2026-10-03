import FabricCore
import FabricE2EE
import FabricStore
import Testing

/// The validated values of the crypto-state repositories: key IDs, rotation snapshots, boot sessions and the
/// custody watermark's stored form.
struct CryptoStateValueTests {
    /// Key IDs round-trip through their 11-character text, and text that is padded, of another length or
    /// encodes a negative counter is refused.
    @Test func preKeyIdsRoundTripAndMalformedTextIsRefused() throws {
        // Arrange
        let counters = try [0, 1, 255, 1 << 32, Int64.max].map { try KeyCounter($0) }
        let malformed = ["AAAAAAAAAAE=", "AAAAAAAAAA", "AAAAAAAAAAAA", "gAAAAAAAAAA", "!!!!!!!!!!!"]

        // Act
        let texts = counters.map(\.keyId.text)
        let parsed = try texts.map { try PreKeyId($0).counter }
        let refusals = malformed.map { text -> PreKeyIdError? in
            switch Result(catching: { () throws(PreKeyIdError) in try PreKeyId(text) }) {
            case .success: nil
            case .failure(let error): error
            }
        }

        // Assert
        #expect(texts == ["AAAAAAAAAAA", "AAAAAAAAAAE", "AAAAAAAAAP8", "AAAAAQAAAAA", "f/////////8"])
        #expect(parsed == counters)
        #expect(refusals == [.malformed, .malformed, .malformed, .negativeCounter(Int64.min), .malformed])
    }

    /// A reservation holds 1 to 64 IDs.
    @Test func keyIdCountsOutsideOneToSixtyFourAreRefused() throws {
        // Arrange
        let candidates: [Int64] = [0, 1, 64, 65, -3]

        // Act
        let results = candidates.map { value -> Int64? in try? KeyIdCount(value).value }

        // Assert
        #expect(results == [nil, 1, 64, nil, nil])
    }

    /// Positive rotation limits are accepted and both must be positive.
    @Test func rotationSettingsRequirePositiveLimits() throws {
        // Arrange
        let valid = try RotationSettings(periodMilliseconds: 604_800_000, messageLimit: 100)

        // Act
        let zeroMessages = Result { () throws(RotationSettingsError) in try RotationSettings(periodMilliseconds: 1, messageLimit: 0) }
        let negativePeriod = Result { () throws(RotationSettingsError) in try RotationSettings(periodMilliseconds: -1, messageLimit: 1) }

        // Assert
        #expect(valid.periodMilliseconds == 604_800_000)
        #expect(valid.messageLimit == 100)
        #expect(throws: RotationSettingsError.notPositive) { try zeroMessages.get() }
        #expect(throws: RotationSettingsError.notPositive) { try negativePeriod.get() }
    }

    /// A boot session is exactly 16 bytes.
    @Test func bootSessionsOfAnotherLengthAreRefused() throws {
        // Arrange
        let bytes = Array(0..<16).map(UInt8.init)

        // Act
        let session = try BootSessionID(bytes: bytes)
        let short = Result { () throws(IdentifierLengthError) in try BootSessionID(bytes: Array(bytes.prefix(15))) }

        // Assert
        #expect(session.bytes == bytes)
        #expect(throws: IdentifierLengthError.wrongLength(15)) { try short.get() }
    }

    /// The watermark decodes non-negative stored integers and refuses negative ones.
    @Test func custodyWatermarkRefusesNegativeStoredValues() throws {
        // Arrange
        let stored: [Int64] = [0, 7, Int64.max]

        // Act
        let watermarks = try stored.map { try CustodyWatermark(stored: $0) }
        let negative = Result { () throws(CounterError) in try CustodyWatermark(stored: -1) }

        // Assert
        #expect(watermarks.map(\.value) == [0, 7, UInt64(Int64.max)])
        #expect(watermarks == watermarks.sorted())
        #expect(CustodyWatermark.initial == watermarks[0])
        #expect(throws: CounterError.negative(-1)) { try negative.get() }
    }
}
