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
/// - Before a page leaves, the account store judges every hit (`SearchAuthority`; review of the sealed file layer,
///   finding 6): a hit it refuses is dropped, counted in `withheld`, and the page is filled again from the next
///   matches, at most `authorityRounds` times.
///
/// ```swift
/// let reader = SearchFileReader(store: snapshot, authority: accountStore, clock: receiveClock)
/// let first = try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: facts)
/// let second = try reader.page(EngineRequest(query: query, cursor: first.next, pageSize: 30), use: facts)
/// ```
package struct SearchFileReader<Store: SearchMatchStore, Authority: SearchAuthority>: SearchIndexReading {
    /// The first batch of the walk.
    static var firstBatch: Int { 128 }
    /// The largest batch of the walk; batches double up to it.
    static var largestBatch: Int { 4_096 }
    /// How many times a page is filled again after the store refused hits; past that the page is short. A file
    /// that disagrees that much is being rebuilt anyway.
    static var authorityRounds: Int { 3 }

    /// The snapshot read.
    private let store: Store
    /// The account store, judging each hit.
    private let authority: Authority
    /// The clock a first Most Relevant page counts ages from.
    private let clock: any SearchReceiveClock

    /// A reader of `store` whose hits `authority` judges, counting ages from `clock`.
    package init(store: Store, authority: Authority, clock: any SearchReceiveClock) {
        self.store = store
        self.authority = authority
        self.clock = clock
    }

    /// One page of `request`, ranked by `use` under Most Relevant.
    package func page(_ request: EngineRequest, use: UseFacts) throws(StoreFailure) -> RankedPage {
        let before = store.work
        let lowest = request.query.keys?.lower?.rawValue ?? 0
        let highest = request.query.keys?.upper?.rawValue ?? .max
        guard let plan = MatchPlan(request.query), lowest <= highest, request.pageSize > 0 else {
            return RankedPage(
                hits: [], next: nil, ranked: .everyMatch,
                work: EnginePageWork(statementSteps: 0, pageRequests: 0, matchesScored: 0, authorityReads: 0), withheld: [:])
        }
        let span = KeySpan(lowest: lowest, highest: highest)
        var refused: Set<SearchDocKey> = []
        var orphans: Set<SearchDocKey> = []
        var withheld: [WithheldReason: Int] = [:]
        var scored = 0
        var reads: Int64 = 0
        var round = 0
        while true {
            round += 1
            let found: Found
            switch request.query.order {
            case .newest, .oldest:
                found = try keyOrdered(plan, span: span, request: request, refused: refused)
            case .mostRelevant:
                found = try ranked(plan, span: span, request: request, use: use, refused: refused)
            }
            scored += found.scored
            orphans.formUnion(found.orphans)
            let judged = try judge(found.entries)
            reads += judged.reads
            for (key, reason) in judged.refused {
                refused.insert(key)
                withheld[reason, default: 0] += 1
            }
            if judged.refused.isEmpty || round >= Self.authorityRounds {
                if !orphans.isEmpty {
                    withheld[.noRecord, default: 0] += orphans.count
                }
                let after = store.work
                let work = EnginePageWork(
                    statementSteps: after.statementSteps - before.statementSteps, pageRequests: after.pageRequests - before.pageRequests,
                    matchesScored: scored, authorityReads: reads)
                return RankedPage(hits: judged.hits, next: found.next(refused), ranked: .everyMatch, work: work, withheld: withheld)
            }
        }
    }

    /// The records of `entries` as the account store judges them: the hits it lets through, in order, and the keys
    /// it refuses with why.
    private func judge(_ entries: [TopRanked.Entry]) throws(StoreFailure) -> Judged {
        var byKey: [SearchDocKey: SearchRecord] = [:]
        for record in try store.records(entries.map(\.row.key)) {
            byKey[record.key] = record
        }
        var refused: [(SearchDocKey, WithheldReason)] = []
        var present: [(entry: TopRanked.Entry, record: SearchRecord)] = []
        for entry in entries {
            if let record = byKey[entry.row.key] {
                present.append((entry, record))
            } else {
                refused.append((entry.row.key, .noRecord))
            }
        }
        let answer = try authority.standing(of: present.map(\.record))
        var hits: [RankedHit] = []
        for (index, item) in present.enumerated() {
            let standing = index < answer.standings.count ? answer.standings[index] : .withheld(.noRecord)
            switch standing {
            case .withheld(let reason):
                refused.append((item.record.key, reason))
            case .shown(let shown):
                hits.append(RankedHit(record: item.record, score: item.entry.score, matches: [], standing: shown))
            }
        }
        return Judged(hits: hits, refused: refused, reads: answer.reads)
    }

    /// Matches per conversation and per sender (P3). Not yet: the next hand-in.
    package func counts(_ query: EngineQuery) throws(StoreFailure) -> [SearchFacet: Int] {
        [:]
    }

    /// Corrections are `search-corrections-suggestions`' (T1, T2); until it lands the reader offers none.
    package func corrections(of typed: UserText) throws(StoreFailure) -> [UserText] {
        []
    }

    /// Newest or Oldest: the page after the cursor's key in key order, without the keys the store refused.
    private func keyOrdered(_ plan: MatchPlan, span: KeySpan, request: EngineRequest, refused: Set<SearchDocKey>) throws(StoreFailure) -> Found {
        let newestFirst = request.query.order == .newest
        var span = span
        if case .afterKey(let key) = request.cursor {
            span = newestFirst ? span.below(key) : span.above(key)
        }
        guard span.lowest <= span.highest else {
            return Found(entries: [], next: { _ in nil }, scored: 0, orphans: [])
        }
        let limit = request.pageSize + refused.count + 1
        let batch = try store.matches(span.probe(plan, newestFirst: newestFirst, limit: limit))
        let kept = batch.rows.filter { !refused.contains($0.key) }
        let page = kept.prefix(request.pageSize).map { TopRanked.Entry(score: 0, row: $0) }
        let more = kept.count > request.pageSize || batch.examined == limit
        let last = more && kept.count > request.pageSize ? page.last?.row.key : batch.lastKey(newestFirst: newestFirst)
        return Found(
            entries: Array(page), next: { _ in more ? last.map(EngineCursor.afterKey) : nil }, scored: batch.rows.count,
            orphans: batch.orphans)
    }

    /// Most Relevant: the walk with its bound, past the keys shown before and those the store refused.
    private func ranked(
        _ plan: MatchPlan, span: KeySpan, request: EngineRequest, use: UseFacts, refused: Set<SearchDocKey>
    ) throws(StoreFailure) -> Found {
        let earlier: RankedCursor? = if case .ranked(let cursor) = request.cursor { cursor } else { nil }
        let rankedAt = earlier?.rankedAt ?? clock.receiveLimit().milliseconds
        let shown = Set(earlier?.shown ?? [])
        let ranking = RelevanceRanking(plan: plan, use: use, rankedAt: rankedAt)
        var top = TopRanked(capacity: request.pageSize)
        var remaining = span
        var batch = Self.firstBatch
        var stopped = false
        var orphans: [SearchDocKey] = []
        walk: while remaining.lowest <= remaining.highest {
            let read = try store.matches(remaining.probe(plan, newestFirst: true, limit: batch))
            orphans += read.orphans
            for row in read.rows {
                if let threshold = top.threshold, ranking.bestPossible(at: row.key) <= threshold {
                    stopped = true
                    break walk
                }
                if !shown.contains(row.key) && !refused.contains(row.key) {
                    top.offer(row, score: ranking.score(row))
                }
            }
            guard read.examined == batch, let last = read.lastKey(newestFirst: true) else {
                break
            }
            remaining = remaining.below(last)
            batch = min(batch * 2, Self.largestBatch)
        }
        let more = stopped || top.offered > top.capacity
        let entries = top.entries
        return Found(
            entries: entries,
            next: { refused in
                more ? EngineCursor.ranked(RankedCursor(rankedAt: rankedAt, shown: Array(shown.union(refused)) + entries.map(\.row.key))) : nil
            }, scored: top.offered, orphans: orphans)
    }
}

/// What the account store made of a page's matches.
private struct Judged {
    /// The hits it lets through, in order.
    let hits: [RankedHit]
    /// The keys it refused, with why.
    let refused: [(SearchDocKey, WithheldReason)]
    /// Its point reads.
    let reads: Int64
}

/// What a page found before its records are read.
private struct Found {
    /// The page's matches in order, with their scores.
    let entries: [TopRanked.Entry]
    /// Where the next page starts, given every key the store refused for this page (a ranked cursor carries them
    /// past, so a later page does not ask about them again).
    let next: (Set<SearchDocKey>) -> EngineCursor?
    /// Matches read and scored.
    let scored: Int
    /// Matching keys read that have no record.
    let orphans: [SearchDocKey]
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
