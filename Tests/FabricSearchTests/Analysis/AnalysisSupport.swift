import Foundation
import NaturalLanguage

@testable import FabricSearch

/// Word forms from a fixed table, so the analyser's rules are tested apart from the system's data. Words are found
/// with the system's word splitter, as the tagger finds them; a word not in the table gets no form, as the system
/// leaves out a word it does not know.
struct TableWordForms: WordForms {
    /// Lower-cased word to its form.
    let table: [String: String]
    var systemBuild: String { "table-1" }

    func forms(in text: String) -> [(Range<String.Index>, String)] {
        guard !table.isEmpty else {
            return []
        }
        let tokenizer = NLTokenizer(unit: .word)
        tokenizer.string = text
        return tokenizer.tokens(for: text.startIndex..<text.endIndex).compactMap { range in
            table[text[range].lowercased()].map { (range, $0) }
        }
    }

    /// The forms the tests use: English and German inflections, and "Haus" read out of context as the system reads it
    /// ("Hau"), which the either-side rule must survive (search-word-forms-apple, finding 4).
    static let standard = TableWordForms(table: [
        "searching": "search", "searched": "search", "searches": "search", "ran": "run", "running": "run",
        "children": "child", "went": "go", "deployments": "deployment", "deployed": "deploy",
        "häuser": "Haus", "häusern": "Haus", "haus": "Hau", "suchte": "suchen",
    ])
}

/// What the reader does with an analysed term, written out independently of the analyser so the tests can say whether
/// a term finds a document and with what grade (search-engine-options 4.7: any alternative matches, the best grade
/// counts; a `.beginning` grade matches a token's beginning; `parts` match as a phrase at consecutive positions, each
/// position taking any of its alternatives, the weakest position's grade counting).
enum TermMatch {
    /// The best grade with which `term` finds `tokens`, or nil when it does not.
    static func grade(_ term: AnalyzedTerm, in tokens: [IndexToken]) -> MatchGrade? {
        let whole = term.alternatives.compactMap { best($0, in: tokens) }.max()
        let phrase = phraseGrade(term.parts, in: tokens)
        return [whole, phrase].compactMap { $0 }.max()
    }

    private static func best(_ alternative: TermAlternative, in tokens: [IndexToken]) -> MatchGrade? {
        tokens.contains { matches(alternative, $0) } ? alternative.grade : nil
    }

    private static func matches(_ alternative: TermAlternative, _ token: IndexToken) -> Bool {
        guard token.mark == alternative.mark else {
            return false
        }
        return alternative.grade == .beginning ? token.text.hasPrefix(alternative.token) : token.text == alternative.token
    }

    private static func phraseGrade(_ parts: [[TermAlternative]], in tokens: [IndexToken]) -> MatchGrade? {
        guard !parts.isEmpty else {
            return nil
        }
        let byPosition = Dictionary(grouping: tokens, by: \.position)
        var best: MatchGrade?
        for start in Set(tokens.map(\.position)) {
            var weakest: MatchGrade? = .accented
            for (offset, alternatives) in parts.enumerated() {
                let here = byPosition[start + Int32(offset)] ?? []
                let grade = alternatives.filter { alternative in here.contains { matches(alternative, $0) } }.map(\.grade).max()
                weakest = grade.flatMap { grade in weakest.map { min($0, grade) } }
            }
            if let weakest {
                best = max(best ?? weakest, weakest)
            }
        }
        return best
    }
}

extension IndexToken {
    /// "position:mark:text", for readable expectations.
    var rendered: String { "\(position):\(mark):\(text)" }
}

/// A random generator from a seed, so the property tests are repeatable.
struct AnalysisSeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}

/// Random texts that mix the shapes the analyser treats apart: words with accents and capitals, identifiers, numbers,
/// links, mentions, emoji with skin tones, Chinese, Japanese, Korean and Thai, punctuation and spaces.
enum AnalysisCorpus {
    static let pieces = [
        "search", "Research", "searching", "café", "Straße", "getUserName", "HTTPServer", "snake_case", "PR-1234", "PR1234",
        "C++20", "1,000", "3.14", "https://github.com/acme/api/pull/1234", "@alice:example.org", "ava@example.org",
        "👍🏽", "👍", "全文検索のテスト", "Slackで検索", "학교에서", "대학교", "ภาษาไทย", "x-ray", "a", "I", "don't", "e-mail",
        "İstanbul", "ıi", "Häuser", ",", ".", "!", "?", "--", "...", "#design-review", "\u{FE0F}", "ＡＢＣ", "ﬁle",
    ]

    static func text(using generator: inout AnalysisSeededGenerator) -> String {
        let count = Int.random(in: 1...14, using: &generator)
        let separators = [" ", "  ", "\n", "\t", ", ", "", "-", "."]
        return (0..<count).map { _ in
            (pieces.randomElement(using: &generator) ?? "") + (separators.randomElement(using: &generator) ?? "")
        }.joined()
    }
}
