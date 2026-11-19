package import FabricCore
package import FabricStore

/// One request for matching rows in a key range, in key order, at most `limit` rows. A mentions plan can use an
/// account predicate alone, or intersect it with a MATCH expression.
package struct MatchProbe: Sendable {
    /// The plan whose expression is matched and whose phrases the instances number.
    package let plan: MatchPlan
    /// The smallest key read.
    package let lowest: SearchDocKey
    /// The largest key read.
    package let highest: SearchDocKey
    /// Newest first when true, oldest first otherwise.
    package let newestFirst: Bool
    /// At most this many rows.
    package let limit: Int

    /// The account's mention evidence, for a plan that asks for it.
    let mentions: (any SearchMentionMatching)?

    /// A probe from its parts.
    package init(
        plan: MatchPlan, lowest: SearchDocKey, highest: SearchDocKey, newestFirst: Bool, limit: Int, mentions: (any SearchMentionMatching)? = nil
    ) {
        self.plan = plan
        self.lowest = lowest
        self.highest = highest
        self.newestFirst = newestFirst
        self.limit = limit
        self.mentions = mentions
    }
}

/// The counted work of a snapshot of the search file so far (docs/architecture/20-data-core.md section 17): two
/// readings subtract to a page's work.
package struct SearchFileWork: Sendable, Hashable {
    /// Virtual-machine steps of the snapshot's statements.
    package let statementSteps: Int64
    /// Pager page requests on the search file, FTS5's own reads included.
    package let pageRequests: Int64

    /// Work from its parts.
    package init(statementSteps: Int64, pageRequests: Int64) {
        self.statementSteps = statementSteps
        self.pageRequests = pageRequests
    }
}

/// What the reader needs from one snapshot of the search file (search engine options 4.5). The search file's own
/// implementation runs `search_text MATCH` with the FTS5 bridge's instance function and joins `search_record`; a
/// plain file stands in for it in tests until the bridge and the sealed-page layer land.
package protocol SearchMatchStore: ~Copyable {
    /// The matching rows of `probe.plan.expression` within the probe's keys, in key order, each with the
    /// instances of the plan's phrases (`xInst`: phrase number and word position of its first token, in the
    /// phrase's column; none for phrases of an exclusion), and apart the matching keys that have no record.
    func matches(_ probe: MatchProbe) throws(StoreFailure) -> MatchBatch
    /// How many matching rows of `probe.plan.expression` within the probe's keys each conversation and sender pair
    /// holds (the probe's order and limit do not apply).
    func facets(_ probe: MatchProbe) throws(StoreFailure) -> [FacetCount]
    /// How many rows of `probe.plan.expression` within the probe's keys match, counting at most `probe.limit`.
    func count(_ probe: MatchProbe) throws(StoreFailure) -> Int
    /// The roots of the threads `sender` wrote in, as the search file holds them: the root of each of their replies,
    /// and each message of theirs that has replies (`with:`).
    func threadRoots(writtenBy sender: UserId) throws(StoreFailure) -> Set<EventId>
    /// The records of `keys`, in any order; a key with no record is left out.
    func records(_ keys: [SearchDocKey]) throws(StoreFailure) -> [SearchRecord]
    /// The work done on this snapshot so far.
    var work: SearchFileWork { get }
}

/// What one probe read: the rows with their records' facts, and the matching keys whose record is missing (postings
/// and records of different times, review of the sealed file layer, finding 6).
package struct MatchBatch: Sendable, Hashable {
    /// The rows, in the probe's order.
    package let rows: [MatchedRow]
    /// Matching keys with no record.
    package let orphans: [SearchDocKey]

    /// A batch from its parts.
    package init(rows: [MatchedRow], orphans: [SearchDocKey]) {
        self.rows = rows
        self.orphans = orphans
    }

    /// Matching keys read, with or without a record.
    package var examined: Int { rows.count + orphans.count }

    /// The last key read in the probe's order.
    package func lastKey(newestFirst: Bool) -> SearchDocKey? {
        let keys = rows.map(\.key) + orphans
        return newestFirst ? keys.min() : keys.max()
    }
}

/// How many matches one conversation and sender pair holds.
package struct FacetCount: Sendable, Hashable {
    /// The conversation.
    package let room: RoomId
    /// The sender.
    package let sender: UserId
    /// The matches.
    package let count: Int

    /// A count from its parts.
    package init(room: RoomId, sender: UserId, count: Int) {
        self.room = room
        self.sender = sender
        self.count = count
    }
}
