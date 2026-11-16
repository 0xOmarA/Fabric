package import FabricCore
package import FabricStore

/// The search file's reader (search engine options 4.5): one ranked page of an engine query in one snapshot.
///
/// - Newest and Oldest read the matches in key order from the cursor's key, one more than the page to know whether
///   another page follows.
/// - Most Relevant walks every match newest first in growing batches, scores each by R10 (`RelevanceRanking`), keeps
///   the best of the page (`TopRanked`), and stops at the first key where even a perfect match could no longer
///   enter the page, because age only grows going back. The page is therefore exactly the best of ALL matches
///   (R11), and the three orders read the same matches (R2): the same plan, the same key range.
/// - A later Most Relevant page skips the keys already shown and ranks by the first page's clock, so nothing is
///   shown twice or skipped when messages arrive, change or go between pages (`RankedCursor`).
///
/// ```swift
/// let reader = SearchFileReader(store: snapshot, clock: receiveClock)
/// let first = try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: facts)
/// let second = try reader.page(EngineRequest(query: query, cursor: first.next, pageSize: 30), use: facts)
/// ```
package struct SearchFileReader<Store: SearchMatchStore>: SearchIndexReading {
    /// The first batch of the walk.
    static var firstBatch: Int { 128 }
    /// The largest batch of the walk; batches double up to it.
    static var largestBatch: Int { 4_096 }

    /// The snapshot read.
    private let store: Store
    /// The clock a first Most Relevant page counts ages from.
    private let clock: any SearchReceiveClock

    /// A reader of `store`, counting ages from `clock`.
    package init(store: Store, clock: any SearchReceiveClock) {
        self.store = store
        self.clock = clock
    }

    /// One page of `request`, ranked by `use` under Most Relevant.
    package func page(_ request: EngineRequest, use: UseFacts) throws(StoreFailure) -> RankedPage {
        let before = store.work
        let lowest = request.query.keys?.lower?.rawValue ?? 0
        let highest = request.query.keys?.upper?.rawValue ?? .max
        guard let plan = MatchPlan(request.query), lowest <= highest, request.pageSize > 0 else {
            return RankedPage(hits: [], next: nil, ranked: .everyMatch, work: EnginePageWork(statementSteps: 0, pageRequests: 0, matchesScored: 0))
        }
        let span = KeySpan(lowest: lowest, highest: highest)
        let found: Found
        switch request.query.order {
        case .newest, .oldest:
            found = try keyOrdered(plan, span: span, request: request)
        case .mostRelevant:
            found = try ranked(plan, span: span, request: request, use: use)
        }
        let records = try store.records(found.entries.map(\.row.key))
        var byKey: [SearchDocKey: SearchRecord] = [:]
        for record in records {
            byKey[record.key] = record
        }
        let hits = found.entries.compactMap { entry in
            byKey[entry.row.key].map { RankedHit(record: $0, score: entry.score, matches: []) }
        }
        let after = store.work
        let work = EnginePageWork(
            statementSteps: after.statementSteps - before.statementSteps, pageRequests: after.pageRequests - before.pageRequests,
            matchesScored: found.scored)
        return RankedPage(hits: hits, next: found.next, ranked: .everyMatch, work: work)
    }

    /// Matches per conversation and per sender (P3). Not yet: the next hand-in.
    package func counts(_ query: EngineQuery) throws(StoreFailure) -> [SearchFacet: Int] {
        [:]
    }

    /// Corrections are `search-corrections-suggestions`' (T1, T2); until it lands the reader offers none.
    package func corrections(of typed: UserText) throws(StoreFailure) -> [UserText] {
        []
    }

    /// Newest or Oldest: the page after the cursor's key in key order.
    private func keyOrdered(_ plan: MatchPlan, span: KeySpan, request: EngineRequest) throws(StoreFailure) -> Found {
        let newestFirst = request.query.order == .newest
        var span = span
        if case .afterKey(let key) = request.cursor {
            span = newestFirst ? span.below(key) : span.above(key)
        }
        guard span.lowest <= span.highest else {
            return Found(entries: [], next: nil, scored: 0)
        }
        let rows = try store.matches(span.probe(plan, newestFirst: newestFirst, limit: request.pageSize + 1))
        let page = rows.prefix(request.pageSize).map { TopRanked.Entry(score: 0, row: $0) }
        let next = rows.count > request.pageSize ? page.last.map { EngineCursor.afterKey($0.row.key) } : nil
        return Found(entries: Array(page), next: next, scored: rows.count)
    }

    /// Most Relevant: the walk with its bound.
    private func ranked(_ plan: MatchPlan, span: KeySpan, request: EngineRequest, use: UseFacts) throws(StoreFailure) -> Found {
        let earlier: RankedCursor? = if case .ranked(let cursor) = request.cursor { cursor } else { nil }
        let rankedAt = earlier?.rankedAt ?? clock.receiveLimit().milliseconds
        let shown = Set(earlier?.shown ?? [])
        let ranking = RelevanceRanking(plan: plan, use: use, rankedAt: rankedAt)
        var top = TopRanked(capacity: request.pageSize)
        var remaining = span
        var batch = Self.firstBatch
        var stopped = false
        walk: while remaining.lowest <= remaining.highest {
            let rows = try store.matches(remaining.probe(plan, newestFirst: true, limit: batch))
            for row in rows {
                if let threshold = top.threshold, ranking.bestPossible(at: row.key) <= threshold {
                    stopped = true
                    break walk
                }
                if !shown.contains(row.key) {
                    top.offer(row, score: ranking.score(row))
                }
            }
            guard rows.count == batch, let last = rows.last else {
                break
            }
            remaining = remaining.below(last.key)
            batch = min(batch * 2, Self.largestBatch)
        }
        let more = stopped || top.offered > top.capacity
        let next = more ? EngineCursor.ranked(RankedCursor(rankedAt: rankedAt, shown: Array(shown) + top.entries.map(\.row.key))) : nil
        return Found(entries: top.entries, next: next, scored: top.offered)
    }
}

/// What a page found before its records are read.
private struct Found {
    /// The page's matches in order, with their scores.
    let entries: [TopRanked.Entry]
    /// Where the next page starts.
    let next: EngineCursor?
    /// Matches read and scored.
    let scored: Int
}

/// A range of document keys, both ends included.
private struct KeySpan {
    /// The smallest key.
    let lowest: Int64
    /// The largest key.
    let highest: Int64

    /// The part of the span older than `key`.
    func below(_ key: SearchDocKey) -> KeySpan {
        KeySpan(lowest: lowest, highest: min(highest, key.rawValue - 1))
    }

    /// The part of the span newer than `key`.
    func above(_ key: SearchDocKey) -> KeySpan {
        KeySpan(lowest: max(lowest, key.rawValue + 1), highest: highest)
    }

    /// A probe of `plan` over the span.
    func probe(_ plan: MatchPlan, newestFirst: Bool, limit: Int) -> MatchProbe {
        MatchProbe(
            plan: plan, lowest: SearchDocKey(rawValue: lowest), highest: SearchDocKey(rawValue: highest), newestFirst: newestFirst,
            limit: limit)
    }
}
