package import FabricCore

/// Turns the people and conversations a query names into users and rooms (Q10, Q11). The parser yields what was
/// typed; a resolver over the account's people and room directories decides who or what it is, so the window can
/// say "No person named …" (S7) and a program gets the candidates (`understood.unresolved`).
///
/// ```swift
/// let resolved = await query.resolved(by: directory)
/// if !resolved.unresolved.isEmpty { /* show S7, run nothing */ }
/// ```
package protocol SearchValueResolver: Sendable {
    /// Who `value` names: `me` is the account's user; a user ID the person with that ID wherever they are known;
    /// `@local` and a display name the one person they name, or the candidates when they name several.
    func resolve(person value: PersonValue) async -> PersonResolution
    /// What `value` names: an alias or room ID its room; `@person` every direct conversation with that person; a
    /// space's name every conversation of the space and its subspaces; a conversation's name that conversation,
    /// or the candidates when several share it.
    func resolve(conversation value: ConversationValue) async -> ConversationResolution
}

/// A person a value resolved to.
package struct ResolvedPerson: Sendable, Hashable {
    /// The user ID, `@alice:example.org`.
    package let userID: UserId
    /// The name to show for them.
    package let displayName: String

    /// A person.
    package init(userID: UserId, displayName: String) {
        self.userID = userID
        self.displayName = displayName
    }
}

/// A conversation a value resolved to.
package struct ResolvedConversation: Sendable, Hashable {
    /// The room ID.
    package let roomID: RoomId
    /// The name to show for it.
    package let name: String

    /// A conversation.
    package init(roomID: RoomId, name: String) {
        self.roomID = roomID
        self.name = name
    }
}

/// Who a person value names.
package enum PersonResolution: Sendable, Hashable {
    /// Exactly one person.
    case person(ResolvedPerson)
    /// Several people, none of them the one: the filter is unresolved and these are offered (S7).
    case ambiguous([ResolvedPerson])
    /// Nobody this account knows.
    case notFound
    /// The directories could not be read, so whether anyone is named is not known: the filter is unresolved, and
    /// nothing may say there is no such person.
    case lookupFailed
}

/// What a conversation value names.
package enum ConversationResolution: Sendable, Hashable {
    /// These conversations, at least one (a space's or a person's several count as one answer).
    case conversations([ResolvedConversation])
    /// Several conversations share the name: the filter is unresolved and these are offered (S7).
    case ambiguous([ResolvedConversation])
    /// No conversation this account is in or has left.
    case notFound
    /// The directories could not be read, so whether any conversation is named is not known: the filter is
    /// unresolved, and nothing may say there is no such conversation.
    case lookupFailed
}

/// A query with every person and conversation it names resolved.
package struct ResolvedSearchQuery: Sendable, Hashable {
    /// The query.
    package let query: ParsedSearchQuery
    /// The resolution of each person filter's clause.
    package let people: [SearchClauseIndex: PersonResolution]
    /// The resolution of each conversation filter's clause.
    package let conversations: [SearchClauseIndex: ConversationResolution]

    /// A resolved query.
    package init(
        query: ParsedSearchQuery,
        people: [SearchClauseIndex: PersonResolution],
        conversations: [SearchClauseIndex: ConversationResolution]
    ) {
        self.query = query
        self.people = people
        self.conversations = conversations
    }

    /// The clauses whose filter names nothing it can use, in text order: people and conversations not found, ambiguous
    /// or not looked up because the directories failed, and values no modifier takes (`before:someday`). While any is left the search returns no
    /// messages (Q6), excluded and OR-ed clauses included, so a filter is never dropped silently.
    package var unresolved: [SearchClauseIndex] {
        query.indexedClauses.compactMap { index, clause in
            guard case .filter(let filter) = clause.body else {
                return nil
            }
            if filter.isUnreadable {
                return index
            }
            switch people[index] {
            case .ambiguous, .notFound, .lookupFailed: return index
            case .person, nil: break
            }
            switch conversations[index] {
            case .ambiguous, .notFound, .lookupFailed: return index
            case .conversations, nil: return nil
            }
        }
    }
}

extension ParsedSearchQuery {
    /// The query with each person and conversation filter resolved by `resolver`, one call per clause.
    package func resolved(by resolver: some SearchValueResolver) async -> ResolvedSearchQuery {
        var people: [SearchClauseIndex: PersonResolution] = [:]
        var conversations: [SearchClauseIndex: ConversationResolution] = [:]
        for (index, clause) in indexedClauses {
            guard case .filter(let filter) = clause.body else {
                continue
            }
            switch filter {
            case .from(let person), .with(let person), .mentions(let person):
                people[index] = await resolver.resolve(person: person)
            case .inConversation(let conversation):
                conversations[index] = await resolver.resolve(conversation: conversation)
            case .date, .has, .hasMine, .state, .fileType:
                continue
            }
        }
        return ResolvedSearchQuery(query: self, people: people, conversations: conversations)
    }
}
