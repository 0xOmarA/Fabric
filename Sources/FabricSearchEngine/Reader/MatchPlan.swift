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
    /// What its match does at its position.
    package let effect: MatchEffect

    /// Whether a match must start and end outside a longer compound.
    let wholeCompound: Bool

    /// How many word positions an instance covers.
    package var length: Int { tokens.count }
}

/// What the match of a phrase does at its position.
package enum MatchEffect: Sendable, Hashable {
    /// It earns the phrase's grade.
    case grades
    /// A compound-part mark (`TokenMark.part`): the position matches, its grade capped at `part` (M11).
    case marksPart
    /// The analyser's accent probe for a word typed without accents (an `.accented` beginning alternative): the
    /// message spells the word with accents there, so the grade at the position is capped at `folded` (M18); it
    /// never matches or marks a position by itself.
    case capsAccent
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

    /// The positive requirement groups containing an identifier. An alternative in each group must survive verification.
    let identifierGroups: [Range<Int>]

    /// Whether candidates must mention the signed-in user.
    package let mentionsMe: Bool
    /// Whether the expression excludes matches from the mention candidates instead of starting an FTS walk.
    let onlyExclusions: Bool

    /// The plan of `query`; nil when the query can match no message (a requirement with no condition left, or
    /// nothing but exclusions).
    package init?(_ query: EngineQuery) {
        var writer = ExpressionWriter()
        var positives: [String] = []
        var exclusions: [String] = []
        var textRequirement = 0
        var ceilings: [Int] = []
        var bestGrade = 0
        var identifierGroups: [Range<Int>] = []
        for requirement in query.requirements {
            guard !requirement.anyOf.isEmpty else {
                return nil
            }
            let excluded = requirement.anyOf.allSatisfy(\.excluded)
            if excluded {
                // "Not all of these": if one of them can match nothing, all of them never hold, and the exclusion
                // excludes nothing.
                let mark = writer.phrases.count
                let parts = requirement.anyOf.compactMap { writer.clause($0.clause, role: .excluded) }
                if parts.count == requirement.anyOf.count {
                    exclusions.append("(" + parts.joined(separator: " AND ") + ")")
                } else {
                    writer.forget(from: mark)
                }
                continue
            }
            guard !requirement.anyOf.contains(where: \.excluded) else {
                return nil
            }
            let holdsText = requirement.anyOf.contains { if case .field = $0.clause { false } else { true } }
            let role: MatchPhrase.Role = holdsText ? .text(requirement: textRequirement) : .field
            let first = writer.phrases.count
            let parts = requirement.anyOf.compactMap { writer.clause($0.clause, role: role) }
            guard !parts.isEmpty else {
                return nil
            }
            positives.append("(" + parts.joined(separator: " OR ") + ")")
            let group = first..<writer.phrases.count
            if writer.phrases[group].contains(where: \.wholeCompound) {
                identifierGroups.append(group)
            }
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
        guard !positives.isEmpty || query.mentionsMe else {
            return nil
        }
        var expression = positives.joined(separator: " AND ")
        onlyExclusions = positives.isEmpty && !exclusions.isEmpty
        if onlyExclusions {
            expression = exclusions.joined(separator: " OR ")
        } else if !exclusions.isEmpty {
            expression += " NOT (" + exclusions.joined(separator: " OR ") + ")"
        }
        self.expression = expression
        mentionsMe = query.mentionsMe
        self.identifierGroups = identifierGroups
        phrases = writer.phrases
        textRequirements = textRequirement
        qualityCeiling = textRequirement == 0 ? 0 : (ceilings.min() ?? bestGrade)
    }

    /// The same query, restricted to rows holding a literal compound part. The added phrases follow the existing
    /// ones so the reader can still interpret the original FTS positions and verify any identifier groups.
    var compoundPartProbe: Self? {
        var tokens: Set<String> = []
        for phrase in phrases where phrase.role != .excluded {
            // An explicit beginning retains its ranking among words, forms and prefixes.
            if phrase.grade == .beginning { return nil }
            if phrase.effect == .marksPart, let token = phrase.tokens.first {
                tokens.insert("t : " + SearchTextColumns.quoted(token))
            }
        }
        guard !tokens.isEmpty else { return nil }
        return Self(self, restrictedBy: tokens.sorted().joined(separator: " OR "))
    }

    /// Adds a restriction after the query's phrases without changing their positions or grades.
    private init(_ plan: Self, restrictedBy restriction: String) {
        expression = "(" + plan.expression + ") AND (" + restriction + ")"
        phrases = plan.phrases
        textRequirements = plan.textRequirements
        qualityCeiling = plan.qualityCeiling
        identifierGroups = plan.identifierGroups
        mentionsMe = plan.mentionsMe
        onlyExclusions = plan.onlyExclusions
    }

    /// A cheap existence probe for context fields. It keeps the original text and filters unchanged.
    func restricted(byAny fields: [FieldToken]) -> Self {
        Self(self, restrictedBy: fields.map { "f : " + SearchTextColumns.quoted($0.stored) }.joined(separator: " OR "))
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

    /// Drops the phrases written from `mark` on, whose text is not used.
    mutating func forget(from mark: Int) {
        phrases.removeLast(phrases.count - mark)
    }

    /// One clause, or nil when it can match nothing (a term without alternatives or usable parts, an empty phrase).
    ///
    /// A term is the OR of its alternatives and, for a compound, the phrase of its parts (M9, M20). The analyser's
    /// accent probe (an `.accented` beginning alternative) never widens the set: the term becomes its alternatives
    /// AND (the probe OR its alternatives again), so FTS5 reports the probe's instances in every row it matches and
    /// the set stays the alternatives'. An exclusion needs no grade, so no probe.
    mutating func clause(_ clause: EngineClause, role: MatchPhrase.Role) -> String? {
        let mark = phrases.count
        switch clause {
        case .term(let term):
            let probes = term.alternatives.filter { Self.effect(of: $0) == .capsAccent }
            let matching = term.alternatives.filter { Self.effect(of: $0) != .capsAccent }
            var alternatives = matching.map { alternative in
                phrase([alternative.token.stored], beginning: alternative.beginning, grade: alternative.grade, column: .text, role: role, effect: Self.effect(of: alternative))
            }
            if let parts = Self.phraseElements(of: term.parts), parts.count > 1 {
                let grade = parts.map(\.grade).min() ?? .folded
                alternatives.append(
                    phrase(
                        parts.map(\.token.stored), beginning: parts.last?.beginning ?? false, grade: grade, column: .text, role: role,
                        effect: .grades, wholeCompound: term.wholeCompound && role != .excluded))
            }
            guard !alternatives.isEmpty else {
                forget(from: mark)
                return nil
            }
            let group = "(" + alternatives.joined(separator: " OR ") + ")"
            guard !probes.isEmpty, case .text = role else {
                return group
            }
            let probeTexts = probes.map { probe in
                phrase([probe.token.stored], beginning: true, grade: .folded, column: .text, role: role, effect: .capsAccent)
            }
            let again = matching.map { alternative in
                phrase([alternative.token.stored], beginning: alternative.beginning, grade: alternative.grade, column: .text, role: .field, effect: .grades)
            }
            let partsAgain = Self.phraseElements(of: term.parts).flatMap { parts in
                parts.count > 1 ? phrase(parts.map(\.token.stored), beginning: parts.last?.beginning ?? false, grade: .folded, column: .text, role: .field, effect: .grades) : nil
            }
            return "(" + group + " AND (" + (probeTexts + again + (partsAgain.map { [$0] } ?? [])).joined(separator: " OR ") + "))"
        case .phrase(let words):
            var elements: [TermAlternative] = []
            for word in words {
                if let whole = word.alternatives.first(where: { $0.token.mark == .word }) ?? word.alternatives.first {
                    elements.append(whole)
                } else if let parts = Self.phraseElements(of: word.parts) {
                    elements += parts
                } else {
                    return nil
                }
            }
            guard !elements.isEmpty else {
                return nil
            }
            return phrase(elements.map(\.token.stored), beginning: false, grade: .folded, column: .text, role: role, effect: .grades)
        case .field(let token):
            return phrase([token.stored], beginning: false, grade: .folded, column: .field, role: role == .excluded ? .excluded : .field, effect: .grades)
        }
    }

    /// One FTS5 phrase behind its column filter: the tokens as one quoted string, cut back into them by the
    /// tokenizer `fabric` as the writer's column text is (`SearchTextColumns`).
    private mutating func phrase(
        _ tokens: [String], beginning: Bool, grade: MatchGrade, column: MatchColumn, role: MatchPhrase.Role, effect: MatchEffect,
        wholeCompound: Bool = false
    ) -> String {
        phrases.append(
            MatchPhrase(role: role, column: column, tokens: tokens, beginning: beginning, grade: grade, effect: effect, wholeCompound: wholeCompound))
        let name = column == .text ? "t" : "f"
        return name + " : " + SearchTextColumns.phrase(tokens) + (beginning ? " *" : "")
    }

    /// What an alternative's match does: an `.accented` beginning alternative is the analyser's accent probe, a
    /// `.part` alternative marks a compound part, any other earns its grade.
    private static func effect(of alternative: TermAlternative) -> MatchEffect {
        switch alternative.token.mark {
        case .accented where alternative.beginning: .capsAccent
        case .part: .marksPart
        default: .grades
        }
    }

    /// The tokens a term's parts match as a phrase (M9, M20): each part's `.word` alternative, else its first
    /// alternative of any mark (a Chinese or Japanese pair or character); nil when a part has no alternative or there
    /// are no parts.
    private static func phraseElements(of parts: [[TermAlternative]]) -> [TermAlternative]? {
        let chosen = parts.compactMap { part in part.first { $0.token.mark == .word } ?? part.first }
        return chosen.isEmpty || chosen.count != parts.count ? nil : chosen
    }
}
