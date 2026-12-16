import CryptoKit
import FabricCore
import FabricStore
import FabricTestTime
import Foundation
import Testing

@testable import FabricSearch

/// The normaliser, tokenizer and blind hashing of DC 14.3, and the query planner of DC 14.5.
struct TokenizerTests {
    /// Property (DC 14.3, 14.5): for 3,000 random mixed-script texts and a random piece of each one's normalised form
    /// that starts at a word's beginning, the post-filter accepts the text, and the candidates of the group it puts the
    /// text in hold it: the word-beginning plan's tokens are a subset of the document's tokens for every hit, and the
    /// whole-word plan's tokens for every whole-word hit, so no match is ever hidden and none can fall between the two
    /// groups. A piece that starts inside a word of an alphabet written with spaces is refused. One- or two-scalar
    /// terms that are not CJK are taken only where they are a whole word, the semantics the plan gives them. Weaker
    /// oracle: the generator's own word edges over Fabric's normalisation; the matching rule itself is checked
    /// against Python in `QueryCorpusTests`. Spec statements M9, M17, M20, M22, M24. Mistakes caught: the old substring rule (a piece inside a word accepted),
    /// whole-word candidates that miss a whole-word hit (a hit lost at the group boundary).
    @Test func tokenizerAndPostFilterFindEveryWordBeginning() {
        // Arrange
        var generator = SplitMix64(seed: 0x5EA2C4)
        var cases: [SubstringCase] = []
        var inside: [SubstringCase] = []
        while cases.count < 3_000 {
            let text = MixedText.text(pieces: Int.random(in: 1...12, using: &generator), using: &generator)
            let scalars = Array(SearchNormalizer.normalize(text).unicodeScalars)
            guard !scalars.isEmpty else {
                continue
            }
            let start = Int.random(in: 0..<scalars.count, using: &generator)
            let length = Int.random(in: 1...min(12, scalars.count - start), using: &generator)
            let term = SearchNormalizer.normalize(String(String.UnicodeScalarView(scalars[start..<(start + length)])))
            guard !term.isEmpty, term.unicodeScalars.count == length else {
                continue
            }
            let item = SubstringCase(text: text, term: term)
            switch SubstringCase.place(of: Array(term.unicodeScalars), at: start, in: scalars) {
            case .wordBeginning: cases.append(item)
            case .insideWord: inside.append(item)
            case .notPlanned: continue
            }
        }

        // Act
        let failures = cases.filter { item in
            let normalized = SearchNormalizer.normalize(item.text)
            let document = SearchTokenizer.documentTokens(of: normalized)
            let term = SearchTerm(normalized: item.term)
            let beginnings = Set(QueryPlanner.tokens(of: term))
            let whole = Set(QueryPlanner.wholeWordTokens(of: term))
            switch PostFilter.group(of: normalized, terms: [term]) {
            case .wholeWords?: return whole.isEmpty || !whole.isSubset(of: document) || !beginnings.isSubset(of: document)
            case .wordBeginnings?: return beginnings.isEmpty || !beginnings.isSubset(of: document)
            case nil: return true
            }
        }
        let acceptedInside = inside.filter { item in
            PostFilter.matches(SearchNormalizer.normalize(item.text), terms: [SearchTerm(normalized: item.term)])
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(5).map { "\($0.term.debugDescription) in \($0.text.debugDescription)" })")
        #expect(acceptedInside.isEmpty, "\(acceptedInside.prefix(5).map { "\($0.term.debugDescription) in \($0.text.debugDescription)" })")
        #expect(cases.count == 3_000)
        #expect(inside.count > 100)
    }

    /// Normalisation folds case, diacritics and compatibility forms without a locale, collapses whitespace and is
    /// idempotent (DC 14.3, D17, Law 24).
    @Test func normalisationFoldsCaseDiacriticsWidthAndWhitespace() {
        // Arrange
        let inputs = ["  Café\n\tSOCIÉTÉ  ", "ＡＢＣ１２３", "ﬁle", "Straße", "ПРИВЕТ  мир", "Ünïcode"]

        // Act
        let normalized = inputs.map(SearchNormalizer.normalize)
        let twice = normalized.map(SearchNormalizer.normalize)

        // Assert
        #expect(normalized == ["cafe societe", "abc123", "file", "strasse", "привет мир", "unicode"])
        #expect(twice == normalized)
    }

    /// Words, trigrams over the whole text (spaces and punctuation included) and CJK unigrams and bigrams are the
    /// plaintext tokens (DC 14.3).
    @Test func documentTokensAreWordsTrigramsAndCjkGrams() {
        // Arrange
        let text = SearchNormalizer.normalize("C++ 東京")

        // Act
        let tokens = SearchTokenizer.documentTokens(of: text)
        let rendered = Set(tokens.map { "\($0.kind.rawValue):\(String(decoding: $0.bytes, as: UTF8.self))" })

        // Assert
        #expect(
            rendered == [
                "1:c", "1:東京", "2:c++", "2:++ ", "2:+ 東", "2: 東京", "3:東", "3:京", "3:東京",
            ])
    }

    /// Blind tokens are HMAC-SHA256 under the derived key, truncated to 6 bytes and written as 10 base32
    /// characters; the kind tag separates equal text of different kinds, and another key gives other tokens.
    /// The oracle is CryptoKit's HMAC over the same HKDF-derived key, computed here independently.
    @Test func blindTokensAreTruncatedKeyedHashesInBase32() throws {
        // Arrange
        let secret = Array(SHA256.hash(data: Data("key one".utf8)))
        let key = try SealingKeyHolder(secret: secret).derivedKey(.searchIndex)
        let other = try SealingKeyHolder(secret: Array(SHA256.hash(data: Data("key two".utf8)))).derivedKey(.searchIndex)
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret), info: Data("fabric.derived-key.search-index.v1".utf8), outputByteCount: 32)
        let word = SearchToken(kind: .word, bytes: Array("hello".utf8))
        let trigram = SearchToken(kind: .trigram, bytes: Array("hello".utf8))

        // Act
        let hashed = BlindTokenizer(key: key).hash([word, trigram])
        let otherKey = BlindTokenizer(key: other).hash([word])
        let expected = Array(HMAC<SHA256>.authenticationCode(for: [1] + Array("hello".utf8), using: derived).prefix(6))

        // Assert
        #expect(hashed.first?.text == Base32.lowercase(expected))
        #expect(hashed.allSatisfy { $0.text.count == 10 && $0.text.allSatisfy { "abcdefghijklmnopqrstuvwxyz234567".contains($0) } })
        #expect(hashed.first != hashed.last)
        #expect(otherKey.first != hashed.first)
    }

    /// Base32 matches the RFC 4648 test vectors (lower case, no padding).
    @Test func base32MatchesRfc4648Vectors() {
        // Arrange
        let inputs = ["", "f", "fo", "foo", "foob", "fooba", "foobar"]

        // Act
        let encoded = inputs.map { Base32.lowercase(Array($0.utf8)) }

        // Assert
        #expect(encoded == ["", "my", "mzxq", "mzxw6", "mzxw6yq", "mzxw6ytb", "mzxw6ytboi"])
    }

    /// Query text never becomes FTS syntax (SEARCH-03): quotes delimit phrases only when they pair, and operators,
    /// colons, stars and parentheses stay inside terms.
    @Test func parserKeepsOperatorsAsTextAndPairsQuotes() {
        // Arrange
        let text = #"say "Hello  World" a:b NEAR(x) foo* -bar OR "unbalanced"#

        // Act
        let terms = QueryParser.terms(of: text).map(\.normalized)

        // Assert
        #expect(terms == ["say", "hello world", "a:b", "near(x)", "foo*", "-bar", "or", "\"unbalanced"])
        #expect(QueryParser.terms(of: text).map(\.form) == [.word, .phrase, .word, .word, .word, .word, .word, .word])
    }
}

/// One generated substring case.
private struct SubstringCase {
    /// The original text.
    let text: String
    /// A normalised substring of its normalised form.
    let term: String

    /// Where a piece of `scalars` at `start` lies, by the generator's own reading of word edges: at a word's beginning
    /// (the text's start, after a scalar that is no letter, number or mark, or itself starting with one; a short piece
    /// of an alphabet only when it is also a whole word; a piece of Han or Kana anywhere, M20), inside a word of an
    /// alphabet written with spaces (a Latin, Cyrillic or Hangul letter on both sides of its start, M9, M22, and the
    /// piece nowhere else in the text), or neither.
    static func place(of term: [Unicode.Scalar], at start: Int, in scalars: [Unicode.Scalar]) -> Place {
        func letter(_ scalar: Unicode.Scalar) -> Bool {
            scalar.properties.isAlphabetic || scalar.properties.numericType != nil
        }
        func spaced(_ scalar: Unicode.Scalar) -> Bool {
            scalar.isASCII || (0x0400...0x04FF).contains(scalar.value) || (0xAC00...0xD7AF).contains(scalar.value)
        }
        if term.allSatisfy({ !spaced($0) && letter($0) }) || (term.count >= 3 && term.contains { !spaced($0) && letter($0) }) {
            return .wordBeginning
        }
        if term.count < 3 && !term.contains(where: letter) {
            return .notPlanned
        }
        let before = start > 0 ? scalars[start - 1] : nil
        let end = start + term.count
        let after = end < scalars.count ? scalars[end] : nil
        let opens = before.map { !letter($0) } ?? true || !letter(term[0])
        let closes = after.map { !letter($0) } ?? true || term.last.map { !letter($0) } == true
        if let before, letter(before), spaced(before), letter(term[0]), spaced(term[0]), term.count >= 3 {
            let occurrences = (0...(scalars.count - term.count)).filter { Array(scalars[$0..<($0 + term.count)]) == term }
            return occurrences.count == 1 ? .insideWord : .notPlanned
        }
        guard opens else {
            return .notPlanned
        }
        return term.count >= 3 || closes ? .wordBeginning : .notPlanned
    }

    /// Where a generated piece lies.
    enum Place {
        /// At a word's beginning.
        case wordBeginning
        /// Inside a word of an alphabet written with spaces.
        case insideWord
        /// Neither.
        case notPlanned
    }
}

/// A sealing key provider over fixed bytes, for deriving keys in tests.
private struct SealingKeyHolder: SealingKeyProvider {
    /// The key.
    let key: SealingKey

    /// A provider of `secret`.
    init(secret: [UInt8]) throws {
        key = try SealingKey(SecretBytes(secret))
    }

    /// The key.
    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}
