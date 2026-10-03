import FabricCrypto
import Foundation
import Testing

/// The SAS codes and the generated emoji table (EI 4.1 level L4: the spec's bit layouts and its emoji
/// definition; the HKDF bytes and MACs are checked against vodozemac in `SasInteropTests`).
struct SasTests {
    /// The generated table is exactly what the generator renders from the spec's `sas-emoji.json`, its
    /// stamp is that file's digest, and the compiled entries carry the JSON's numbers, emoji, names and
    /// non-null translations. On a difference the regenerated file is written to a scratch folder named in
    /// the failure.
    @Test func sasEmojiTableMatchesTheSpecDefinition() throws {
        // Arrange
        let data = try Data(contentsOf: try SasEmojiGenerator.definitionURL())
        let checkedIn = CryptoTestSupport.repositoryRoot.appending(path: "Sources/FabricCrypto/SAS/SasEmojiTable.generated.swift")
        let regenerated = try CryptoTestSupport.scratchDirectory().appending(path: "SasEmojiTable.generated.swift")

        // Act
        let rendered = try SasEmojiGenerator.render(data)
        try rendered.write(to: regenerated, atomically: true, encoding: .utf8)
        let current = try String(contentsOf: checkedIn, encoding: .utf8)
        let expected = try SasEmojiGenerator.entries(from: data)

        // Assert
        #expect(current == rendered, "regenerated file: \(regenerated.path(percentEncoded: false))")
        #expect(SasEmojiTable.sourceDigest == SasEmojiGenerator.digest(data))
        #expect(SasEmojiTable.entries.map(\.number) == Array(0..<64))
        #expect(SasEmojiTable.entries.map(\.number) == expected.map(\.number))
        #expect(SasEmojiTable.entries.map(\.emoji) == expected.map(\.emoji))
        #expect(SasEmojiTable.entries.map(\.name) == expected.map(\.description))
        #expect(SasEmojiTable.entries.map(\.translations) == expected.map(\.translations))
    }

    /// The decimal method's three numbers are the three consecutive 13-bit groups of five bytes plus 1000;
    /// the expected values were computed by slicing the bit strings, not with the spec's shift formulas.
    @Test func decimalCodeTakesThreeThirteenBitGroupsPlusOneThousand() {
        // Arrange
        let inputs: [InlineArray<5, UInt8>] = [[0xAA, 0xCC, 0xF0, 0x0F, 0x55], [0x12, 0x34, 0x56, 0x78, 0x9A], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF], [0, 0, 0, 0, 0]]

        // Act
        let codes = inputs.map(SasDecimalCode.init(bytes:)).map { [$0.first, $0.second, $0.third] }

        // Assert
        #expect(codes == [[6465, 6056, 2962], [1582, 5441, 8245], [9191, 9191, 9191], [1000, 1000, 1000]])
    }

    /// The emoji method's seven indices are the first 42 bits of six bytes in groups of six, most
    /// significant first; the last six bits are unused.
    @Test func emojiCodeTakesSevenSixBitGroupsOfTheFirstFortyTwoBits() {
        // Arrange
        let inputs: [InlineArray<6, UInt8>] = [
            [0xAA, 0xCC, 0xF0, 0x0F, 0x55, 0x3C], [0x12, 0x34, 0x56, 0x78, 0x9A, 0xBC], [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xC0],
        ]

        // Act
        let codes = inputs.map(SasEmojiCode.init(bytes:))

        // Assert
        #expect(codes.map(\.indices) == [[42, 44, 51, 48, 3, 53, 20], [4, 35, 17, 22, 30, 9, 42], [63, 63, 63, 63, 63, 63, 63]])
        #expect(codes[0].emoji.map(\.name) == ["Book", "Paperclip", "Train", "Hammer", "Horse", "Aeroplane", "Moon"])
    }

    /// A name is shown in the first preferred language with a translation: full identifiers, shorter
    /// prefixes and a translation of the same base language are found, and English is the fallback.
    @Test func emojiNamesFollowThePreferredLanguages() {
        // Arrange
        let dog = SasEmojiTable.entries[0]
        let preferences: [[String]] = [["de-DE"], ["pt-BR"], ["pt-PT"], ["nb"], ["zh-Hans-CN"], ["xx", "fr"], [], ["tzm"]]

        // Act
        let names = preferences.map(dog.name(preferring:))
        let missing = SasEmojiTable.entries[4].name(preferring: ["si", "it"])

        // Assert
        #expect(names == ["Hund", "Cachorro", "Cão", "Hund", "狗", "Chien", "Dog", "Aydi"])
        #expect(missing == "Unicorno")
    }
}
