package import FabricCore

/// A part of a structured query the search file cannot answer inside its index. The search then returns no
/// messages and says which part (Q6: never drop a filter silently, never apply one after the index).
package enum SearchQueryGap: Error, Sendable, Hashable {
    /// The index holds no field token for this filter yet (`has:video`, a reaction's emoji, `type:`).
    case notInIndex(QueryTest)
    /// An excluded condition ORed with another (`budget OR -draft`): the index has no "every message" to take it
    /// from.
    case exclusionInsideOr
    /// A date ORed with another condition (`before:2026-01-01 OR budget`): dates are bounds on the document key.
    case dateInsideOr
    /// An excluded date with both ends (`-during:2026-03`), which leaves two key ranges.
    case excludedDateRange
    /// Nothing the index can match: only exclusions, only dates, or only terms that hold no word.
    case nothingToMatch
}

/// What `with:` stands for (Q table 2.3: in a direct conversation with the person, or in a thread they wrote in),
/// read from the account store by the caller.
package protocol SearchWithResolving: Sendable {
    /// The direct conversations with `person`.
    func directConversations(with person: UserId) -> Set<RoomId>
    /// The roots of the threads `person` wrote in.
    func threads(writtenBy person: UserId) -> Set<EventId>
}

/// Turns part F's structured query into the query the search file runs (search engine options 4.5 steps 1 and 2):
/// each term analysed by the writer's analyser, each filter a field token of column `f`, each date a bound on the
/// document key, the scope one more requirement. Nothing typed becomes index syntax here: terms become analysed
/// tokens, and `MatchPlan` quotes every token.
///
/// ```swift
/// let builder = EngineQueryBuilder(analyzer: analyzer, with: directory)
/// let query = try builder.query(structured, sort: .relevance, scope: .account)
/// ```
package struct EngineQueryBuilder: Sendable {
    /// The analyser the writer cut the stored tokens with.
    private let analyzer: any SearchAnalyzing
    /// What `with:` stands for.
    private let with: any SearchWithResolving

    /// A builder over `analyzer`, resolving `with:` through `with`.
    package init(analyzer: any SearchAnalyzing, with: any SearchWithResolving) {
        self.analyzer = analyzer
        self.with = with
    }

    /// The engine query of `query` under `sort` within `scope`.
    /// The most conversations a grant writes into the index query as one requirement; a larger grant is applied to
    /// each match the walk reads, before it is scored, and to the counts.
    package static var largestIndexedGrant: Int { 200 }

    /// The engine query of `query` under `sort` within `scope`, and within `visible` when a program's grant limits the
    /// conversations (nil: every conversation).
    package func query(
        _ query: StructuredQuery, sort: SearchSort, scope: SearchScope, visible: Set<RoomId>? = nil, account: UserId? = nil
    ) throws(SearchQueryGap) -> EngineQuery {
        var requirements: [EngineRequirement] = []
        var keys = KeyBounds()
        var mentionsMe = false
        for requirement in query.requirements {
            if let account, let condition = requirement.anyOf.first(where: { $0.test == .mentions(account) }) {
                guard requirement.anyOf.count == 1, !condition.excluded else {
                    throw .notInIndex(condition.test)
                }
                mentionsMe = true
            } else {
                try add(requirement, to: &requirements, keys: &keys)
            }
        }
        if case .rooms(let rooms) = scope {
            requirements.append(
                EngineRequirement(anyOf: rooms.rooms.sorted(by: Self.byID).map { EngineCondition(excluded: false, clause: .field(.conversation($0))) }))
        }
        guard mentionsMe || requirements.contains(where: { $0.anyOf.contains { !$0.excluded } || $0.anyOf.isEmpty }) else {
            throw .nothingToMatch
        }
        var filtered: Set<RoomId>?
        if let visible {
            if visible.count <= Self.largestIndexedGrant {
                requirements.append(
                    EngineRequirement(anyOf: visible.sorted(by: Self.byID).map { EngineCondition(excluded: false, clause: .field(.conversation($0))) }))
            } else {
                filtered = visible
            }
        }
        return EngineQuery(
            requirements: requirements, keys: keys.range, order: Self.order(of: sort), visible: filtered, mentionsMe: mentionsMe)
    }

    /// Adds what `requirement` asks to `requirements` or to `keys`.
    private func add(
        _ requirement: QueryRequirement, to requirements: inout [EngineRequirement], keys: inout KeyBounds
    ) throws(SearchQueryGap) {
        let dates = requirement.anyOf.filter { if case .time = $0.test { true } else { false } }
        if !dates.isEmpty {
            guard requirement.anyOf.count == 1, let date = dates.first, case .time(let notBefore, let before) = date.test else {
                throw .dateInsideOr
            }
            try keys.add(notBefore: notBefore, before: before, excluded: date.excluded)
            return
        }
        let excluded = requirement.anyOf.filter(\.excluded)
        if !excluded.isEmpty && excluded.count != requirement.anyOf.count {
            throw .exclusionInsideOr
        }
        if excluded.isEmpty {
            var conditions: [EngineCondition] = []
            var vacuous = true
            for condition in requirement.anyOf {
                let clauses = try clauses(of: condition.test)
                if case .some(let found) = clauses {
                    vacuous = false
                    conditions += found.map { EngineCondition(excluded: false, clause: $0) }
                }
            }
            if !vacuous {
                requirements.append(EngineRequirement(anyOf: conditions))
            }
            return
        }
        // Every condition excluded: `-a OR -b` is "not both", one requirement of excluded conditions that
        // `MatchPlan` writes as NOT (a AND b). One excluded condition of several values (`-in:` a space) is "none
        // of them": a requirement each.
        if excluded.count == 1, let only = excluded.first {
            guard case .some(let found) = try clauses(of: only.test) else {
                return
            }
            for clause in found {
                requirements.append(EngineRequirement(anyOf: [EngineCondition(excluded: true, clause: clause)]))
            }
            return
        }
        var conditions: [EngineCondition] = []
        for condition in excluded {
            guard case .some(let found) = try clauses(of: condition.test) else {
                return
            }
            guard found.count == 1, let clause = found.first else {
                throw .exclusionInsideOr
            }
            conditions.append(EngineCondition(excluded: true, clause: clause))
        }
        requirements.append(EngineRequirement(anyOf: conditions))
    }

    /// The clauses a message may match for `test`, any one of them; nil when the test holds nothing to match (a
    /// term of punctuation only), so its condition says nothing.
    private func clauses(of test: QueryTest) throws(SearchQueryGap) -> [EngineClause]? {
        switch test {
        case .term(let typed, let beginning):
            let term = Self.withoutFormsOfOneLetter(analyzer.term(UserText(typed), beginning: beginning))
            return term.alternatives.isEmpty && term.parts.isEmpty ? nil : [.term(term)]
        case .phrase(let typed):
            let words = phrase(typed)
            return words.isEmpty ? nil : [.phrase(words)]
        case .sender(let user):
            return [.field(.sender(user))]
        case .conversation(let rooms):
            return rooms.sorted(by: Self.byID).map { .field(.conversation($0)) }
        case .with(let person):
            let rooms = with.directConversations(with: person).sorted(by: Self.byID).map { EngineClause.field(.conversation($0)) }
            let threads = with.threads(writtenBy: person).sorted { $0.rawValue < $1.rawValue }.map { EngineClause.field(.thread($0)) }
            return rooms + threads
        case .has(.file):
            return [.field(.kind(.file)), .field(.kind(.image))]
        case .has(let feature):
            guard let kind = Self.kind(of: feature) else {
                throw .notInIndex(test)
            }
            return [.field(.kind(kind))]
        case .inThread:
            return [.field(.kind(.thread))]
        case .inDirectConversation:
            return [.field(.kind(.direct))]
        case .mentions(let person):
            // The writer indexes a mention pill's user ID beside the name it shows (M5), so the person's ID typed whole,
            // the phrase of its words, finds their pills; a word of the ID alone does not.
            let term = analyzer.term(UserText(person.rawValue), beginning: false)
            return term.alternatives.isEmpty && term.parts.isEmpty ? nil : [.term(term)]
        case .reaction, .fileType:
            throw .notInIndex(test)
        case .time:
            throw .dateInsideOr
        }
    }

    /// A term of one letter or digit without its word forms, either side (M17, M24, the owner's report "it matches if
    /// a letter is there"): it finds the letter as a word, as a compound's part and with its accents, never a message
    /// only because one of its words has the letter as its form ("me" and "my" read as "I", "an" as "a"). A longer term
    /// keeps its forms: `go` still finds "went" (M17).
    static func withoutFormsOfOneLetter(_ term: AnalyzedTerm) -> AnalyzedTerm {
        guard term.parts.isEmpty,
            let word = term.alternatives.first(where: { $0.token.mark == .word && $0.grade != .form }),
            word.token.text.unicodeScalars.count == 1
        else {
            return term
        }
        return AnalyzedTerm(alternatives: term.alternatives.filter { $0.grade != .form }, parts: [])
    }

    /// A phrase's tokens, one per word position of the typed text as the analyser cuts it: the word itself where
    /// the position has one, else the Chinese or Japanese pair starting there, else the single character (M20).
    /// Word forms never apply inside a phrase (Q3).
    private func phrase(_ typed: String) -> [AnalyzedTerm] {
        let tokens = analyzer.document(UserText(typed))
        var byPosition: [Int32: [IndexToken]] = [:]
        for token in tokens {
            byPosition[token.position, default: []].append(token)
        }
        return byPosition.keys.sorted().compactMap { position in
            let here = byPosition[position] ?? []
            let chosen = [TokenMark.word, .cjkPair, .cjkCharacter].lazy.compactMap { mark in here.first { $0.mark == mark } }.first
            return chosen.map { AnalyzedTerm(alternatives: [TermAlternative(token: $0, beginning: false, grade: .folded)], parts: []) }
        }
    }

    /// The kind token of a `has:` feature, nil where the index keeps none.
    private static func kind(of feature: MessageFeature) -> SearchMessageKind? {
        switch feature {
        case .link: .link
        case .file: .file
        case .image: .image
        case .pin: .pin
        case .reaction: .reaction
        case .video, .audio, .poll, .location: nil
        }
    }

    /// The engine's order for a sort.
    private static func order(of sort: SearchSort) -> RankOrder {
        switch sort {
        case .relevance: .mostRelevant
        case .newest: .newest
        case .oldest: .oldest
        }
    }

    /// Room IDs in byte order, so the same query always builds the same expression.
    private static func byID(_ lhs: RoomId, _ rhs: RoomId) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// The document keys a query's dates keep, built up one date at a time (dates AND, Q5).
private struct KeyBounds {
    /// The smallest key kept.
    var lower: Int64 = 0
    /// The largest key kept.
    var upper: Int64 = .max
    /// Whether any date was given.
    var bounded = false

    /// Keeps only keys of messages sent at or after `notBefore` and before `before` (milliseconds), or, when
    /// `excluded`, only those outside that span.
    mutating func add(notBefore: Int64?, before: Int64?, excluded: Bool) throws(SearchQueryGap) {
        bounded = true
        switch (notBefore, before, excluded) {
        case (.some, .some, true):
            throw .excludedDateRange
        case (let start?, nil, true):
            upper = min(upper, Self.firstKey(of: start) - 1)
        case (nil, let end?, true):
            lower = max(lower, Self.firstKey(of: end))
        case (nil, nil, true):
            upper = -1
        case (let start, let end, false):
            if let start {
                lower = max(lower, Self.firstKey(of: start))
            }
            if let end {
                upper = min(upper, Self.firstKey(of: end) - 1)
            }
        }
    }

    /// The range, or nil when no date was given.
    var range: SearchKeyRange? {
        bounded ? SearchKeyRange(lower: SearchDocKey(rawValue: lower), upper: SearchDocKey(rawValue: max(upper, -1))) : nil
    }

    /// The first document key of millisecond `milliseconds` (clamped to the key's range).
    private static func firstKey(of milliseconds: Int64) -> Int64 {
        min(max(0, milliseconds), SearchDocKey.timestampLimit) << 16
    }
}
