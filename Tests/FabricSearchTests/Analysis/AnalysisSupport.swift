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
        "children": "child", "went": "go", "deployments": "deployment", "deployed": "deploy", "deploying": "deploy",
        "häuser": "Haus", "häusern": "Haus", "haus": "Hau", "suchte": "suchen",
    ])
}

/// What the reader does with an analysed term, written out independently of the analyser so the tests can say whether
/// a term finds a document and with what grade. It follows the search file's match plan (`MatchPlan`, branch
/// `search-store-v3`): any alternative matches, the best grade at a position counts, and a match of a part mark at a
/// position caps the grade there at `.part` (M11); a `.beginning` alternative matches a token's beginning; `parts` match
/// as a phrase at consecutive positions at grade `.folded` (M9). Two differences, reported to the lead: an `.accented`
/// beginning alternative (the analyser's accent probe for a word typed without accents) caps the grade at its position
/// at `.folded` and never matches by itself, a rule the plan does not have yet; and the plan builds
/// its phrase from each part's `.word` alternative only, and this matcher takes each part's first alternative of any
/// mark when it has no `.word` one, so a Chinese or Japanese term of three characters or more (M20) can match.
enum TermMatch {
    /// The best grade with which `term` finds `tokens`, or nil when it does not.
    static func grade(_ term: AnalyzedTerm, in tokens: [IndexToken]) -> MatchGrade? {
        [single(term.alternatives, in: tokens), phrase(term.parts, in: tokens)].compactMap { $0 }.max()
    }

    /// The grade of the alternatives as one token: the best per position, capped at `.part` where a part mark matched.
    private static func single(_ alternatives: [TermAlternative], in tokens: [IndexToken]) -> MatchGrade? {
        var best: [Int32: MatchGrade] = [:]
        var partMarked: Set<Int32> = []
        var accentCapped: Set<Int32> = []
        for alternative in alternatives {
            for token in tokens where matches(alternative, token) {
                if alternative.token.mark == .accented, alternative.beginning {
                    accentCapped.insert(token.position)
                } else if alternative.token.mark == .part {
                    partMarked.insert(token.position)
                } else {
                    best[token.position] = max(best[token.position] ?? alternative.grade, alternative.grade)
                }
            }
        }
        let positions = Set(best.keys).union(partMarked)
        return positions.map { position in
            let grade = best[position] ?? .part
            let accentCap = accentCapped.contains(position) ? min(grade, .folded) : grade
            return partMarked.contains(position) ? min(accentCap, .part) : accentCap
        }.max()
    }

    /// Whether `alternative` matches `token`.
    private static func matches(_ alternative: TermAlternative, _ token: IndexToken) -> Bool {
        guard token.mark == alternative.token.mark else {
            return false
        }
        return alternative.beginning ? token.text.hasPrefix(alternative.token.text) : token.text == alternative.token.text
    }

    /// The phrase of the parts at consecutive positions, at grade `.folded`.
    private static func phrase(_ parts: [[TermAlternative]], in tokens: [IndexToken]) -> MatchGrade? {
        let chosen = parts.compactMap { part in part.first { $0.token.mark == .word } ?? part.first }
        guard chosen.count > 1, chosen.count == parts.count else {
            return nil
        }
        let byPosition = Dictionary(grouping: tokens, by: \.position)
        let found = Set(tokens.map(\.position)).contains { start in
            chosen.enumerated().allSatisfy { offset, alternative in
                (byPosition[start + Int32(offset)] ?? []).contains { matches(alternative, $0) }
            }
        }
        return found ? .folded : nil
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
