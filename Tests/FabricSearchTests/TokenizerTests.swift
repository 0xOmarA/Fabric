import CryptoKit
import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

@testable import FabricSearch

@Suite(.scratchDirectory)
struct TokenizerTests {
    /// A matching normalized substring must survive the keyed filter. Also check
    /// that an occurrence inside a word is rejected for spaced scripts.
    @Test func tokenizerAndPostFilterFindEveryWordBeginning() throws {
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

        let key = try FixedKeys().derivedKey(.searchIndex)
        let failures = cases.filter { item in
            let normalized = SearchNormalizer.normalize(item.text)
            let hint = Data(RecoveryHint.make(item.text, key: key))
            let term = SearchTerm(normalized: item.term)
            guard let group = PostFilter.group(of: normalized, terms: [term]) else { return true }
            let probes = RecoveryHint.probes([term], group: group, key: key)
            return probes.isEmpty || probes.contains { hint.range(of: Data($0)) == nil }
        }
        let acceptedInside = inside.filter { item in
            PostFilter.matches(SearchNormalizer.normalize(item.text), terms: [SearchTerm(normalized: item.term)])
        }

        #expect(failures.isEmpty, "\(failures.prefix(5).map { "\($0.term.debugDescription) in \($0.text.debugDescription)" })")
        #expect(acceptedInside.isEmpty, "\(acceptedInside.prefix(5).map { "\($0.term.debugDescription) in \($0.text.debugDescription)" })")
        #expect(cases.count == 3_000)
        #expect(inside.count > 100)
    }

    /// Normalisation folds case, diacritics and compatibility forms without a locale, collapses whitespace and is
    /// idempotent (DC 14.3, D17, Law 24).
    @Test func normalisationFoldsCaseDiacriticsWidthAndWhitespace() {
        let inputs = ["  Café\n\tSOCIÉTÉ  ", "ＡＢＣ１２３", "ﬁle", "Straße", "ПРИВЕТ  мир", "Ünïcode"]

        let normalized = inputs.map(SearchNormalizer.normalize)
        let twice = normalized.map(SearchNormalizer.normalize)

        #expect(normalized == ["cafe societe", "abc123", "file", "strasse", "привет мир", "unicode"])
        #expect(twice == normalized)
    }

    @Test func shortHangulPrefixesCanFollowPunctuationOrAnotherScript() async throws {
        let store = try await SearchStore.make()
        let message = TestEvent.text("mixed", "안녕하세요!한국어 a하or", at: 90)
        try await store.store([message], in: TestIDs.room("mixed"))
        for term in ["!한", "a하"] {
            #expect(try await store.search(term).hits.map(\.event) == [message.id])
        }
        await store.close()
    }

    @Test func recoveryHintsAreKeyedAndFoldCase() throws {
        let key = try FixedKeys().derivedKey(.searchIndex)
        let other = try SealingKeyHolder(secret: Array(SHA256.hash(data: Data("other".utf8)))).derivedKey(.searchIndex)
        let text = "a café in Denver"
        let hint = RecoveryHint.make(text, key: key)
        #expect(hint != RecoveryHint.make(text, key: other))
        #expect(hint == RecoveryHint.make(text.uppercased(), key: key))
    }

    @Test func parserKeepsOperatorsAsTextAndPairsQuotes() {
        let text = #"say "Hello  World" a:b NEAR(x) foo* -bar OR "unbalanced"#

        let terms = QueryParser.terms(of: text).map(\.normalized)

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
        case wordBeginning
        /// Inside a word of an alphabet written with spaces.
        case insideWord
        /// Neither.
        case notPlanned
    }
}

/// A sealing key provider over fixed bytes, for deriving keys in tests.
private struct SealingKeyHolder: SealingKeyProvider {
    let key: SealingKey

    /// A provider of `secret`.
    init(secret: [UInt8]) throws {
        key = try SealingKey(SecretBytes(secret))
    }

    func currentSealingKey() -> SealingKeyRead {
        .available(key)
    }
}
