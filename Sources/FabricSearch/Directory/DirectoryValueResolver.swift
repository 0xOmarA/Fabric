package import FabricCore
package import FabricStore
import Foundation

/// The signed-in user's full directory, used by the window for names, filters and suggestions.
/// External tools do their own grant-scoped reads and never get this resolver.
package struct DirectoryValueResolver: SearchValueResolver {
    /// The most directory rows one resolution or list reads before ranking.
    static let candidateLimit = 200
    /// The most rows an empty popover reads before ranking.
    static let popoverScanLimit = 5_000

    /// The readers.
    private let readers: ReaderPool
    /// The account's user.
    private let account: UserId
    /// Where directory damage is reported.
    private let damage: any SearchDamageSink

    package init(readers: ReaderPool, account: UserId, damage: any SearchDamageSink) {
        self.readers = readers
        self.account = account
        self.damage = damage
    }

    // MARK: Resolving

    /// Who `value` names (Q10).
    package func resolve(person value: PersonValue) async -> PersonResolution {
        let found: [PersonCandidate]
        do throws(StoreFailure) {
            found = try await personCandidates(of: value)
        } catch {
            await report(error)
            return .lookupFailed
        }
        switch found.count {
        case 0: return .notFound
        case 1: return .person(found[0].resolved)
        default: return .ambiguous(ranked(found, typed: "").map(\.resolved))
        }
    }

    /// What `value` names (Q11).
    package func resolve(conversation value: ConversationValue) async -> ConversationResolution {
        do throws(StoreFailure) {
            switch value {
            case .direct(let person):
                let people = try await personCandidates(of: person)
                let rooms = ranked(try await directConversations(with: people.map(\.user)), typed: "")
                guard !rooms.isEmpty else {
                    return .notFound
                }
                return people.count == 1 ? .conversations(rooms.map(\.resolved)) : .ambiguous(rooms.map(\.resolved))
            case .alias, .roomID, .name:
                return try await answer(try await conversationCandidates(of: value))
            }
        } catch {
            await report(error)
            return .lookupFailed
        }
    }

    // MARK: Suggestions

    /// Rank exact matches ahead of typo corrections. Empty popovers are alphabetical.
    package func people(beginning text: String, limit: Int) async throws(StoreFailure) -> [ResolvedPerson] {
        guard limit > 0 else {
            return []
        }
        guard let match = DirectoryMatch(text) else {
            return try await popoverPeople(limit: limit)
        }
        let rows = try await reading { snapshot throws(StoreFailure) -> [PeopleRow] in
            switch match.table {
            case .trigram: try snapshot.query(PeopleQuery.trigram, Parameters(match.peopleExpression, Int64(Self.candidateLimit)))
            case .word: try snapshot.query(PeopleQuery.word, Parameters(match.peopleExpression, Int64(Self.candidateLimit)))
            }
        }
        let exact = ranked(rows.compactMap(PersonCandidate.init), typed: text)
        guard exact.count < limit, let typo = TypoQuery(text) else {
            return exact.prefix(limit).map(\.resolved)
        }
        let listed = Set(exact.map(\.user))
        let typoRows = try await reading { snapshot throws(StoreFailure) in
            try snapshot.query(PeopleQuery.word, Parameters(typo.match.peopleExpression, Int64(Self.candidateLimit)))
        }
        let corrected = typoRows.compactMap(PersonCandidate.init).filter { !listed.contains($0.user) && typo.matches($0.names + [$0.localPart]) }
        return (exact + ranked(corrected, typed: text)).prefix(limit).map(\.resolved)
    }

    package func conversations(beginning text: String, limit: Int) async throws(StoreFailure) -> [ResolvedConversation] {
        guard limit > 0 else {
            return []
        }
        guard let match = DirectoryMatch(text) else {
            return try await popoverConversations(limit: limit)
        }
        let account = self.account
        let rows = try await reading { snapshot throws(StoreFailure) -> [ConversationCandidate] in
            let read: [RoomDirectoryRowRead] =
                switch match.table {
                case .trigram: try snapshot.query(RoomDirectoryQuery.trigram, Parameters(match.roomExpression, Int64(Self.candidateLimit)))
                case .word: try snapshot.query(RoomDirectoryQuery.word, Parameters(match.roomExpression, Int64(Self.candidateLimit)))
                }
            return try Self.candidates(read.filter { match.names($0.shownName(account: account)) }, account: account, in: snapshot)
        }
        let exact = ranked(rows, typed: text)
        guard exact.count < limit, let typo = TypoQuery(text) else {
            return exact.prefix(limit).map(\.resolved)
        }
        let listed = Set(exact.map(\.room))
        let typoRows = try await reading { snapshot throws(StoreFailure) -> [ConversationCandidate] in
            let read = try snapshot.query(RoomDirectoryQuery.word, Parameters(typo.match.roomExpression, Int64(Self.candidateLimit)))
            let named = read.filter { typo.matches($0.shownName(account: account).split(separator: "\n").map(String.init)) }
            return try Self.candidates(named, account: account, in: snapshot)
        }
        let corrected = typoRows.filter { !listed.contains($0.room) }
        return (exact + ranked(corrected, typed: text)).prefix(limit).map(\.resolved)
    }

    // MARK: People

    /// The people `value` may name, unranked.
    private func personCandidates(of value: PersonValue) async throws(StoreFailure) -> [PersonCandidate] {
        switch value {
        case .me:
            return [try await known(account) ?? PersonCandidate(user: account, names: [])]
        case .userID(let text):
            guard let user = try? UserId(text) else {
                return []
            }
            return [try await known(user) ?? PersonCandidate(user: user, names: [])]
        case .localpart(let local):
            let wanted = local.lowercased()
            let rows = try await peopleRows("{user_id} : ^" + DirectoryMatch.literal(SearchNormalizer.normalize(local)))
            return rows.compactMap(PersonCandidate.init).filter { $0.localPart.lowercased() == wanted }
        case .name(let name):
            let wanted = SearchNormalizer.normalize(name)
            guard !wanted.isEmpty else {
                return []
            }
            let rows = try await peopleRows("{display_name} : " + DirectoryMatch.literal(wanted))
            return rows.compactMap(PersonCandidate.init).filter { $0.names.contains { SearchNormalizer.normalize($0) == wanted } }
        }
    }

    /// The person of `user` as this store knows them: their people directory row, else a room member row of any room;
    /// nil when no room of this store holds them.
    private func known(_ user: UserId) async throws(StoreFailure) -> PersonCandidate? {
        let directory = try await peopleRows("{user_id} : ^" + DirectoryMatch.literal(SearchNormalizer.normalize(user.rawValue)))
            .compactMap(PersonCandidate.init).first { $0.user == user }
        if let directory {
            return directory
        }
        return try await reading { snapshot throws(StoreFailure) -> PersonCandidate? in
            guard case .interned(let nid) = try snapshot.lookup(user), let name = try snapshot.query(DirectoryResolverSQL.knownName, nid).first else {
                return nil
            }
            return PersonCandidate(user: user, names: name.isEmpty ? [] : [name])
        }
    }

    /// The people directory rows of `expression`, at most `candidateLimit`.
    private func peopleRows(_ expression: String) async throws(StoreFailure) -> [PeopleRow] {
        try await reading { snapshot throws(StoreFailure) in
            try snapshot.query(PeopleQuery.word, Parameters(expression, Int64(Self.candidateLimit)))
        }
    }

    private func popoverPeople(limit: Int) async throws(StoreFailure) -> [ResolvedPerson] {
        let rows = try await reading { snapshot throws(StoreFailure) in
            try snapshot.query(DirectoryResolverSQL.alphabeticalPeople, Int64(limit))
        }
        var seen = Set<UserId>()
        return rows.compactMap(PersonCandidate.init).filter { seen.insert($0.user).inserted }.map(\.resolved)
    }

    // MARK: Conversations

    private func conversationCandidates(of value: ConversationValue) async throws(StoreFailure) -> [ConversationCandidate] {
        let account = self.account
        switch value {
        case .alias(let alias):
            let wanted = alias.lowercased()
            let local = RoomDirectoryRowRead.localPart(of: Substring(wanted))
            let full = wanted.contains(":")
            return try await reading { snapshot throws(StoreFailure) in
                let rows = try snapshot.query(
                    RoomDirectoryQuery.word, Parameters("{alias} : " + DirectoryMatch.literal(SearchNormalizer.normalize(local)), Int64(Self.candidateLimit)))
                let named = rows.filter { row in
                    row.aliases.lowercased().split(separator: " ").contains { full ? $0 == wanted : RoomDirectoryRowRead.localPart(of: $0) == local }
                }
                return try Self.candidates(named, account: account, in: snapshot)
            }
        case .roomID(let text):
            guard let room = try? RoomId(text) else {
                return []
            }
            return try await reading { snapshot throws(StoreFailure) in
                guard case .interned(let nid) = try snapshot.lookup(room), let code = try snapshot.query(DirectorySQL.ownMembership, nid).first,
                    OwnMembership(rawValue: code) != nil
                else {
                    return []
                }
                let row = try snapshot.query(DirectoryResolverSQL.roomEntry, nid).first
                return [ConversationCandidate(room: room, nid: nid, title: row.map { Self.title(of: $0, account: account) } ?? room.rawValue)]
            }
        case .name(let name):
            let wanted = SearchNormalizer.normalize(name)
            guard !wanted.isEmpty else {
                return []
            }
            return try await reading { snapshot throws(StoreFailure) in
                let rows = try snapshot.query(
                    RoomDirectoryQuery.word, Parameters("{name alias} : " + DirectoryMatch.literal(wanted), Int64(Self.candidateLimit)))
                let named = rows.filter { row in
                    SearchNormalizer.normalize(row.name) == wanted
                        || row.aliases.split(separator: " ").contains { SearchNormalizer.normalize(RoomDirectoryRowRead.localPart(of: $0)) == wanted }
                }
                return try Self.candidates(named, account: account, in: snapshot)
            }
        case .direct:
            return []
        }
    }

    /// The direct conversations with any of `users`.
    private func directConversations(with users: [UserId]) async throws(StoreFailure) -> [ConversationCandidate] {
        let account = self.account
        return try await reading { snapshot throws(StoreFailure) in
            var rooms: [ConversationCandidate] = []
            var seen = Set<RoomNid>()
            for user in users {
                guard case .interned(let nid) = try snapshot.lookup(user) else {
                    continue
                }
                for room in try snapshot.query(DirectoryResolverSQL.directRooms, nid) where seen.insert(room).inserted {
                    rooms += try Self.candidate(of: room, account: account, in: snapshot).map { [$0] } ?? []
                }
            }
            return rooms
        }
    }

    /// Several names are ambiguous. A single space resolves to its member conversations.
    private func answer(_ found: [ConversationCandidate]) async throws(StoreFailure) -> ConversationResolution {
        guard !found.isEmpty else {
            return .notFound
        }
        guard found.count == 1 else {
            return .ambiguous(ranked(found, typed: "").map(\.resolved))
        }
        let only = found[0]
        let account = self.account
        let children = try await reading { snapshot throws(StoreFailure) -> [ConversationCandidate]? in
            guard try snapshot.query(DirectoryResolverSQL.roomKind, only.nid).first == RoomKind.space.rawValue else {
                return nil
            }
            var rooms: [ConversationCandidate] = []
            for nid in try snapshot.query(DirectoryResolverSQL.spaceConversations, only.nid) {
                if let room = try Self.candidate(of: nid, account: account, in: snapshot) {
                    rooms.append(room)
                }
            }
            return rooms
        }
        guard let children else {
            return .conversations([only.resolved])
        }
        let shown = ranked(children, typed: "")
        return shown.isEmpty ? .notFound : .conversations(shown.map(\.resolved))
    }

    private func popoverConversations(limit: Int) async throws(StoreFailure) -> [ResolvedConversation] {
        let account = self.account
        let all = try await reading { snapshot throws(StoreFailure) in
            try Self.candidates(try snapshot.query(DirectoryResolverSQL.allRooms, Int64(Self.popoverScanLimit)), account: account, in: snapshot)
        }
        // The directory is keyed by room number. Each room occurs once.
        return all.sorted(by: ConversationCandidate.alphabetical).prefix(limit).map(\.resolved)
    }

    private static func candidates(
        _ rows: [RoomDirectoryRowRead], account: UserId, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> [ConversationCandidate] {
        var result: [ConversationCandidate] = []
        for row in rows {
            if case .interned(let room) = try snapshot.identifier(of: row.room) {
                result.append(ConversationCandidate(room: room, nid: row.room, title: title(of: row, account: account), names: row.shownName(account: account)))
            }
        }
        return result
    }

    /// The candidate of room `nid` from its directory row; nil when the directory holds no row for it.
    private static func candidate(of nid: RoomNid, account: UserId, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ConversationCandidate?
    {
        guard let row = try snapshot.query(DirectoryResolverSQL.roomEntry, nid).first else {
            return nil
        }
        return try candidates([row], account: account, in: snapshot).first
    }

    /// The name to show for a directory row: its name; else its first address; else its members' names, the
    /// account's own left out, joined with commas (as a list of people reads); else nothing.
    static func title(of row: RoomDirectoryRowRead, account: UserId) -> String {
        if !row.name.isEmpty {
            return row.name
        }
        if let alias = row.aliases.split(separator: " ").first {
            return String(alias)
        }
        let members = row.members.split(separator: "\n").compactMap { line -> String? in
            let words = line.split(separator: " ")
            guard let id = words.last, id.hasPrefix("@") else {
                return String(line)
            }
            if id == account.rawValue {
                return nil
            }
            return words.count > 1 ? words.dropLast().joined(separator: " ") : String(id)
        }
        return members.joined(separator: ", ")
    }

    // MARK: Order

    private func ranked(_ people: [PersonCandidate], typed: String) -> [PersonCandidate] {
        let prefix = SearchNormalizer.normalize(typed)
        return people.map { person in
            (person, DirectoryOrder(begins: person.names.isEmpty ? person.localPart : person.names[0], also: [person.localPart] + person.names, typed: prefix,
                name: person.shown, id: person.user.rawValue))
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    private func ranked(_ conversations: [ConversationCandidate], typed: String) -> [ConversationCandidate] {
        let prefix = SearchNormalizer.normalize(typed)
        return conversations.map { room in
            (room, DirectoryOrder(begins: room.title, also: room.names.split(separator: "\n").map(String.init), typed: prefix,
                name: room.title, id: room.room.rawValue))
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    // MARK: Reading

    /// Runs `body` on a reader snapshot.
    private func reading<Value: Sendable>(_ body: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws(StoreFailure)
        -> Value
    {
        try await readers.read { snapshot throws(StoreFailure) in try body(snapshot) }.value
    }

    /// Reports directory damage to the sink.
    private func report(_ failure: StoreFailure) async {
        if case .corruptProjection(SearchIndex.name) = failure {
            await damage.damaged(.directories)
        }
    }
}

/// Directory entries with a matching prefix come first. The ID breaks ties between equal names.
private struct DirectoryOrder: Comparable {
    /// 0 when a name begins with what was typed (or nothing was typed), 1 when only a later word does.
    let tier: Int
    /// The folded name, alphabetical.
    let name: String
    /// The ID, so the order is total.
    let id: String

    /// The key of an item whose shown name is `begins` and whose other names are `also`, for the folded `typed`.
    init(begins: String, also: [String], typed: String, name: String, id: String) {
        let names = [begins] + also
        tier = typed.isEmpty || names.contains { SearchNormalizer.normalize($0).hasPrefix(typed) } ? 0 : 1
        self.name = SearchNormalizer.normalize(name)
        self.id = id
    }

    static func < (lhs: DirectoryOrder, rhs: DirectoryOrder) -> Bool {
        (lhs.tier, lhs.name, lhs.id) < (rhs.tier, rhs.name, rhs.id)
    }
}

/// A person a resolution or a list may answer.
struct PersonCandidate: Sendable {
    /// The user.
    let user: UserId
    /// Their display names, the first one shown.
    let names: [String]

    /// A candidate of a people directory row; nil when its user ID does not parse.
    init?(_ row: PeopleRow) {
        guard let user = try? UserId(row.userId) else {
            return nil
        }
        self.init(user: user, names: row.names.split(separator: "\n").map(String.init))
    }

    /// A candidate.
    init(user: UserId, names: [String]) {
        self.user = user
        self.names = names
    }

    /// The user ID's local part.
    var localPart: String {
        RoomDirectoryRowRead.localPart(of: Substring(user.rawValue))
    }

    /// The name to show: the first display name, else the local part.
    var shown: String {
        names.first ?? localPart
    }

    /// The resolved person.
    var resolved: ResolvedPerson {
        ResolvedPerson(userID: user, displayName: shown)
    }
}

/// A conversation a resolution or a list may answer.
struct ConversationCandidate: Sendable {
    /// The room.
    let room: RoomId
    /// Its number in this store.
    let nid: RoomNid
    /// The name to show.
    let title: String
    /// Every name it is matched by, one per line (`RoomDirectoryRowRead.shownName`).
    let names: String

    /// A candidate.
    init(room: RoomId, nid: RoomNid, title: String, names: String = "") {
        self.room = room
        self.nid = nid
        self.title = title
        self.names = names.isEmpty ? title : names
    }

    /// The resolved conversation.
    var resolved: ResolvedConversation {
        ResolvedConversation(roomID: room, name: title)
    }

    /// Alphabetical by folded title, then room ID.
    static func alphabetical(_ lhs: ConversationCandidate, _ rhs: ConversationCandidate) -> Bool {
        (SearchNormalizer.normalize(lhs.title), lhs.room.rawValue) < (SearchNormalizer.normalize(rhs.title), rhs.room.rawValue)
    }
}

/// The second pass of a name list (spec T7): the typed words, each to begin a word of a name exactly or but for one
/// typing mistake from its fourth letter on (`NameTypos`), and the one bounded statement that finds the candidates, on
/// the first three letters of every word of four or more. `nil` when no typed word is long enough, when one is a phrase,
/// joins words (`snake_case`, `pr-1234`) or holds a script written without spaces, or when nothing is left to match on:
/// such a query is matched exactly only.
struct TypoQuery {
    /// The typed words, normalised.
    let terms: [String]
    /// The candidates' statement, on the words' first three letters.
    let match: DirectoryMatch

    /// The pass for `text`.
    init?(_ text: String) {
        let parsed = QueryParser.terms(of: text)
        guard !parsed.isEmpty,
            parsed.allSatisfy({ term in
                term.form == .word && term.matching != .sequence
                    && SearchTokenizer.wordRuns(of: Array(term.normalized.unicodeScalars)).map { String(String.UnicodeScalarView($0)) } == [term.normalized]
            }),
            parsed.contains(where: { $0.normalized.unicodeScalars.count > NameTypos.exactLetters })
        else {
            return nil
        }
        let heads = parsed.map { String(String.UnicodeScalarView($0.normalized.unicodeScalars.prefix(NameTypos.exactLetters))) }
        guard let match = DirectoryMatch(heads.joined(separator: " ")), match.table == .word else {
            return nil
        }
        terms = parsed.map(\.normalized)
        self.match = match
    }

    /// Whether every typed word begins a word of `names` exactly or within one typing mistake.
    func matches(_ names: [String]) -> Bool {
        let words = names.flatMap { name in
            SearchTokenizer.wordRuns(of: Array(SearchNormalizer.normalize(name).unicodeScalars)).map { String(String.UnicodeScalarView($0)) }
        }
        return terms.allSatisfy { term in words.contains { $0.hasPrefix(term) || NameTypos.begins($0, within: term) } }
    }
}
