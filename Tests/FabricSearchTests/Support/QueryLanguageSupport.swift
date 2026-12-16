import FabricCore
import FabricTestTime
import Foundation
import Testing

@testable import FabricSearch

/// Fixtures for the search language's tests: a fixed present, time zones, and short builders of clause meanings.
enum LanguageFixture {
    /// Monday 2026-11-16, 15:00 in Los Angeles (UTC-8 then; UTC-7 until 1 November).
    static let monday = "2026-11-16T15:00:00-08:00"

    /// The instant an ISO 8601 text with an offset names.
    static func instant(_ text: String) throws -> Date {
        try Date(text, strategy: .iso8601)
    }

    /// A time zone by its identifier.
    static func zone(_ identifier: String) throws -> TimeZone {
        try #require(TimeZone(identifier: identifier))
    }

    /// A date context at `now` in `zone` (Los Angeles by default).
    static func context(
        now: String = monday, zone identifier: String = "America/Los_Angeles", months: [String] = [],
        weekdays: [String] = []
    ) throws -> QueryDateContext {
        QueryDateContext(
            now: try instant(now), timeZone: try zone(identifier), localMonthNames: months, localWeekdayNames: weekdays)
    }

    /// `text` parsed at the fixed Monday in Los Angeles.
    static func parse(_ text: String) throws -> ParsedSearchQuery {
        SearchQueryParser.parse(text, dates: try context())
    }

    /// The pieces random texts are made of, heavy in the language's and FTS5's syntax.
    static let pieces = [
        "a", "b", "é", "検", "👍", " ", "  ", "\n", "\"", "“", "”", "-", "*", ":", "OR", "or", "AND", "NEAR(", "(", ")",
        "#", "@", "!", "from:", "in:", "before:", "has:", "is:", "type:", "to:", "2026-11-16", "today", "me", "link",
        "x:y", "^", "{", "}", "noviembre", "deploy", "Ava Chen", ",", "pdf",
    ]

    /// `count` random texts of up to 60 pieces, the same for the same seed.
    static func randomTexts(count: Int, seed: UInt64) -> [String] {
        var generator = SplitMix64(seed: seed)
        return (0..<count).map { _ in
            (0..<Int.random(in: 0...60, using: &generator)).map { _ in pieces.randomElement(using: &generator) ?? "" }.joined()
        }
    }

    /// The kinds of `query`'s diagnostics, in order.
    static func kinds(_ query: ParsedSearchQuery) -> [SearchDiagnosticKind] {
        query.diagnostics.map(\.kind)
    }
}

/// Short builders of clause meanings for expectations.
enum Clause {
    /// A word.
    static func word(_ text: String, excluded: Bool = false) -> SearchClauseMeaning {
        SearchClauseMeaning(excluded: excluded, body: .word(text))
    }

    /// A prefix.
    static func prefix(_ text: String, excluded: Bool = false) -> SearchClauseMeaning {
        SearchClauseMeaning(excluded: excluded, body: .prefix(text))
    }

    /// A phrase.
    static func phrase(_ text: String, excluded: Bool = false) -> SearchClauseMeaning {
        SearchClauseMeaning(excluded: excluded, body: .phrase(text))
    }

    /// A filter.
    static func filter(_ filter: SearchFilter, excluded: Bool = false) -> SearchClauseMeaning {
        SearchClauseMeaning(excluded: excluded, body: .filter(filter))
    }

    /// The filter of the only clause of `query`, or nil.
    static func onlyFilter(of query: ParsedSearchQuery) -> SearchFilter? {
        guard query.groups.count == 1, query.groups[0].clauses.count == 1,
            case .filter(let filter) = query.groups[0].clauses[0].body
        else {
            return nil
        }
        return filter
    }
}

/// A stand-in for the people and room directories behind `SearchValueResolver`: fixed lists, exact matching
/// of names without case. The real resolver over the account's directories is a later piece.
struct StandInSearchDirectory: SearchValueResolver {
    /// A conversation and, for a space, its children.
    struct Room: Sendable {
        /// The room ID.
        let id: RoomId
        /// Its name.
        let name: String
        /// Its canonical alias, `#x:server`.
        let alias: String?
        /// For a direct conversation, the other person.
        let directWith: UserId?
        /// For a space, its conversations.
        let children: [RoomId]
    }

    /// The account's own user.
    let me: ResolvedPerson
    /// The people this account knows.
    let people: [ResolvedPerson]
    /// The conversations and spaces.
    let rooms: [Room]

    /// Resolves people by user ID, local part or name.
    func resolve(person value: PersonValue) async -> PersonResolution {
        let found: [ResolvedPerson]
        switch value {
        case .me:
            return .person(me)
        case .userID(let id):
            found = people.filter { $0.userID.rawValue == id }
        case .localpart(let local):
            found = people.filter { $0.userID.rawValue.hasPrefix("@" + local + ":") }
        case .name(let name):
            found = people.filter { $0.displayName.lowercased() == name.lowercased() }
        }
        switch found.count {
        case 0: return .notFound
        case 1: return .person(found[0])
        default: return .ambiguous(found)
        }
    }

    /// Resolves conversations by alias, ID, person or name; a space resolves to its children.
    func resolve(conversation value: ConversationValue) async -> ConversationResolution {
        let found: [Room]
        switch value {
        case .alias(let alias):
            found = rooms.filter { room in
                guard let full = room.alias else {
                    return false
                }
                return full == alias || full.hasPrefix(alias + ":")
            }
        case .roomID(let id):
            found = rooms.filter { $0.id.rawValue == id }
        case .direct(let person):
            guard case .person(let other) = await resolve(person: person) else {
                return .notFound
            }
            let direct = rooms.filter { $0.directWith == other.userID }
            return direct.isEmpty ? .notFound : .conversations(direct.map(Self.resolved))
        case .name(let name):
            found = rooms.filter { $0.name.lowercased() == name.lowercased() }
        }
        switch found.count {
        case 0:
            return .notFound
        case 1 where !found[0].children.isEmpty:
            return .conversations(rooms.filter { found[0].children.contains($0.id) }.map(Self.resolved))
        case 1:
            return .conversations([Self.resolved(found[0])])
        default:
            return .ambiguous(found.map(Self.resolved))
        }
    }

    /// A room as a resolution.
    static func resolved(_ room: Room) -> ResolvedConversation {
        ResolvedConversation(roomID: room.id, name: room.name)
    }

    /// A person by user ID and name.
    static func person(_ id: String, _ name: String) throws -> ResolvedPerson {
        ResolvedPerson(userID: try UserId(id), displayName: name)
    }

    /// A conversation by room ID and name.
    static func conversation(_ id: String, _ name: String) throws -> ResolvedConversation {
        ResolvedConversation(roomID: try RoomId(id), name: name)
    }

    /// The directory the resolver tests use: two people named Ava Chen, a space of two conversations, two
    /// conversations named Standup and a direct conversation with Ann.
    static func sample() throws -> StandInSearchDirectory {
        let room = { (id: String, name: String, alias: String?, direct: String?, children: [String]) throws -> Room in
            Room(
                id: try RoomId(id), name: name, alias: alias, directWith: try direct.map { try UserId($0) },
                children: try children.map { try RoomId($0) })
        }
        return StandInSearchDirectory(
            me: try person("@me:example.org", "Me"),
            people: [
                try person("@ann:example.org", "Ann Lee"), try person("@ava:example.org", "Ava Chen"),
                try person("@ava.chen:other.org", "Ava Chen"),
            ],
            rooms: [
                try room("!design:example.org", "Design Review", "#design-review:example.org", nil, []),
                try room("!eng:example.org", "Engineering", nil, nil, ["!api:example.org", "!web:example.org"]),
                try room("!api:example.org", "API", "#api:example.org", nil, []),
                try room("!web:example.org", "Web", nil, nil, []),
                try room("!standup1:example.org", "Standup", nil, nil, []),
                try room("!standup2:example.org", "Standup", nil, nil, []),
                try room("!dm-ann:example.org", "Ann Lee", nil, "@ann:example.org", []),
            ])
    }
}
