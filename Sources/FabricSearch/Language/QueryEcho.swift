internal import FabricCore
package import FabricJSON
package import Foundation

/// How a query was read, for `search_messages`' `understood` field (the spec's "For programs"), so a model can
/// see what its query meant and correct it. Every string here is text the person or model typed, or a name from
/// the directories: the tool wraps each as untrusted text (AA 4.9).
///
/// The spec's fields are kept with their names: `terms`, `phrases`, `excluded`, `filters` (`modifier`, `value`,
/// `resolved_to`), `unresolved` (`modifier`, `value`, `candidates`). Added, each only where it has something:
/// `either` for OR groups, `excluded: true` on an excluded filter, `range` on a date filter, `reason` on an
/// unresolved filter, and `notes` for what the parser ignored or read as text. `resolved_to` is always a list,
/// because `in:` a space or a person resolves to several conversations. `corrected` is the typing-mistake
/// part's to add.
///
/// ```json
/// {"terms":["deploy*"],"phrases":[],"excluded":["report"],
///  "filters":[{"modifier":"from","value":"@ann","resolved_to":[{"id":"@ann:example.org","name":"Ann Lee"}]}],
///  "unresolved":[]}
/// ```
package struct QueryEcho: Sendable, Hashable {
    /// Words and beginnings (`deploy*`) every result holds, as typed.
    package let terms: [String]
    /// Phrases every result holds.
    package let phrases: [String]
    /// Words and phrases no result holds.
    package let excluded: [String]
    /// Filters that resolved.
    package let filters: [Filter]
    /// Filters that name nothing usable: the search returned no messages because of them (Q6).
    package let unresolved: [Unresolved]
    /// OR groups, each the canonical text of its clauses; their clauses are in no other list.
    package let either: [[String]]
    /// What the parser ignored or read as text, with the stretch of the query it concerns.
    package let notes: [Note]

    /// A resolved filter.
    package struct Filter: Sendable, Hashable {
        /// The modifier's name.
        package let modifier: String
        /// The value as written in canonical text, unquoted.
        package let value: String
        /// Whether it excludes.
        package let excluded: Bool
        /// The people or conversations it resolved to; empty for other filters.
        package let resolvedTo: [Named]
        /// For a date filter, the instants kept.
        package let range: TimeRange?
    }

    /// Instants kept by a date filter: at or after `from`, before `before`; a side is open when nil.
    package struct TimeRange: Sendable, Hashable {
        /// The first instant kept.
        package let from: Date?
        /// The first instant no longer kept.
        package let before: Date?
    }

    /// An unresolved filter.
    package struct Unresolved: Sendable, Hashable {
        /// The modifier's name.
        package let modifier: String
        /// The value as typed, unquoted.
        package let value: String
        /// Why: `not_found`, `ambiguous`, `unreadable` (a value no modifier takes), or `lookup_failed` (the
        /// directories could not be read, so nothing is known about the value; never to be told as "no such").
        package let reason: String
        /// For `ambiguous`, whom or what it may mean.
        package let candidates: [Named]
    }

    /// A user or conversation by ID and name.
    package struct Named: Sendable, Hashable {
        /// The user or room ID.
        package let id: String
        /// Its name.
        package let name: String
    }

    /// A parser note.
    package struct Note: Sendable, Hashable {
        /// A stable code: `unclosed_quote`, `empty_phrase`, `lone_minus`, `dangling_or`, `repeated_or`,
        /// `prefix_too_short`, `modifier_without_value`, `unsupported_modifier`, `unreadable_value`.
        package let code: String
        /// The stretch of the query it concerns.
        package let text: String
    }

    /// The echo as JSON, fields in the order above; `either` and `notes` only when not empty.
    package var json: JSONValue {
        var members: [JSONObject.Member] = [
            .init(key: "terms", value: .array(terms.map(JSONValue.string))),
            .init(key: "phrases", value: .array(phrases.map(JSONValue.string))),
            .init(key: "excluded", value: .array(excluded.map(JSONValue.string))),
            .init(key: "filters", value: .array(filters.map(\.json))),
            .init(key: "unresolved", value: .array(unresolved.map(\.json))),
        ]
        if !either.isEmpty {
            members.append(.init(key: "either", value: .array(either.map { .array($0.map(JSONValue.string)) })))
        }
        if !notes.isEmpty {
            members.append(.init(key: "notes", value: .array(notes.map { .object(["code": .string($0.code), "text": .string($0.text)]) })))
        }
        return .object(JSONObject(members: members))
    }
}

extension QueryEcho.Filter {
    /// The filter as JSON.
    var json: JSONValue {
        var members: [JSONObject.Member] = [
            .init(key: "modifier", value: .string(modifier)), .init(key: "value", value: .string(value)),
        ]
        if excluded {
            members.append(.init(key: "excluded", value: true))
        }
        if !resolvedTo.isEmpty {
            members.append(.init(key: "resolved_to", value: .array(resolvedTo.map(\.json))))
        }
        if let range {
            var bounds: [JSONObject.Member] = []
            if let from = range.from {
                bounds.append(.init(key: "from", value: .string(QueryEcho.rfc3339(from))))
            }
            if let before = range.before {
                bounds.append(.init(key: "before", value: .string(QueryEcho.rfc3339(before))))
            }
            members.append(.init(key: "range", value: .object(JSONObject(members: bounds))))
        }
        return .object(JSONObject(members: members))
    }
}

extension QueryEcho.Unresolved {
    /// The unresolved filter as JSON.
    var json: JSONValue {
        .object([
            "modifier": .string(modifier), "value": .string(value), "reason": .string(reason),
            "candidates": .array(candidates.map(\.json)),
        ])
    }
}

extension QueryEcho.Named {
    /// The ID and name as JSON.
    var json: JSONValue {
        .object(["id": .string(id), "name": .string(name)])
    }
}

extension QueryEcho {
    /// An instant as RFC 3339 in UTC, to the second.
    static func rfc3339(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt))
    }
}

extension ResolvedSearchQuery {
    /// How the query was read, for programs.
    package var echo: QueryEcho {
        var terms: [String] = []
        var phrases: [String] = []
        var excluded: [String] = []
        var filters: [QueryEcho.Filter] = []
        var unresolvedFilters: [QueryEcho.Unresolved] = []
        var either: [[String]] = []
        let unresolvedSet = Set(unresolved)
        for (groupIndex, group) in query.groups.enumerated() {
            if group.clauses.count > 1 {
                either.append(group.clauses.map(\.meaning.canonicalText))
            }
            for (position, clause) in group.clauses.enumerated() {
                let index = SearchClauseIndex(group: groupIndex, position: position)
                guard case .filter(let filter) = clause.body else {
                    if group.clauses.count == 1 {
                        Self.add(clause.meaning, terms: &terms, phrases: &phrases, excluded: &excluded)
                    }
                    continue
                }
                if unresolvedSet.contains(index) {
                    unresolvedFilters.append(unresolvedEcho(filter, at: index))
                } else if group.clauses.count == 1 {
                    filters.append(filterEcho(filter, excluded: clause.excluded, at: index))
                }
            }
        }
        let notes = query.diagnostics.map { QueryEcho.Note(code: Self.code(of: $0.kind), text: $0.span.slice(of: query.text)) }
        return QueryEcho(
            terms: terms, phrases: phrases, excluded: excluded, filters: filters, unresolved: unresolvedFilters, either: either,
            notes: notes)
    }

    /// Files a word, beginning or phrase under its list.
    private static func add(_ meaning: SearchClauseMeaning, terms: inout [String], phrases: inout [String], excluded: inout [String]) {
        let text: String
        switch meaning.body {
        case .word(let word): text = word
        case .prefix(let stem): text = stem + "*"
        case .phrase(let phrase):
            if meaning.excluded {
                excluded.append(phrase)
            } else {
                phrases.append(phrase)
            }
            return
        case .filter: return
        }
        if meaning.excluded {
            excluded.append(text)
        } else {
            terms.append(text)
        }
    }

    /// The echo of a resolved filter.
    private func filterEcho(_ filter: SearchFilter, excluded: Bool, at index: SearchClauseIndex) -> QueryEcho.Filter {
        var named: [QueryEcho.Named] = []
        if case .person(let person) = people[index] {
            named = [QueryEcho.Named(id: person.userID.rawValue, name: person.displayName)]
        }
        if case .conversations(let rooms) = conversations[index] {
            named = rooms.map { QueryEcho.Named(id: $0.roomID.rawValue, name: $0.name) }
        }
        let range = filter.timeBounds.map { QueryEcho.TimeRange(from: $0.notBefore, before: $0.before) }
        return QueryEcho.Filter(
            modifier: filter.modifier.rawValue, value: filter.canonicalValue, excluded: excluded, resolvedTo: named, range: range)
    }

    /// The echo of an unresolved filter.
    private func unresolvedEcho(_ filter: SearchFilter, at index: SearchClauseIndex) -> QueryEcho.Unresolved {
        var reason = "unreadable"
        var candidates: [QueryEcho.Named] = []
        switch people[index] {
        case .ambiguous(let found):
            reason = "ambiguous"
            candidates = found.map { QueryEcho.Named(id: $0.userID.rawValue, name: $0.displayName) }
        case .notFound:
            reason = "not_found"
        case .lookupFailed:
            reason = "lookup_failed"
        case .person, nil:
            break
        }
        switch conversations[index] {
        case .ambiguous(let found):
            reason = "ambiguous"
            candidates = found.map { QueryEcho.Named(id: $0.roomID.rawValue, name: $0.name) }
        case .notFound:
            reason = "not_found"
        case .lookupFailed:
            reason = "lookup_failed"
        case .conversations, nil:
            break
        }
        return QueryEcho.Unresolved(modifier: filter.modifier.rawValue, value: filter.canonicalValue, reason: reason, candidates: candidates)
    }

    /// The stable code of a diagnostic.
    private static func code(of kind: SearchDiagnosticKind) -> String {
        switch kind {
        case .unclosedQuote: "unclosed_quote"
        case .emptyPhrase: "empty_phrase"
        case .loneMinus: "lone_minus"
        case .danglingOr: "dangling_or"
        case .repeatedOr: "repeated_or"
        case .prefixTooShort: "prefix_too_short"
        case .modifierWithoutValue: "modifier_without_value"
        case .unsupportedModifier: "unsupported_modifier"
        case .unreadableValue: "unreadable_value"
        }
    }
}
