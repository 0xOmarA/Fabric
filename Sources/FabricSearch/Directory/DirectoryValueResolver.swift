package import FabricCore
package import FabricStore
package import Foundation

/// The conversations a caller may see (agent access: a connected program sees only the conversations its access
/// names). A conversation outside them is never resolved, offered or listed as a candidate: to the caller it does
/// not exist.
package enum ConversationVisibility: Sendable, Equatable {
    /// Every conversation of the account (the window).
    case everyConversation
    /// Only these.
    case only(Set<RoomId>)

    /// Whether `room` may be shown.
    package func allows(_ room: RoomId) -> Bool {
        switch self {
        case .everyConversation: true
        case .only(let rooms): rooms.contains(room)
        }
    }
}

/// `SearchValueResolver` over the account's room and people directories (spec Q10, Q11; DC 14.6), and the two lists
/// the search window offers from them: the people after `from:`, `with:` and `mentions:` and the conversations after
/// `in:` in the suggestions panel, and the values of the results page's From and In popovers, ordered as spec R12 says.
///
/// People (Q10): `me` is the account; a well-formed user ID always that user, named as this store knows them from any
/// room, left ones included, else by local part; `@local` every person of the people directory whose user ID has that local part, on any server; a
/// display name every person of the people directory (members of joined conversations) with that name, folded as the
/// index folds text. One is `.person`, several `.ambiguous`, none `.notFound`.
///
/// Conversations (Q11): `#name:server` the conversation with that address, `#name` every conversation with an
/// address of that local part on any server; a room ID that room when the account is in it, was invited to, knocked
/// or left it; `@person` every direct conversation with the person the value names; a name every conversation of that
/// name or whose address has that local part; a space's name, when it is the one match, every joined conversation of
/// the space and its subspaces. Only conversations `visibility` allows are ever answered or offered.
///
/// Several answers come as candidates in R12's order: a name beginning with what was typed before one whose later word
/// does, then by use (`SearchUseHistory`, `SearchFrecency` at `now`), then alphabetical; the query language's echo
/// gives each unresolved clause its stable reason (`not_found`, `ambiguous`, `unreadable`).
///
/// A directory that cannot be read answers `.lookupFailed`, never `.notFound` (the echo for programs says
/// `lookup_failed`): nothing is known about the value, so nothing may say it names no one. Directory damage is
/// reported to `damage` first, as `DirectorySearch` reports it.
///
/// People follow the caller's visibility as `search_people` follows a grant (agent access 4.10, 15.7): by display name, by
/// local part and in the lists only people joined or invited in a conversation the caller may see; a well-formed user
/// ID always resolves (it was typed, so it reveals nothing), with the person's display name only when they are seen in
/// such a conversation and their local part otherwise, so an ID known only from hidden conversations reads exactly
/// like an unknown one; `@person` as a conversation answers only the direct conversations the caller may see.
///
/// ```swift
/// let resolver = DirectoryValueResolver(readers: readers, account: me, damage: sink, use: NoSearchUse(),
///     visibility: .everyConversation, now: { clock.now })
/// let resolved = await query.resolved(by: resolver)
/// let offered = try await resolver.people(beginning: "av", limit: 8)
/// ```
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
    /// How much each item is used.
    private let use: any SearchUseHistory
    /// The conversations the caller may see.
    private let visibility: ConversationVisibility
    /// The time use is weighed at.
    private let now: @Sendable () -> Date

    /// A resolver for `account` over `readers`.
    package init(
        readers: ReaderPool, account: UserId, damage: any SearchDamageSink, use: any SearchUseHistory, visibility: ConversationVisibility,
        now: @escaping @Sendable () -> Date
    ) {
        self.readers = readers
        self.account = account
        self.damage = damage
        self.use = use
        self.visibility = visibility
        self.now = now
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
        default: return .ambiguous(await ranked(found, typed: "").map(\.resolved))
        }
    }

    /// What `value` names (Q11).
    package func resolve(conversation value: ConversationValue) async -> ConversationResolution {
        do throws(StoreFailure) {
            switch value {
            case .direct(let person):
                let people = try await personCandidates(of: person)
                let rooms = await ranked(try await directConversations(with: people.map(\.user)).filter { visibility.allows($0.room) }, typed: "")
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

    // MARK: Lists (R12)

    /// The people the panel offers after a person modifier, and the From popover, for `text` typed after it: every
    /// person whose display name or user ID's local part has a word beginning with each typed word (DC 14.6), in R12's
    /// order, then those a word of whose names begins with a typed word but for one typing mistake from its fourth
    /// letter on (spec T7, `TypoQuery`), in R12's order too, at most `limit`. With nothing typed: the most used people,
    /// then the rest alphabetically.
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
        let visible = try await visiblePeople(rows.compactMap(PersonCandidate.init))
        let exact = await ranked(visible, typed: text)
        guard exact.count < limit, let typo = TypoQuery(text) else {
            return Array(exact.prefix(limit).map(\.resolved))
        }
        let listed = Set(exact.map(\.user))
        let typoRows = try await reading { snapshot throws(StoreFailure) in
            try snapshot.query(PeopleQuery.word, Parameters(typo.match.peopleExpression, Int64(Self.candidateLimit)))
        }
        let corrected = typoRows.compactMap(PersonCandidate.init).filter { !listed.contains($0.user) && typo.matches($0.names + [$0.localPart]) }
        let shown = await ranked(try await visiblePeople(corrected), typed: text)
        return Array((exact + shown).prefix(limit).map(\.resolved))
    }

    /// The conversations the panel offers after `in:`, and the In popover, for `text` typed after it: every
    /// conversation the caller may see whose shown name has a word beginning with each typed word (DC 14.6), spaces
    /// included, in R12's order, then those whose names begin so but for one typing mistake from the fourth letter on
    /// (spec T7, `TypoQuery`), at most `limit`. With nothing typed: the most used conversations, then the rest
    /// alphabetically.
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
        let exact = await ranked(rows.filter { visibility.allows($0.room) }, typed: text)
        guard exact.count < limit, let typo = TypoQuery(text) else {
            return Array(exact.prefix(limit).map(\.resolved))
        }
        let listed = Set(exact.map(\.room))
        let typoRows = try await reading { snapshot throws(StoreFailure) -> [ConversationCandidate] in
            let read = try snapshot.query(RoomDirectoryQuery.word, Parameters(typo.match.roomExpression, Int64(Self.candidateLimit)))
            let named = read.filter { typo.matches($0.shownName(account: account).split(separator: "\n").map(String.init)) }
            return try Self.candidates(named, account: account, in: snapshot)
        }
        let corrected = typoRows.filter { !listed.contains($0.room) && visibility.allows($0.room) }
        return Array((exact + (await ranked(corrected, typed: text))).prefix(limit).map(\.resolved))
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
            guard let person = try await known(user), try await !visiblePeople([person]).isEmpty else {
                return [PersonCandidate(user: user, names: [])]
            }
            return [person]
        case .localpart(let local):
            let wanted = local.lowercased()
            let rows = try await peopleRows("{user_id} : ^" + DirectoryMatch.literal(SearchNormalizer.normalize(local)))
            return try await visiblePeople(rows.compactMap(PersonCandidate.init).filter { $0.localPart.lowercased() == wanted })
        case .name(let name):
            let wanted = SearchNormalizer.normalize(name)
            guard !wanted.isEmpty else {
                return []
            }
            let rows = try await peopleRows("{display_name} : " + DirectoryMatch.literal(wanted))
            return try await visiblePeople(rows.compactMap(PersonCandidate.init).filter { $0.names.contains { SearchNormalizer.normalize($0) == wanted } })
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

    /// The empty From popover: the most used people this store knows, then the people directory alphabetically.
    private func popoverPeople(limit: Int) async throws(StoreFailure) -> [ResolvedPerson] {
        var listed: [ResolvedPerson] = []
        var seen = Set<UserId>()
        for user in await use.mostUsedPeople(limit: limit, now: now()) where listed.count < limit {
            if let person = try await known(user), try await !visiblePeople([person]).isEmpty, seen.insert(user).inserted {
                listed.append(person.resolved)
            }
        }
        let wanted: Int64 =
            switch visibility {
            case .everyConversation: Int64(limit + seen.count)
            case .only: Int64(Self.popoverScanLimit)
            }
        let rows = try await reading { snapshot throws(StoreFailure) in
            try snapshot.query(DirectoryResolverSQL.alphabeticalPeople, wanted)
        }
        for person in try await visiblePeople(rows.compactMap(PersonCandidate.init)) where listed.count < limit && seen.insert(person.user).inserted {
            listed.append(person.resolved)
        }
        return listed
    }

    /// Those of `people` the caller may know of: everyone for `.everyConversation`; for a limited visibility only
    /// those joined or invited in a conversation it may see (agent access 4.10: who shares a conversation with the
    /// user is derived from the conversations, so a person seen only in hidden ones is not offered, by name, by local
    /// part or in a list), in the order given.
    private func visiblePeople(_ people: [PersonCandidate]) async throws(StoreFailure) -> [PersonCandidate] {
        guard case .only(let rooms) = visibility, !people.isEmpty else {
            return people
        }
        let users = people.map(\.user)
        let shown = try await reading { snapshot throws(StoreFailure) -> Set<UserId> in
            var shown = Set<UserId>()
            for user in users {
                guard case .interned(let nid) = try snapshot.lookup(user) else {
                    continue
                }
                for room in try snapshot.query(DirectoryResolverSQL.memberRooms, nid) {
                    if case .interned(let id) = try snapshot.identifier(of: room), rooms.contains(id) {
                        shown.insert(user)
                        break
                    }
                }
            }
            return shown
        }
        return people.filter { shown.contains($0.user) }
    }

    // MARK: Conversations

    /// The conversations `value` (an address, a room ID or a name) may name, unranked, visibility not applied.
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

    /// The answer for `found`: the visible ones only; several are ambiguous; one space is its visible conversations.
    private func answer(_ found: [ConversationCandidate]) async throws(StoreFailure) -> ConversationResolution {
        let visible = found.filter { visibility.allows($0.room) }
        guard !visible.isEmpty else {
            return .notFound
        }
        guard visible.count == 1 else {
            return .ambiguous(await ranked(visible, typed: "").map(\.resolved))
        }
        let only = visible[0]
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
        let shown = await ranked(children.filter { visibility.allows($0.room) }, typed: "")
        return shown.isEmpty ? .notFound : .conversations(shown.map(\.resolved))
    }

    /// The empty In popover: the most used visible conversations, then every other alphabetically.
    private func popoverConversations(limit: Int) async throws(StoreFailure) -> [ResolvedConversation] {
        let account = self.account
        let all = try await reading { snapshot throws(StoreFailure) in
            try Self.candidates(try snapshot.query(DirectoryResolverSQL.allRooms, Int64(Self.popoverScanLimit)), account: account, in: snapshot)
        }.filter { visibility.allows($0.room) }
        let byRoom = Dictionary(all.map { ($0.room, $0) }, uniquingKeysWith: { first, _ in first })
        var listed: [ResolvedConversation] = []
        var seen = Set<RoomId>()
        for room in await use.mostUsedConversations(limit: limit, now: now()) where listed.count < limit {
            if let candidate = byRoom[room], seen.insert(room).inserted {
                listed.append(candidate.resolved)
            }
        }
        for candidate in all.sorted(by: ConversationCandidate.alphabetical) where listed.count < limit && seen.insert(candidate.room).inserted {
            listed.append(candidate.resolved)
        }
        return listed
    }

    /// The candidates of directory `rows`, their rooms read back from their numbers.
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

    // MARK: Order (R12)

    /// `people` in R12's order for `typed`.
    private func ranked(_ people: [PersonCandidate], typed: String) async -> [PersonCandidate] {
        let openings = await use.openings(ofPeople: people.map(\.user))
        let at = now()
        let prefix = SearchNormalizer.normalize(typed)
        return people.map { person in
            (person, R12Key(begins: person.names.isEmpty ? person.localPart : person.names[0], also: [person.localPart] + person.names, typed: prefix,
                use: SearchFrecency.score(of: openings[person.user] ?? [], now: at), name: person.shown, id: person.user.rawValue))
        }.sorted { $0.1 < $1.1 }.map(\.0)
    }

    /// `conversations` in R12's order for `typed`.
    private func ranked(_ conversations: [ConversationCandidate], typed: String) async -> [ConversationCandidate] {
        let openings = await use.openings(ofConversations: conversations.map(\.room))
        let at = now()
        let prefix = SearchNormalizer.normalize(typed)
        return conversations.map { room in
            (room, R12Key(begins: room.title, also: room.names.split(separator: "\n").map(String.init), typed: prefix,
                use: SearchFrecency.score(of: openings[room.room] ?? [], now: at), name: room.title, id: room.room.rawValue))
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

/// R12's order of one item: a name that begins with what was typed first, then by use, then alphabetical.
struct R12Key: Comparable {
    /// 0 when a name begins with what was typed (or nothing was typed), 1 when only a later word does.
    let tier: Int
    /// The frecency score, higher first.
    let use: Int
    /// The folded name, alphabetical.
    let name: String
    /// The ID, so the order is total.
    let id: String

    /// The key of an item whose shown name is `begins` and whose other names are `also`, for the folded `typed`.
    init(begins: String, also: [String], typed: String, use: Int, name: String, id: String) {
        let names = [begins] + also
        tier = typed.isEmpty || names.contains { SearchNormalizer.normalize($0).hasPrefix(typed) } ? 0 : 1
        self.use = use
        self.name = SearchNormalizer.normalize(name)
        self.id = id
    }

    /// Tier, then more use, then name, then ID.
    static func < (lhs: R12Key, rhs: R12Key) -> Bool {
        (lhs.tier, -lhs.use, lhs.name, lhs.id) < (rhs.tier, -rhs.use, rhs.name, rhs.id)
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
