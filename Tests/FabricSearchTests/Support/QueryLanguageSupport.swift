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
        let id: String
        /// Its name.
        let name: String
        /// Its canonical alias, `#x:server`.
        let alias: String?
        /// For a direct conversation, the other person's user ID.
        let directWith: String?
        /// For a space, the room IDs of its conversations.
        let children: [String]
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
            found = people.filter { $0.userID == id }
        case .localpart(let local):
            found = people.filter { $0.userID.hasPrefix("@" + local + ":") }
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
            found = rooms.filter { $0.id == id }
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

    /// The directory the resolver tests use: two people named Ava Chen, a space of two conversations, two
    /// conversations named Standup and a direct conversation with Ann.
    static let sample = StandInSearchDirectory(
        me: ResolvedPerson(userID: "@me:example.org", displayName: "Me"),
        people: [
            ResolvedPerson(userID: "@ann:example.org", displayName: "Ann Lee"),
            ResolvedPerson(userID: "@ava:example.org", displayName: "Ava Chen"),
            ResolvedPerson(userID: "@ava.chen:other.org", displayName: "Ava Chen"),
        ],
        rooms: [
            Room(id: "!design:example.org", name: "Design Review", alias: "#design-review:example.org", directWith: nil, children: []),
            Room(id: "!eng:example.org", name: "Engineering", alias: nil, directWith: nil, children: ["!api:example.org", "!web:example.org"]),
            Room(id: "!api:example.org", name: "API", alias: "#api:example.org", directWith: nil, children: []),
            Room(id: "!web:example.org", name: "Web", alias: nil, directWith: nil, children: []),
            Room(id: "!standup1:example.org", name: "Standup", alias: nil, directWith: nil, children: []),
            Room(id: "!standup2:example.org", name: "Standup", alias: nil, directWith: nil, children: []),
            Room(id: "!dm-ann:example.org", name: "Ann Lee", alias: nil, directWith: "@ann:example.org", children: []),
        ])
}
