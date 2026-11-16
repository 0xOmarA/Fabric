/// Which analyser made a set of index tokens: Fabric's own rules and the system build whose word-splitting and word-form
/// data it used (search-engine-options 4.7, item 2). Stored tokens made under another revision are recomputed, because a
/// system update can change the forms the tagger gives (search-word-forms-apple, finding 5).
///
/// ```swift
/// SearchAnalyzer(forms: SystemWordForms()).revision   // AnalyzerRevision(fabric: 1, systemBuild: "26B123")
/// ```
package struct AnalyzerRevision: Sendable, Hashable, Codable {
    /// The revision of Fabric's own analysis rules; raised whenever `document(_:)` would give other tokens for a text.
    package let fabric: Int
    /// The system build whose word splitter and word forms the tokens came from.
    package let systemBuild: String

    /// A revision.
    package init(fabric: Int, systemBuild: String) {
        self.fabric = fabric
        self.systemBuild = systemBuild
    }
}

/// What an index token stands for (search spec M1 to M7, M11 to M14, M20 to M23). The writer keeps marks apart in the
/// index, so a term can ask for a word as written, a part, a form or a number separately and grade what it found.
package enum TokenMark: UInt8, Sendable, CaseIterable {
    /// A whole word as written, folded (M1, M9); a compound as a whole (M2).
    case word
    /// The word with its accents kept, case folded, where it has accents (M18).
    case accented
    /// A whole part of a compound or of a camelCase word, or the beginning of a Korean word (M2, M11, M22).
    case part
    /// The system's word form of the word, where it differs from the word (M12, M13).
    case form
    /// A number written with group separators, without them (M3).
    case number
    /// Two adjacent Chinese or Japanese characters (M20).
    case cjkPair
    /// One Chinese or Japanese character (M20).
    case cjkCharacter
    /// A field token the writer adds for a filter (`in:`, `from:`, `has:`, `is:`); the analyser never makes one.
    case field
}

/// One token of a message's text for the index: its position (the word's place in the text), what it stands for and
/// its folded text. Tokens of one word share its position, so a phrase or nearness test sees the word once.
package struct IndexToken: Sendable, Hashable {
    /// The word's place in the text, counted in words; each Chinese or Japanese character counts as one.
    package let position: Int32
    /// What the token stands for.
    package let mark: TokenMark
    /// The folded text (case and accents folded; accents kept only for `.accented`); never empty.
    package let text: String

    /// A token.
    package init(position: Int32, mark: TokenMark, text: String) {
        self.position = position
        self.mark = mark
        self.text = text
    }
}

/// How well a term matched, best last (search spec R4, R10's quality points).
package enum MatchGrade: Int, Sendable, Comparable, CaseIterable {
    /// A corrected typing mistake (T6).
    case corrected = 3
    /// The beginning of a word (M15, M16).
    case beginning = 5
    /// Another form of the word (M12).
    case form = 7
    /// A whole part of a compound (M11).
    case part = 8
    /// The same word, case and accents folded (M18, M19).
    case folded = 9
    /// The same word with the same accents (M18).
    case accented = 10

    /// Whether `lhs` is a weaker match than `rhs`.
    package static func < (lhs: MatchGrade, rhs: MatchGrade) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// One way a term may match: a token of a given mark, and the grade a match through it earns. A `.beginning` grade asks
/// for every token that begins with `token`.
package struct TermAlternative: Sendable, Hashable {
    /// The folded text to look for.
    package let token: String
    /// The mark of the index tokens to look in.
    package let mark: TokenMark
    /// What a match through this alternative is worth.
    package let grade: MatchGrade

    /// An alternative.
    package init(token: String, mark: TokenMark, grade: MatchGrade) {
        self.token = token
        self.mark = mark
        self.grade = grade
    }
}

/// What a typed term may match. Any one of `alternatives` matches, and the best grade among those that matched counts.
/// `parts` is non-empty when the term is a compound or several words: then it also matches the phrase of its parts at
/// consecutive positions, each position taking any of its alternatives (M9: `PR-1234` matches "pr_1234" and "PR 1234").
package struct AnalyzedTerm: Sendable, Hashable {
    /// Ways to match the term as one token.
    package let alternatives: [TermAlternative]
    /// The term's parts in order, each with its own alternatives, matched as a phrase; empty for a single word.
    package let parts: [[TermAlternative]]

    /// A term.
    package init(alternatives: [TermAlternative], parts: [[TermAlternative]]) {
        self.alternatives = alternatives
        self.parts = parts
    }
}
