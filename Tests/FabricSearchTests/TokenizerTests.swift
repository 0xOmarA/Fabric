import CryptoKit
import FabricCore
import FabricStore
import Foundation
import Testing

@testable import FabricSearch

/// The normaliser, tokenizer and blind hashing of DC 14.3, and the query planner of DC 14.5.
struct TokenizerTests {
    /// Property (DC 14.3, 14.5): for 3,000 random mixed-script texts and a random substring of each one's
    /// normalised form, the query plan's tokens are a subset of the document's tokens and the post-filter accepts
    /// the text, so no match is ever hidden. Terms of three or more scalars and CJK terms of one or two scalars
    /// are substrings anywhere; other one- or two-scalar terms are checked only when they are a whole word, the
    /// semantics the plan gives them. Weaker oracle: substring containment over Fabric's own normalisation; the
    /// normalisation itself is checked against Python in `QueryCorpusTests`.
    @Test func tokenizerMatchesSubstringSemantics() {
        // Arrange
        var generator = SeededGenerator(seed: 0x5EA2C4)
        var cases: [SubstringCase] = []
        while cases.count < 3_000 {
            let text = MixedText.text(pieces: Int.random(in: 1...12, using: &generator), using: &generator)
            let scalars = Array(SearchNormalizer.normalize(text).unicodeScalars)
            guard !scalars.isEmpty else {
                continue
            }
            let start = Int.random(in: 0..<scalars.count, using: &generator)
            let length = Int.random(in: 1...min(12, scalars.count - start), using: &generator)
            let term = SearchNormalizer.normalize(String(String.UnicodeScalarView(scalars[start..<(start + length)])))
            guard !term.isEmpty, SubstringCase.isPlannedAsSubstring(term, in: scalars) else {
                continue
            }
            cases.append(SubstringCase(text: text, term: term))
        }

        // Act
        let failures = cases.filter { item in
            let document = SearchTokenizer.documentTokens(of: SearchNormalizer.normalize(item.text))
            let planned = Set(QueryPlanner.tokens(of: SearchTerm(normalized: item.term)))
            let terms = [SearchTerm(normalized: item.term)]
            return planned.isEmpty || !planned.isSubset(of: document)
                || !PostFilter.matches(SearchNormalizer.normalize(item.text), terms: terms)
        }

        // Assert
        #expect(failures.isEmpty, "\(failures.prefix(5).map { "\($0.term.debugDescription) in \($0.text.debugDescription)" })")
        #expect(cases.count == 3_000)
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
    }
}

/// One generated substring case.
private struct SubstringCase {
    /// The original text.
    let text: String
    /// A normalised substring of its normalised form.
    let term: String

    /// Whether the plan gives `term` substring semantics in `scalars`: three or more scalars, an all-CJK term,
    /// or a short term that is one of the text's whole words.
    static func isPlannedAsSubstring(_ term: String, in scalars: [Unicode.Scalar]) -> Bool {
        let termScalars = Array(term.unicodeScalars)
        if termScalars.count >= 3 || termScalars.allSatisfy({ ScalarClass($0) == .cjk }) {
            return true
        }
        let words = Set(SearchTokenizer.wordRuns(of: scalars).map { String(String.UnicodeScalarView($0)) })
        return words.contains(term)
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
