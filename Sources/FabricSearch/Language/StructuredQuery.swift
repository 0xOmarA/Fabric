package import FabricCore
internal import Foundation

/// The query as the index reader takes it (search engine design 4.7 item 5, `SearchRequest.query`): an AND of
/// requirements, each an OR of conditions, with every person and conversation resolved to its IDs and every date
/// to instants. Terms are as the person typed them: folding, splitting and word forms are the analyser's
/// (`SearchAnalyzer.term(_:beginning:)`), not this type's.
///
/// It is made from a `ResolvedSearchQuery` that has nothing unresolved (Q6); a program's structured arguments
/// add requirements with `adding(_:)`.
///
/// ```swift
/// guard let query = resolved.structured else { /* S7: say what is unresolved, show no messages */ }
/// let request = SearchRequest(query: query, sort: .relevance, scope: .account, cursor: nil, pageSize: 30)
/// ```
package struct StructuredQuery: Sendable, Hashable {
    /// What a message must meet: every requirement.
    package let requirements: [QueryRequirement]

    /// A query of these requirements.
    package init(requirements: [QueryRequirement]) {
        self.requirements = requirements
    }

    /// This query with `more` requirements after its own (a program's structured filters AND with its query).
    package func adding(_ more: [QueryRequirement]) -> StructuredQuery {
        StructuredQuery(requirements: requirements + more)
    }

    /// Whether the query asks nothing: no term and no filter.
    package var isEmpty: Bool { requirements.isEmpty }
}

/// One requirement: a message meets it when it meets at least one of the conditions.
package struct QueryRequirement: Sendable, Hashable {
    /// The conditions, at least one, each once, in the order typed.
    package let anyOf: [QueryCondition]

    /// A requirement.
    package init(anyOf: [QueryCondition]) {
        self.anyOf = anyOf
    }
}

/// One condition, possibly excluded.
package struct QueryCondition: Sendable, Hashable {
    /// Whether a message meets the condition by NOT matching `test` (`-word`, `-from:@bob`, Q2).
    package let excluded: Bool
    /// What is tested.
    package let test: QueryTest

    /// A condition.
    package init(excluded: Bool, test: QueryTest) {
        self.excluded = excluded
        self.test = test
    }
}

/// What a condition tests.
package enum QueryTest: Sendable, Hashable {
    /// A term as typed; `beginning` when it was written `term*` (M15) and may match the beginning of a word.
    /// For the word itself the analyser decides what matches (whole word, forms, parts: M9 to M14).
    case term(String, beginning: Bool)
    /// A phrase as typed, between its quotes (Q3).
    case phrase(String)
    /// `from:`: sent by this user.
    case sender(UserId)
    /// `with:`: in a direct conversation with this user, or in a thread they wrote in.
    case with(UserId)
    /// `mentions:`: mentions this user.
    case mentions(UserId)
    /// `in:`: in one of these conversations (a space's or a person's direct conversations are several).
    case conversation(Set<RoomId>)
    /// A date filter: sent at or after `notBefore` and before `before`, in milliseconds since 1970 as the
    /// document key holds them (Q12); either side open when nil.
    case time(notBefore: Int64?, before: Int64?)
    /// `has:` with one of its kinds.
    case has(MessageFeature)
    /// `has::e:` (anyone reacted with it) or, with `mine`, `hasmy::e:` (Q15's table).
    case reaction(EmojiValue, mine: Bool)
    /// `is:thread`: replies in a thread and roots that have replies.
    case inThread
    /// `is:dm`: in a direct conversation.
    case inDirectConversation
    /// `type:`: a file of any of these kinds or extensions.
    case fileType([FileTypeChoice])
}

/// The kinds `has:` names, beside reactions.
package enum MessageFeature: String, Sendable, Hashable, CaseIterable {
    /// Holds a link in its text.
    case link
    /// Is a file, image, video or audio message.
    case file
    /// Is an image.
    case image
    /// Is a video.
    case video
    /// Is audio.
    case audio
    /// Is a poll.
    case poll
    /// Is a location.
    case location
    /// Is pinned in its conversation now.
    case pin
    /// Has any reaction.
    case reaction
}

/// One entry of `type:` once read.
package enum FileTypeChoice: Sendable, Hashable {
    /// A kind of file.
    case kind(FileKind)
    /// A file name extension, lowercase, without its dot.
    case fileExtension(String)
}

/// How results are ordered (R1). The same messages under every sort (R2).
package enum SearchSort: String, Sendable, Hashable, CaseIterable {
    /// "Most Relevant", the default.
    case relevance
    /// "Newest".
    case newest
    /// "Oldest".
    case oldest
}

extension ResolvedSearchQuery {
    /// The query for the index reader; nil while any clause is unresolved, because then the search returns no
    /// messages and says why (Q6, S7).
    package var structured: StructuredQuery? {
        guard unresolved.isEmpty else {
            return nil
        }
        var requirements: [QueryRequirement] = []
        var seen = Set<[QueryCondition]>()
        for requirement in query.indexedRequirements {
            var conditions: [QueryCondition] = []
            var unique = Set<QueryCondition>()
            for index in requirement {
                guard let clause = query.clause(at: index), let test = test(of: clause, at: index) else {
                    return nil
                }
                let condition = QueryCondition(excluded: clause.excluded, test: test)
                if unique.insert(condition).inserted {
                    conditions.append(condition)
                }
            }
            if !conditions.isEmpty, seen.insert(conditions).inserted {
                requirements.append(QueryRequirement(anyOf: conditions))
            }
        }
        return StructuredQuery(requirements: requirements)
    }

    /// What `clause` at `index` tests; nil when its value has no resolution (never once `unresolved` is empty).
    private func test(of clause: SearchClause, at index: SearchClauseIndex) -> QueryTest? {
        switch clause.body {
        case .word(let text):
            return .term(text, beginning: false)
        case .prefix(let text):
            return .term(text, beginning: true)
        case .phrase(let text):
            return .phrase(text)
        case .filter(let filter):
            return test(of: filter, at: index)
        }
    }

    /// What a filter tests.
    private func test(of filter: SearchFilter, at index: SearchClauseIndex) -> QueryTest? {
        switch filter {
        case .from:
            return person(at: index).map(QueryTest.sender)
        case .with:
            return person(at: index).map(QueryTest.with)
        case .mentions:
            return person(at: index).map(QueryTest.mentions)
        case .inConversation:
            guard case .conversations(let rooms) = conversations[index] else {
                return nil
            }
            return .conversation(Set(rooms.map(\.roomID)))
        case .date:
            return filter.timeBounds.map { .time(notBefore: $0.notBefore.map(Self.milliseconds), before: $0.before.map(Self.milliseconds)) }
        case .has(let value):
            return Self.test(of: value)
        case .hasMine(.emoji(let emoji)):
            return .reaction(emoji, mine: true)
        case .hasMine(.unreadable), .state(.unreadable):
            return nil
        case .state(.thread):
            return .inThread
        case .state(.dm):
            return .inDirectConversation
        case .fileType(let values):
            var choices: [FileTypeChoice] = []
            for value in values {
                switch value {
                case .kind(let kind): choices.append(.kind(kind))
                case .fileExtension(let name): choices.append(.fileExtension(name))
                case .unreadable: return nil
                }
            }
            return .fileType(choices)
        }
    }

    /// The one user the person filter at `index` resolved to.
    private func person(at index: SearchClauseIndex) -> UserId? {
        guard case .person(let person) = people[index] else {
            return nil
        }
        return person.userID
    }

    /// What a `has:` value tests.
    private static func test(of value: HasValue) -> QueryTest? {
        switch value {
        case .link: .has(.link)
        case .file: .has(.file)
        case .image: .has(.image)
        case .video: .has(.video)
        case .audio: .has(.audio)
        case .poll: .has(.poll)
        case .location: .has(.location)
        case .pin: .has(.pin)
        case .reaction: .has(.reaction)
        case .emoji(let emoji): .reaction(emoji, mine: false)
        case .unreadable: nil
        }
    }

    /// An instant in whole milliseconds since 1970, rounded down.
    private static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000).rounded(.down))
    }
}
