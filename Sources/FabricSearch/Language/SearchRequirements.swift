/// One condition a message must meet: at least one of the alternatives holds.
package struct SearchRequirement: Sendable, Hashable {
    /// The alternatives, at least one, in the order typed, each once.
    package let alternatives: [SearchClauseMeaning]

    /// A requirement.
    package init(alternatives: [SearchClauseMeaning]) {
        self.alternatives = alternatives
    }
}

extension ParsedSearchQuery {
    /// What a message must meet, AND over the list, for the engine (Q1, Q5, Q8).
    ///
    /// A group is a requirement, except that repeated positive `from:`, `with:`, `mentions:`, `in:` and `type:`
    /// clauses that stand alone join one requirement of their values (Q5: `from:@ann from:@bob` is a message from
    /// either), at the place of the first. Dates, `has:`, `hasmy:` and `is:` stay one requirement each (they AND).
    /// A clause or a requirement typed twice counts once (Q8); words, prefixes and phrases compare after the
    /// index's folding, so `Budget budget` is one requirement.
    ///
    /// `type:` joining is a reading of the spec, which says nothing about repeating it: a file has one type, so
    /// ANDing two would find nothing, and `type:pdf,key` already means either.
    package var requirements: [SearchRequirement] {
        indexedRequirements.map { indices in
            SearchRequirement(alternatives: indices.compactMap { clause(at: $0)?.meaning })
        }
    }

    /// `requirements` as the places of their clauses, the first of each set of duplicates.
    package var indexedRequirements: [[SearchClauseIndex]] {
        var result: [[SearchClauseIndex]] = []
        var resultKeys: [Set<RequirementKey>] = []
        var joined: [SearchModifier: Int] = [:]
        var seenRequirements = Set<Set<RequirementKey>>()
        for (groupIndex, group) in groups.enumerated() {
            var alternatives: [SearchClauseIndex] = []
            var keys = Set<RequirementKey>()
            for (position, clause) in group.clauses.enumerated() where keys.insert(RequirementKey(clause.meaning)).inserted {
                alternatives.append(SearchClauseIndex(group: groupIndex, position: position))
            }
            if alternatives.count == 1, let only = clause(at: alternatives[0]),
                let modifier = Self.joiningModifier(of: only.meaning)
            {
                if let at = joined[modifier] {
                    if resultKeys[at].insert(RequirementKey(only.meaning)).inserted {
                        result[at].append(alternatives[0])
                    }
                } else {
                    joined[modifier] = result.count
                    result.append(alternatives)
                    resultKeys.append(keys)
                }
                continue
            }
            if seenRequirements.insert(keys).inserted {
                result.append(alternatives)
                resultKeys.append(keys)
            }
        }
        return result
    }

    /// The modifier under which a lone positive clause joins others of its kind; nil for clauses that AND.
    private static func joiningModifier(of meaning: SearchClauseMeaning) -> SearchModifier? {
        guard !meaning.excluded, case .filter(let filter) = meaning.body else {
            return nil
        }
        switch filter {
        case .from, .with, .mentions, .inConversation, .fileType:
            return filter.modifier
        case .date, .has, .hasMine, .state:
            return nil
        }
    }
}

/// A clause meaning as duplicates compare (Q8): text folded as the index folds it, filters as read.
private struct RequirementKey: Hashable {
    /// Whether the clause excludes.
    let excluded: Bool
    /// The folded body.
    let body: SearchClauseBody

    /// The key of `meaning`.
    init(_ meaning: SearchClauseMeaning) {
        excluded = meaning.excluded
        switch meaning.body {
        case .word(let text): body = .word(QueryFolding.fold(text))
        case .prefix(let text): body = .prefix(QueryFolding.fold(text))
        case .phrase(let text): body = .phrase(QueryFolding.fold(text))
        case .filter: body = meaning.body
        }
    }
}
