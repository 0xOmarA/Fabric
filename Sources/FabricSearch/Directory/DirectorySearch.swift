package import FabricCore
package import FabricStore

/// Room and people search over the local directories (DC 14.6, SEARCH-06): every joined, invited and knocked
/// room by the name a person sees for it, every member of a joined room by display name and user ID; offline, at any
/// sync state.
///
/// Every term matches at a word's beginning, whatever its length (the word tables, `"so"*`), so "s" never offers a
/// room for an "s" inside a word; a query whose every term is three or more characters of a script written without
/// spaces (Chinese, Japanese, Thai) matches by character sequence (the trigram tables, D16). Every term is an FTS5
/// string literal, so nothing typed becomes FTS syntax (SEARCH-03). Results come in FTS5 `rank` order (these tables
/// keep term frequencies, unlike the message index).
///
/// A room matches by its name or its aliases' local parts (`#design:example.org` by "design", never by "example"); a
/// room with neither, whose shown name is made of its members, by its members' display names and user IDs' local
/// parts, the account's own excepted (spec M26). Never by its topic, never by a member of a named room, never
/// by a server's name. A person matches by display name, or by the beginning of the user ID's local part. The rooms'
/// rule needs the row's columns, so the room statement reads up to `roomCandidateLimit` candidates of the columns that
/// can name a room and keeps those the rule accepts, in rank order.
///
/// A query failing with `SQLITE_CORRUPT_VTAB` (D15) is reported to the damage sink as `.directories` before the
/// failure is rethrown, so the directory rebuild runs on the next drain (DC 14.8). The directory writes delete and
/// insert through the content tables and never read old leaf pages, so a damaged leaf may be seen by queries
/// alone; without this report room and people search would stay broken for good.
///
/// ```swift
/// let rooms = try await DirectorySearch(readers: readers, damage: sink).rooms(matching: UserText("eng"), limit: 20)
/// ```
package struct DirectorySearch: Sendable {
    /// The most room rows one query reads before its rule picks the shown matches.
    static let roomCandidateLimit = 1_000

    private let readers: ReaderPool
    /// Where FTS5 damage of the directory tables is reported.
    private let damage: any SearchDamageSink
    /// The account's own user, never what names an unnamed room it is a member of; nil when unknown.
    private let account: UserId?

    /// Search the directory and report damaged rows. Supply `account` when its user is known.
    package init(readers: ReaderPool, damage: any SearchDamageSink, account: UserId? = nil) {
        self.readers = readers
        self.damage = damage
        self.account = account
    }

    /// The rooms whose shown name matches every term of `text`, best first; throws `corruptProjection` (after
    /// reporting it) when the directory tables are damaged.
    package func rooms(matching text: UserText, limit: Int) async throws(StoreFailure) -> [RoomId] {
        guard let match = DirectoryMatch(text.searchCharacters) else {
            return []
        }
        let account = self.account
        return try await reportingDamage { () async throws(StoreFailure) -> [RoomId] in
            try await readers.read { snapshot throws(StoreFailure) in
                let candidates: [RoomDirectoryRowRead] =
                    switch match.table {
                    case .trigram: try snapshot.query(RoomDirectoryQuery.trigram, Parameters(match.roomExpression, Int64(Self.roomCandidateLimit)))
                    case .word: try snapshot.query(RoomDirectoryQuery.word, Parameters(match.roomExpression, Int64(Self.roomCandidateLimit)))
                    }
                var rooms: [RoomId] = []
                for candidate in candidates where rooms.count < limit && match.names(candidate.shownName(account: account)) {
                    if case .interned(let room) = try snapshot.identifier(of: candidate.room) {
                        rooms.append(room)
                    }
                }
                return rooms
            }.value
        }
    }

    /// A list of participants can contain words the directory never stored, such as
    /// the locale's conjunction. Look up the leading name, then check the complete
    /// query against the same title the sidebar shows. Keep named rooms out of this pass.
    package func includingGroupTitles(
        _ rooms: [RoomId], matching text: UserText, limit: Int,
        title: @escaping @Sendable (RoomId, borrowing ReadTransaction) throws(StoreFailure) -> String?
    ) async throws(StoreFailure) -> [RoomId] {
        guard rooms.count < limit, let match = DirectoryMatch(text.searchCharacters),
            match.terms.count > 1, let first = match.terms.first else { return rooms }
        let prefix = "members : " + DirectoryMatch.literal(first.normalized) + "*"
        return try await reportingDamage { () async throws(StoreFailure) -> [RoomId] in
            try await readers.read { snapshot throws(StoreFailure) in
                var found = rooms
                let candidates = try snapshot.query(RoomDirectoryQuery.word, Parameters(prefix, Int64(Self.roomCandidateLimit)))
                for row in candidates where row.name.isEmpty && row.aliases.isEmpty {
                    guard case .interned(let room) = try snapshot.identifier(of: row.room), !found.contains(room),
                        let name = try title(room, snapshot), match.names(name) else { continue }
                    found.append(room)
                    if found.count == limit { break }
                }
                return found
            }.value
        }
    }

    /// The people whose display name, or user ID's local part, matches every term of `text`, best first; throws
    /// `corruptProjection` (after reporting it) when the directory tables are damaged.
    package func people(matching text: UserText, limit: Int) async throws(StoreFailure) -> [LocalPerson] {
        guard let match = DirectoryMatch(text.searchCharacters) else {
            return []
        }
        return try await reportingDamage { () async throws(StoreFailure) -> [LocalPerson] in
            try await readers.read { snapshot throws(StoreFailure) -> [PeopleRow] in
                switch match.table {
                case .trigram: try snapshot.query(PeopleQuery.trigram, Parameters(match.peopleExpression, Int64(limit)))
                case .word: try snapshot.query(PeopleQuery.word, Parameters(match.peopleExpression, Int64(limit)))
                }
            }.value.compactMap(\.person)
        }
    }

    /// Runs `body`; FTS5 damage it meets (`corruptProjection` naming the search projection) is reported as
    /// `.directories` and rethrown, any other failure only rethrown.
    private func reportingDamage<Value: Sendable>(_ body: () async throws(StoreFailure) -> Value) async throws(StoreFailure) -> Value {
        do throws(StoreFailure) {
            return try await body()
        } catch .corruptProjection(SearchIndex.name) {
            await damage.damaged(.directories)
            throw .corruptProjection(SearchIndex.name)
        }
    }
}

/// One person of the local people directory.
package struct LocalPerson: Sendable, Equatable {
    package let user: UserId
    /// The user's distinct display names in the joined rooms the account shares with them.
    package let displayNames: [UserText]
}

/// The FTS5 MATCH expressions of a directory query, the table they run on, and the rule a room's shown name must meet.
struct DirectoryMatch: Equatable {
    /// Which tokenization answers it.
    let table: DirectoryTable
    /// The terms, as the message search parses them.
    let terms: [SearchTerm]
    /// The rooms' expression: every term in the columns that can name a room (name, aliases, members; never the
    /// topic), ANDed; word-table terms with a prefix star.
    let roomExpression: String
    /// The people's expression: every term in the display name, or at the start of the user ID (its local part),
    /// ANDed; word-table terms with a prefix star.
    let peopleExpression: String

    /// The match of `text`; nil when it has no term.
    init?(_ text: String) {
        let terms = QueryParser.terms(of: text)
        guard !terms.isEmpty else {
            return nil
        }
        self.terms = terms
        if terms.allSatisfy({ $0.matching == .sequence && $0.normalized.unicodeScalars.count >= 3 }) {
            table = .trigram
            roomExpression = terms.map { "{name alias members} : " + Self.literal($0.normalized) }.joined(separator: " AND ")
            peopleExpression = terms.map { "{display_name user_id} : " + Self.literal($0.normalized) }.joined(separator: " AND ")
        } else {
            table = .word
            roomExpression = terms.map { "{name alias members} : " + Self.literal($0.normalized) + "*" }.joined(separator: " AND ")
            peopleExpression = terms.map { term in
                let prefix = Self.literal(term.normalized) + "*"
                return "({display_name} : \(prefix) OR {user_id} : ^\(prefix))"
            }.joined(separator: " AND ")
        }
    }

    /// Whether every term matches `name`, a room's shown name, at a word's beginning (`SearchMarkRule.name`), or as a
    /// character sequence for a script written without spaces.
    func names(_ name: String) -> Bool {
        let text = Array(SearchNormalizer.normalize(name).unicodeScalars)
        return terms.allSatisfy { term in
            let matching: TermMatching = term.matching == .wholeWords && term.form == .word ? .wordBeginning : term.matching
            let scalars = Array(term.normalized.unicodeScalars)
            return WordMatch.starts(of: scalars, in: text).contains { WordMatch.occurrence(scalars, matching: matching, at: $0, in: text) != nil }
        }
    }

    /// `text` as an FTS5 string literal: double quotes doubled, the whole wrapped in double quotes.
    static func literal(_ text: String) -> String {
        "\"" + text.replacing("\"", with: "\"\"") + "\""
    }
}

/// The two tokenizations of the directories (D16).
enum DirectoryTable: Equatable {
    /// `trigram remove_diacritics 1`, for terms of three or more characters.
    case trigram
    /// `unicode61 remove_diacritics 2` with prefix indexes, for shorter terms.
    case word
}

/// Matches the room directory.
/// Once per switcher keystroke.
enum RoomDirectoryQuery: StoreQuery, SearchStatement {
    case trigram
    case word

    /// The expression and the most candidates.
    typealias Bindings = Parameters<String, Int64>
    /// The rooms with the columns that can name them.
    typealias Row = RoomDirectoryRowRead

    var sql: StaticString {
        switch self {
        case .trigram:
            "SELECT rowid, name, alias, members FROM room_directory_tri WHERE room_directory_tri MATCH ? ORDER BY rank LIMIT ?"
        case .word:
            "SELECT rowid, name, alias, members FROM room_directory_word WHERE room_directory_word MATCH ? ORDER BY rank LIMIT ?"
        }
    }
}

/// One room directory row as a query reads it: the room and the columns that can name it.
struct RoomDirectoryRowRead: SQLRowDecodable, Sendable {
    let room: RoomNid
    /// `m.room.name`.
    let name: String
    /// The aliases, space-separated.
    let aliases: String
    /// One member per line: display name and user ID.
    let members: String

    /// Decodes `rowid, name, alias, members`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let raw = try row.int64(0)
        do {
            room = try RoomNid(raw)
        } catch {
            throw row.failure(0, .outOfRange)
        }
        name = try row.text(1)
        aliases = try row.text(2)
        members = try row.text(3)
    }

    /// The names a person sees for the room, as far as the row tells them: its name and its aliases' local parts;
    /// with neither, its members' display names and user IDs' local parts, `account`'s own line left out.
    func shownName(account: UserId?) -> String {
        if !name.isEmpty || !aliases.isEmpty {
            return ([name] + aliases.split(separator: " ").map { Self.localPart(of: $0) }).filter { !$0.isEmpty }.joined(separator: "\n")
        }
        return members.split(separator: "\n").compactMap { line -> String? in
            let words = line.split(separator: " ")
            guard let id = words.last, id.hasPrefix("@") else {
                return String(line)
            }
            if let account, id == account.rawValue {
                return nil
            }
            return (words.dropLast().map(String.init) + [Self.localPart(of: id)]).joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// The local part of an alias or user ID: `#design:example.org` gives "design".
    static func localPart(of identifier: Substring) -> String {
        let body = identifier.drop { $0 == "#" || $0 == "@" }
        return String(body.prefix { $0 != ":" })
    }
}

/// One matched people row.
struct PeopleRow: SQLRowDecodable, Sendable {
    let userId: String
    /// The display names, one per line.
    let names: String

    /// Decodes `user_id, display_name`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        userId = try row.text(0)
        names = try row.text(1)
    }

    /// The person, when the stored user ID parses.
    var person: LocalPerson? {
        guard let user = try? UserId(userId) else {
            return nil
        }
        return LocalPerson(user: user, displayNames: names.split(separator: "\n").map { UserText(String($0)) })
    }
}

/// Matches the people directory.
/// Once per people-search keystroke.
enum PeopleQuery: StoreQuery, SearchStatement {
    case trigram
    case word

    /// The expression and the limit.
    typealias Bindings = Parameters<String, Int64>
    typealias Row = PeopleRow

    var sql: StaticString {
        switch self {
        case .trigram: "SELECT user_id, display_name FROM people_tri WHERE people_tri MATCH ? ORDER BY rank LIMIT ?"
        case .word: "SELECT user_id, display_name FROM people_word WHERE people_word MATCH ? ORDER BY rank LIMIT ?"
        }
    }
}
