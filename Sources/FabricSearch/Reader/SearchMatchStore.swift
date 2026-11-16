package import FabricStore

/// One request for matching rows: a MATCH expression over key range `keys`, in key order, at most `limit` rows.
package struct MatchProbe: Sendable, Hashable {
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

    /// A probe from its parts.
    package init(plan: MatchPlan, lowest: SearchDocKey, highest: SearchDocKey, newestFirst: Bool, limit: Int) {
        self.plan = plan
        self.lowest = lowest
        self.highest = highest
        self.newestFirst = newestFirst
        self.limit = limit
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
package protocol SearchMatchStore {
    /// The matching rows of `probe.plan.expression` within the probe's keys, in key order, each with the
    /// instances of the plan's phrases (`xInst`: phrase number and word position of its first token, in the
    /// phrase's column; none for phrases of an exclusion).
    func matches(_ probe: MatchProbe) throws(StoreFailure) -> [MatchedRow]
    /// The records of `keys`, in any order; a key with no record is left out.
    func records(_ keys: [SearchDocKey]) throws(StoreFailure) -> [SearchRecord]
    /// The work done on this snapshot so far.
    var work: SearchFileWork { get }
}
