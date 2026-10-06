package import FabricCore
package import FabricStore

/// Room and people search over the local directories (DC 14.6, SEARCH-06): every joined, invited and knocked
/// room by name, alias, topic and, for DMs and small rooms, members; every member of a joined room by display
/// name and user ID; offline, at any sync state.
///
/// Queries of one or two characters use the word tables with a prefix (`"so"*`), longer ones the trigram tables
/// (D16); every term is an FTS5 string literal, so nothing typed becomes FTS syntax (SEARCH-03). Results come in
/// FTS5 `rank` order (these tables keep term frequencies, unlike the message index).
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
    /// The readers.
    private let readers: ReaderPool
    /// Where FTS5 damage of the directory tables is reported.
    private let damage: any SearchDamageSink

    /// A search over `readers` reporting damage to `damage`.
    package init(readers: ReaderPool, damage: any SearchDamageSink) {
        self.readers = readers
        self.damage = damage
    }

    /// The rooms whose directory row matches every term of `text`, best first; throws `corruptProjection` (after
    /// reporting it) when the directory tables are damaged.
    package func rooms(matching text: UserText, limit: Int) async throws(StoreFailure) -> [RoomId] {
        guard let match = DirectoryMatch(text.searchCharacters) else {
            return []
        }
        return try await reportingDamage { () async throws(StoreFailure) -> [RoomId] in
            try await readers.read { snapshot throws(StoreFailure) in
                let nids: [RoomNid] =
                    switch match.table {
                    case .trigram: try snapshot.query(RoomDirectoryQuery.trigram, Parameters(match.expression, Int64(limit)))
                    case .word: try snapshot.query(RoomDirectoryQuery.word, Parameters(match.expression, Int64(limit)))
                    }
                var rooms: [RoomId] = []
                for nid in nids {
                    if case .interned(let room) = try snapshot.identifier(of: nid) {
                        rooms.append(room)
                    }
                }
                return rooms
            }.value
        }
    }

    /// The people whose directory row matches every term of `text`, best first; throws `corruptProjection` (after
    /// reporting it) when the directory tables are damaged.
    package func people(matching text: UserText, limit: Int) async throws(StoreFailure) -> [LocalPerson] {
        guard let match = DirectoryMatch(text.searchCharacters) else {
            return []
        }
        return try await reportingDamage { () async throws(StoreFailure) -> [LocalPerson] in
            try await readers.read { snapshot throws(StoreFailure) -> [PeopleRow] in
                switch match.table {
                case .trigram: try snapshot.query(PeopleQuery.trigram, Parameters(match.expression, Int64(limit)))
                case .word: try snapshot.query(PeopleQuery.word, Parameters(match.expression, Int64(limit)))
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
    /// The user.
    package let user: UserId
    /// The user's distinct display names in the joined rooms the account shares with them.
    package let displayNames: [UserText]
}

/// The FTS5 MATCH expression of a directory query and the table it runs on.
struct DirectoryMatch: Equatable {
    /// Which tokenization answers it.
    let table: DirectoryTable
    /// The expression: every term as an FTS5 string, ANDed; word-table terms with a prefix star.
    let expression: String

    /// The match of `text`; nil when it has no term.
    init?(_ text: String) {
        let terms = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else {
            return nil
        }
        if terms.contains(where: { $0.unicodeScalars.count < 3 }) {
            table = .word
            expression = terms.map { Self.literal($0) + "*" }.joined(separator: " AND ")
        } else {
            table = .trigram
            expression = terms.map(Self.literal).joined(separator: " AND ")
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
enum RoomDirectoryQuery: StoreQuery {
    /// The trigram table.
    case trigram
    /// The word table.
    case word

    /// The expression and the limit.
    typealias Bindings = Parameters<String, Int64>
    /// The rooms.
    typealias Row = RoomNid

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .trigram: "SELECT rowid FROM room_directory_tri WHERE room_directory_tri MATCH ? ORDER BY rank LIMIT ?"
        case .word: "SELECT rowid FROM room_directory_word WHERE room_directory_word MATCH ? ORDER BY rank LIMIT ?"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per switcher keystroke.
    var heat: StatementHeat { .hot }
}

/// One matched people row.
struct PeopleRow: SQLRowDecodable, Sendable {
    /// The user ID text.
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
enum PeopleQuery: StoreQuery {
    /// The trigram table.
    case trigram
    /// The word table.
    case word

    /// The expression and the limit.
    typealias Bindings = Parameters<String, Int64>
    /// The rows.
    typealias Row = PeopleRow

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .trigram: "SELECT user_id, display_name FROM people_tri WHERE people_tri MATCH ? ORDER BY rank LIMIT ?"
        case .word: "SELECT user_id, display_name FROM people_word WHERE people_word MATCH ? ORDER BY rank LIMIT ?"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
    /// Once per people-search keystroke.
    var heat: StatementHeat { .hot }
}
