package import FabricCore
package import FabricStore

/// What `with:` stands for, read once per query in the page's snapshot (Q table 2.3: in a direct conversation with
/// the person, or in a thread they wrote in): the person's direct conversations from the account store's
/// `direct_entry`, and the roots of the threads they wrote in from the search file, whose sender tokens find their
/// messages inside the index.
///
/// ```swift
/// let with = try StoredWithResolution.read(for: structured, file: searchFile, in: snapshot)
/// let query = try EngineQueryBuilder(analyzer: analyzer, with: with).query(structured, sort: .relevance, scope: .account)
/// ```
package struct StoredWithResolution: SearchWithResolving {
    /// Direct conversations by person.
    private let direct: [UserId: Set<RoomId>]
    /// Thread roots by writer.
    private let threads: [UserId: Set<EventId>]

    /// A resolution from its two halves.
    package init(direct: [UserId: Set<RoomId>], threads: [UserId: Set<EventId>]) {
        self.direct = direct
        self.threads = threads
    }

    /// The resolution of every person `query` names in `with:`, both halves read in one snapshot.
    package static func read<File: SearchMatchStore & ~Copyable>(
        for query: StructuredQuery, file: borrowing File, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> StoredWithResolution {
        let people = Self.people(in: query)
        return StoredWithResolution(direct: try directConversations(of: people, in: snapshot), threads: try threadRoots(of: people, in: file))
    }

    /// The people `query` names in `with:`, each once.
    package static func people(in query: StructuredQuery) -> Set<UserId> {
        Set(query.requirements.flatMap(\.anyOf).compactMap { condition in if case .with(let person) = condition.test { person } else { nil } })
    }

    /// Each person's direct conversations, from the account store's `direct_entry` (`m.direct`).
    package static func directConversations(of people: Set<UserId>, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [UserId: Set<RoomId>] {
        var direct: [UserId: Set<RoomId>] = [:]
        for person in people {
            let rooms = try snapshot.query(DirectRoomsQuery.ofUser, Parameters(person.rawValue, DirectEntryValidity.valid.rawValue))
            direct[person] = Set(rooms.compactMap { try? RoomId($0) })
        }
        return direct
    }

    /// The roots of the threads each person wrote in, from the search file.
    package static func threadRoots<File: SearchMatchStore & ~Copyable>(
        of people: Set<UserId>, in file: borrowing File
    ) throws(StoreFailure) -> [UserId: Set<EventId>] {
        var threads: [UserId: Set<EventId>] = [:]
        for person in people {
            threads[person] = try file.threadRoots(writtenBy: person)
        }
        return threads
    }

    /// The direct conversations with `person` the resolution found; none when it found none.
    package func directConversations(with person: UserId) -> Set<RoomId> {
        direct[person] ?? []
    }

    /// The roots of the threads `person` wrote in, as the resolution found them; none when it found none.
    package func threads(writtenBy person: UserId) -> Set<EventId> {
        threads[person] ?? []
    }
}

/// Reads the rooms `m.direct` lists for a user.
enum DirectRoomsQuery: StoreQuery {
    /// By user.
    case ofUser

    /// The user ID and the valid entries' code.
    typealias Bindings = Parameters<String, Int64>
    /// The room IDs.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT room_key FROM direct_entry WHERE user_key = ? AND validity = ?" }
    /// The sync module's tables.
    var module: SchemaModuleID { .sync }
    /// Once per person of a query's `with:`.
    var heat: StatementHeat { .hot }
}
