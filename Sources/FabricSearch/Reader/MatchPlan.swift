/// The column of `search_text` a phrase is matched in.
package enum MatchColumn: Int, Sendable, Hashable {
    /// `t`: the words and their other spellings, at word positions.
    case text = 0
    /// `f`: the field tokens.
    case field = 1
}

/// What one FTS5 phrase of the expression stands for. FTS5 numbers the phrases of a MATCH expression from 0 in the
/// order they are written; `MatchPlan.phrases[i]` is phrase `i`, so the instances the index reports for a row
/// (phrase, column, offset) say which alternative matched, with which grade, where (search engine options 4.5).
package struct MatchPhrase: Sendable, Hashable {
    /// What the phrase counts for in ranking.
    package enum Role: Sendable, Hashable {
        /// An alternative of text requirement `requirement` (its index among the plan's text requirements).
        case text(requirement: Int)
        /// A field token: it decides membership and nothing in the score.
        case field
        /// Part of an exclusion: no matching row holds it.
        case excluded
    }

    /// What it counts for.
    package let role: Role
    /// Where it is matched.
    package let column: MatchColumn
    /// Its tokens as stored (`IndexToken.stored`, `FieldToken.stored`), adjacent and in order.
    package let tokens: [String]
    /// Whether the last token matches every stored token it begins (`"tok" *`).
    package let beginning: Bool
    /// The grade a match through it earns; the weakest of its tokens' alternatives.
    package let grade: MatchGrade
    /// Whether it is a compound-part mark (`TokenMark.part`): a position it matches is a part of a compound, and
    /// the term grades at most `part` there whatever else matched at that position (M11).
    package let partMark: Bool

    /// How many word positions an instance covers.
    package var length: Int { tokens.count }
}

/// A MATCH expression for `search_text` and what each of its phrases means (search engine options 4.5 step 2).
///
/// Every token is written as an FTS5 string, its double quotes doubled, behind a column filter, so no text a person
/// typed ever becomes FTS5 syntax (SEARCH-03, Q7): `NOT`, `OR`, `*`, `:`, parentheses and quotes in a term are
/// characters of a token. A requirement is an OR of its conditions, the requirements are ANDed, and requirements
/// whose conditions are all excluded go behind one `NOT`: `-a` is NOT a, and `-a OR -b` (not both) is NOT (a AND b).
///
/// ```swift
/// // budget OR finance, from:@ann, -draft
/// (t : "budget" OR t : "\u{3}budget" OR t : "finance") AND (f : "s:@ann:example.org") NOT ((t : "draft"))
/// ```
package struct MatchPlan: Sendable, Hashable {
    /// The MATCH expression.
    package let expression: String
    /// Phrase `i` of the expression.
    package let phrases: [MatchPhrase]
    /// How many requirements hold a text clause: the terms whose weakest grade and closeness rank a match (R4, R5).
    package let textRequirements: Int
    /// The best quality any match can have: no row scores more on R10's quality (the walk's bound).
    package let qualityCeiling: Int

    /// The plan of `query`; nil when the query can match no message (a requirement with no condition left, or
    /// nothing but exclusions).
    package init?(_ query: EngineQuery) {
        var writer = ExpressionWriter()
        var positives: [String] = []
        var exclusions: [String] = []
        var textRequirement = 0
        var ceilings: [Int] = []
        var bestGrade = 0
        for requirement in query.requirements {
            guard !requirement.anyOf.isEmpty else {
                return nil
            }
            let excluded = requirement.anyOf.allSatisfy(\.excluded)
            if excluded {
                let parts = requirement.anyOf.map { writer.clause($0.clause, role: .excluded) }
                exclusions.append("(" + parts.joined(separator: " AND ") + ")")
                continue
            }
            guard !requirement.anyOf.contains(where: \.excluded) else {
                return nil
            }
            let holdsText = requirement.anyOf.contains { if case .field = $0.clause { false } else { true } }
            let role: MatchPhrase.Role = holdsText ? .text(requirement: textRequirement) : .field
            let first = writer.phrases.count
            let parts = requirement.anyOf.map { writer.clause($0.clause, role: role) }
            positives.append("(" + parts.joined(separator: " OR ") + ")")
            if holdsText {
                textRequirement += 1
                let mine = writer.phrases[first...].filter { $0.role != .field }
                let best = mine.map(\.grade.rawValue).max() ?? 0
                bestGrade = max(bestGrade, best)
                // A requirement that a field alternative can meet sets no ceiling: its match may hold no text.
                if !requirement.anyOf.contains(where: { if case .field = $0.clause { true } else { false } }) {
                    ceilings.append(best)
                }
            }
        }
        guard !positives.isEmpty else {
            return nil
        }
        var expression = positives.joined(separator: " AND ")
        if !exclusions.isEmpty {
            expression += " NOT (" + exclusions.joined(separator: " OR ") + ")"
        }
        self.expression = expression
        phrases = writer.phrases
        textRequirements = textRequirement
        qualityCeiling = textRequirement == 0 ? 0 : (ceilings.min() ?? bestGrade)
    }
}

extension MatchPlan {
    /// The instances of this plan's text phrases in a row's `fabric_instances` (column `t` only).
    package func instances(_ matched: MatchInstances) -> [PhraseInstance] {
        matched.all.compactMap { instance in
            guard instance.column == MatchColumn.text.rawValue, instance.phrase < phrases.count else {
                return nil
            }
            return PhraseInstance(phrase: instance.phrase, offset: Int(instance.position))
        }
    }
}

/// Writes clauses as FTS5 text and records each phrase in the order written.
private struct ExpressionWriter {
    /// The phrases written so far.
    var phrases: [MatchPhrase] = []

    /// One clause: a term is the OR of its alternatives and, for a compound, the phrase of its parts.
    mutating func clause(_ clause: EngineClause, role: MatchPhrase.Role) -> String {
        switch clause {
        case .term(let term):
            var alternatives = term.alternatives.map { alternative in
                phrase(
                    [alternative.token.stored], beginning: alternative.beginning, grade: alternative.grade, column: .text, role: role,
                    partMark: alternative.token.mark == .part)
            }
            let parts = term.parts.compactMap(Self.representative)
            if !parts.isEmpty && parts.count == term.parts.count {
                let grade = parts.map(\.grade).min() ?? .folded
                alternatives.append(
                    phrase(parts.map(\.token.stored), beginning: parts.last?.beginning ?? false, grade: grade, column: .text, role: role, partMark: false))
            }
            return alternatives.count == 1 ? alternatives[0] : "(" + alternatives.joined(separator: " OR ") + ")"
        case .phrase(let words):
            let chosen = words.compactMap(Self.representative)
            let grade = chosen.map(\.grade).min() ?? .folded
            return phrase(chosen.map(\.token.stored), beginning: false, grade: grade, column: .text, role: role, partMark: false)
        case .field(let token):
            return phrase(
                [token.stored], beginning: false, grade: .folded, column: .field, role: role == .excluded ? .excluded : .field, partMark: false)
        }
    }

    /// One FTS5 phrase behind its column filter: the tokens as one quoted string, cut back into them by the
    /// tokenizer `fabric` as the writer's column text is (`SearchTextColumns`).
    private mutating func phrase(
        _ tokens: [String], beginning: Bool, grade: MatchGrade, column: MatchColumn, role: MatchPhrase.Role, partMark: Bool
    ) -> String {
        phrases.append(MatchPhrase(role: role, column: column, tokens: tokens, beginning: beginning, grade: grade, partMark: partMark))
        let name = column == .text ? "t" : "f"
        return name + " : " + SearchTextColumns.phrase(tokens) + (beginning ? " *" : "")
    }

    /// The one alternative a phrase takes at a position (a phrase cannot OR within a position): the word itself
    /// where there is one, else the best graded.
    private static func representative(_ alternatives: [TermAlternative]) -> TermAlternative? {
        alternatives.first { $0.token.mark == .word } ?? alternatives.max { $0.grade < $1.grade }
    }

    /// Overload for an analysed term of a phrase.
    private static func representative(_ term: AnalyzedTerm) -> TermAlternative? {
        representative(term.alternatives)
    }
}
