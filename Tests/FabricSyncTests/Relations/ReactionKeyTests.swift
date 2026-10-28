import CryptoKit
import FabricJSON
import FabricSync
import Foundation
import Testing

/// The keys of the user's own reactions (`m.reaction`'s schema: an emoji key "should include the unicode emoji
/// presentation selector (`\u{FE0F}`) for codepoints which allow it (see the emoji variation sequences list)"): the
/// generated table is the list's, and only a single code point that has an emoji presentation sequence is qualified.
struct ReactionKeyTests {
    /// The table is generated from the list stored with the repository: its digest matches the list's, and it holds
    /// exactly the list's emoji-style bases but the ASCII keycap bases; every one of them gains U+FE0F, and a key already
    /// qualified, or its text-style form, is left alone.
    @Test func everyListedBaseGetsThePresentationSelector() throws {
        // Arrange
        let list = try Data(contentsOf: Repository.root.appending(path: "Tests/Fixtures/unicode/emoji-variation-sequences.txt"))
        let listed = Self.emojiStyleBases(in: String(decoding: list, as: UTF8.self))

        // Act
        let digest = SHA256.hash(data: list).map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        let qualified = listed.compactMap(Unicode.Scalar.init).map { ReactionKey.outgoing(String($0)) }
        let already = listed.compactMap(Unicode.Scalar.init).map { ReactionKey.outgoing(String($0) + "\u{FE0F}") }
        let textStyle = listed.compactMap(Unicode.Scalar.init).map { ReactionKey.outgoing(String($0) + "\u{FE0E}") }

        // Assert
        #expect(digest == EmojiPresentationBases.inputDigest)
        #expect(EmojiPresentationBases.codePoints == Set(listed))
        #expect(listed.count == 359)
        #expect(qualified.allSatisfy { $0.unicodeScalars.count == 2 && $0.unicodeScalars.last == "\u{FE0F}" })
        #expect(already.allSatisfy { $0.unicodeScalars.count == 2 })
        #expect(textStyle.allSatisfy { $0.unicodeScalars.last == "\u{FE0E}" && $0.unicodeScalars.count == 2 })
    }

    /// Text keys, keycap bases on their own, emoji without a variation sequence, sequences of several code points and
    /// custom keys go out as given; the quick reactions' thumbs up and heart gain U+FE0F.
    @Test func onlyAQualifiableSingleCodePointChanges() {
        // Arrange
        let unchanged = ["+1", "1", "#", "🎉", "👍🏽", "❤️‍🔥", "🇫🇷", "agreed", ""]

        // Act
        let sent = unchanged.map(ReactionKey.outgoing)
        let thumbsUp = ReactionKey.outgoing("👍")
        let heart = ReactionKey.outgoing("❤")

        // Assert
        #expect(sent == unchanged)
        #expect(thumbsUp.unicodeScalars.map(\.value) == [0x1F44D, 0xFE0F])
        #expect(heart.unicodeScalars.map(\.value) == [0x2764, 0xFE0F])
        #expect(ReactionKey.grouping("❤") == ReactionKey.grouping(heart))
    }

    /// The key of a reaction's content is its annotation's; any other relation has none.
    @Test func reactionKeyIsReadFromTheAnnotation() {
        // Arrange
        let annotation = JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.annotation", "event_id": "$e", "key": "🎉"])])
        let reference = JSONObject(members: [JSONObject.Member(key: "m.relates_to", value: ["rel_type": "m.reference", "event_id": "$e", "key": "🎉"])])

        // Act
        let keys = [annotation, reference, JSONObject(members: [])].map(ReactionKey.key(ofReaction:))

        // Assert
        #expect(keys == ["🎉", nil, nil])
    }

    /// The bases of the list's `FE0F ; emoji style` lines above U+007F, parsed apart from the generator.
    private static func emojiStyleBases(in text: String) -> [UInt32] {
        text.split(separator: "\n").compactMap { line -> UInt32? in
            let fields = line.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 2, fields[1] == "emoji style" else {
                return nil
            }
            let sequence = fields[0].split(separator: " ")
            guard sequence.count == 2, sequence[1] == "FE0F", let base = UInt32(sequence[0], radix: 16), base > 0x7F else {
                return nil
            }
            return base
        }
    }
}
