import FabricCore
import FabricStore

@testable import FabricSearch
@testable import FabricSearchEngine

/// A plain search file, the reader over it, and the people and conversations the reader's tests use.
struct ReaderFixture {
    /// The instant ages are counted from: 2027-01-15.
    static let now: Int64 = 1_800_000_000_000
    /// A day in milliseconds.
    static let day: Int64 = 86_400_000
    /// An hour in milliseconds.
    static let hour: Int64 = 3_600_000

    /// This person.
    static let me = TestIDs.user("@me:fabric.test")
    /// Someone this person writes to.
    static let ann = TestIDs.user("@ann:fabric.test")
    /// Someone this person has never exchanged a message with.
    static let bob = TestIDs.user("@bob:fabric.test")
    /// A third person.
    static let cat = TestIDs.user("@cat:fabric.test")
    /// A conversation this person uses daily.
    static let daily = TestIDs.room("daily")
    /// A conversation this person never opens.
    static let quiet = TestIDs.room("quiet")
    /// Another conversation.
    static let other = TestIDs.room("other")

    /// The file.
    let file: PlainSearchFile
    /// The builder, with the stand-in analyser.
    let builder: EngineQueryBuilder

    /// The analyser of documents, terms and word ranges.
    let analyzer: any SearchAnalyzing & SearchWordRanges

    /// A fresh fixture, its text cut by `analyzer` (the stand-in unless a test needs the real one).
    init(with: FixedWith = FixedWith(), analyzer: any SearchAnalyzing & SearchWordRanges = StandInAnalyzer()) throws {
        self.analyzer = analyzer
        file = try PlainSearchFile(analyzer: analyzer)
        builder = EngineQueryBuilder(analyzer: analyzer, with: with)
    }

    /// No use at all: neither conversation nor person counts for more.
    static let noUse = UseFacts(me: me, usedConversations: [], people: [])
    /// `daily` used, `ann` known.
    static let someUse = UseFacts(me: me, usedConversations: [daily], people: [ann])

    /// R10's order of scored matches by brute force: a whole-word match first, then the higher score, then the newer
    /// millisecond, then the lower tie of the same millisecond (R9).
    static func ranksBefore(
        _ lhs: (score: Double, whole: Bool, key: SearchDocKey), _ rhs: (score: Double, whole: Bool, key: SearchDocKey)
    ) -> Bool {
        if lhs.whole != rhs.whole {
            return lhs.whole
        }
        if lhs.score != rhs.score {
            return lhs.score > rhs.score
        }
        return lhs.key.milliseconds != rhs.key.milliseconds ? lhs.key.milliseconds > rhs.key.milliseconds : lhs.key < rhs.key
    }

    /// Newest's listing of `keys`: the newer millisecond first, a millisecond's messages in tie order.
    static func newestListing(_ keys: [SearchDocKey]) -> [SearchDocKey] {
        keys.sorted { $0.milliseconds != $1.milliseconds ? $0.milliseconds > $1.milliseconds : $0 < $1 }
    }

    /// The instant `days` before `now`.
    static func ago(days: Double) -> Int64 {
        now - Int64(days * Double(day))
    }

    /// Adds a message `days` old in `room` from `sender`.
    @discardableResult
    func add(
        _ text: String, daysAgo days: Double, room: RoomId = quiet, sender: UserId = bob, kinds: [SearchMessageKind] = [],
        thread: EventId? = nil
    ) throws -> SearchDocKey {
        try file.add(text, at: Self.ago(days: days), room: room, sender: sender, kinds: kinds, thread: thread)
    }

    /// The engine query of `query`.
    func engine(_ query: StructuredQuery, sort: SearchSort = .relevance, scope: SearchScope = .account) throws -> EngineQuery {
        try builder.query(query, sort: sort, scope: scope)
    }

    /// One page.
    func page(
        _ query: StructuredQuery, sort: SearchSort = .relevance, scope: SearchScope = .account, cursor: EngineCursor? = nil,
        pageSize: Int = 30, use: UseFacts = noUse, now: Int64 = now, authority: any SearchAuthority = StoreAgrees(),
        rankingLimit: Int = SearchFileReader.standardRankingLimit,
        cancelled: @escaping @Sendable () -> Bool = { false }
    ) throws -> RankedPage {
        let reader = BoundReader(store: file, authority: AnyAuthority(base: authority), clock: StillClock(now: now), words: analyzer, rankingLimit: rankingLimit, cancelled: cancelled)
        return try reader.page(EngineRequest(query: try engine(query, sort: sort, scope: scope), cursor: cursor, pageSize: pageSize), use: use)
    }

    /// Every page of `query`, following `next` (at most `limit` pages); `between` runs before each later page.
    func allPages(
        _ query: StructuredQuery, sort: SearchSort = .relevance, pageSize: Int, use: UseFacts = noUse, limit: Int = 200,
        between: (Int) throws -> Void = { _ in }
    ) throws -> [RankedPage] {
        var pages = [try page(query, sort: sort, pageSize: pageSize, use: use)]
        while let next = pages.last?.next, pages.count < limit {
            try between(pages.count)
            pages.append(try page(query, sort: sort, cursor: next, pageSize: pageSize, use: use))
        }
        return pages
    }
}

/// Short spellings of structured queries.
enum Q {
    /// Every word a term requirement.
    static func words(_ words: String...) -> StructuredQuery {
        StructuredQuery(requirements: words.map { require(.term($0, beginning: false)) })
    }

    /// One requirement of one condition.
    static func require(_ test: QueryTest, excluded: Bool = false) -> QueryRequirement {
        QueryRequirement(anyOf: [QueryCondition(excluded: excluded, test: test)])
    }

    /// A query of these requirements.
    static func all(_ requirements: QueryRequirement...) -> StructuredQuery {
        StructuredQuery(requirements: requirements)
    }

    /// One requirement met by any of `tests`.
    static func any(_ tests: QueryTest...) -> QueryRequirement {
        QueryRequirement(anyOf: tests.map { QueryCondition(excluded: false, test: $0) })
    }
}

extension RankedPage {
    /// The texts of the hits, in order.
    var texts: [String] { hits.map { $0.record.text.revealForDisplay() } }
    /// The keys of the hits, in order.
    var keys: [SearchDocKey] { hits.map(\.record.key) }
}

/// An account store that agrees with every hit.
struct StoreAgrees: SearchAuthority {
    func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer {
        AuthorityAnswer(standings: records.map { _ in .current }, reads: Int64(records.count))
    }
}

/// An account store that refuses the events it is told to, answers others with the standing it is given (current
/// by default), and records what it was asked.
final class StoreRefuses: SearchAuthority {
    /// The events refused, with why.
    let refusals: [EventId: WithheldReason]
    /// The standings of events shown other than current.
    let shown: [EventId: MessageHitStanding]
    /// Every event asked about, in order.
    private(set) var asked: [EventId] = []

    /// A store refusing `refusals` and answering `shown`.
    init(_ refusals: [EventId: WithheldReason], shown: [EventId: MessageHitStanding] = [:]) {
        self.refusals = refusals
        self.shown = shown
    }

    func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer {
        asked += records.map(\.event)
        let standings = records.map { record -> HitStanding in
            if let reason = refusals[record.event] {
                return .withheld(reason)
            }
            return shown[record.event].map(HitStanding.shown) ?? .current
        }
        return AuthorityAnswer(standings: standings, reads: Int64(records.count))
    }
}

/// Any authority behind one concrete type.
struct AnyAuthority: SearchAuthority {
    /// The authority asked.
    let base: any SearchAuthority

    func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer {
        try base.standing(of: records)
    }
}
