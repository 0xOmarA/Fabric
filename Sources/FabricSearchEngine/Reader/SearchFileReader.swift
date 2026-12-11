internal import FabricCore
internal import FabricStore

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
/// The reader holds no store: each read takes the page's snapshot borrowed, as the search file and the account store
/// (one `ReadTransaction` with the search file attached, which is both) and reads it first from the search file and
/// then vouches from the store, in that one transaction.
///
/// ```swift
/// let reader = SearchFileReader(clock: receiveClock, words: analyzer)
/// let first = try reader.page(EngineRequest(query: query, cursor: nil, pageSize: 30), use: facts, store: snapshot, authority: snapshot)
/// let second = try reader.page(EngineRequest(query: query, cursor: first.next, pageSize: 30), use: facts, store: snapshot, authority: snapshot)
/// ```
package struct SearchFileReader: Sendable {
    /// The first batch of the walk.
    static var firstBatch: Int { 128 }
    /// The largest batch of the walk; batches double up to it.
    static var largestBatch: Int { 4_096 }
    /// How many times a page is filled again after the store refused hits; past that the page is short. A file
    /// that disagrees that much is being rebuilt anyway.
    static var authorityRounds: Int { 3 }

    /// The clock a first Most Relevant page counts ages from.
    private let clock: any SearchReceiveClock
    /// Where a hit's words lie, for its marks.
    private let words: any SearchWordRanges
    /// Whether the search was given up; asked before each batch of a walk and each refill of a page, so a search the
    /// person has typed past stops costing within one batch (P4).
    private let cancelled: @Sendable () -> Bool
    /// The account snapshot's evidence for a mention-only constraint.
    private let mentions: (any SearchMentionMatching)?
    /// How many of the newest matches Most Relevant ranks at most (spec O9): past it the page is the best of those,
    /// and says so (`RankedPage.ranked`).
    private let rankingLimit: Int

    /// The ranking limit the app uses: a word in 4 messages of 10, all old, takes about half a second at a million
    /// messages without it (the lead's measurement and decision of 2026-11-17).
    package static var standardRankingLimit: Int { 200_000 }

    /// A reader counting ages from `clock`, marking words where `words` says they lie, ranking at most the newest
    /// `rankingLimit` matches, and asking `cancelled` between batches.
    package init(
        clock: any SearchReceiveClock, words: any SearchWordRanges, rankingLimit: Int = Self.standardRankingLimit,
        mentions: (any SearchMentionMatching)? = nil, cancelled: @escaping @Sendable () -> Bool = { false }
    ) {
        self.cancelled = cancelled
        self.mentions = mentions
        self.clock = clock
        self.words = words
        self.rankingLimit = rankingLimit
    }

    /// One page of `request`, ranked by `use` under Most Relevant. Any failure of the search file ends the page:
    /// nothing read before it is returned.
    package func page<Store: SearchMatchStore & ~Copyable, Authority: SearchAuthority & ~Copyable>(
        _ request: EngineRequest, use: UseFacts, store: borrowing Store, authority: borrowing Authority
    ) throws(SearchReaderFailure) -> RankedPage {
        let page: RankedPage?
        do {
            page = try read(request, use: use, store: store, authority: authority)
        } catch {
            throw SearchReaderFailure(error)
        }
        guard let page else {
            throw .cancelled
        }
        return page
    }

    /// The page, failing as the search file fails; nil when the search was given up.
    private func read<Store: SearchMatchStore & ~Copyable, Authority: SearchAuthority & ~Copyable>(
        _ request: EngineRequest, use: UseFacts, store: borrowing Store, authority: borrowing Authority
    ) throws(StoreFailure) -> RankedPage? {
        let before = store.work
        let lowest = request.query.keys?.lower?.rawValue ?? 0
        let highest = request.query.keys?.upper?.rawValue ?? .max
        guard let plan = MatchPlan(request.query), lowest <= highest, request.pageSize > 0 else {
            return RankedPage(
                hits: [], next: nil, ranked: .everyMatch,
                work: EnginePageWork(statementSteps: 0, pageRequests: 0, matchesScored: 0, authorityReads: 0), refused: [])
        }
        // Every page of a query reads the index as of its first page's moment: a message that arrives later is left
        // out of later pages (a new search finds it), so a program's pages hold no repeats and no gaps relative to it.
        let moment: Int64 =
            switch request.cursor {
            case .afterKey(let cursor): cursor.asOf
            case .ranked(let cursor): cursor.rankedAt
            case nil: clock.receiveLimit().milliseconds
            }
        let span = KeySpan(lowest: lowest, highest: min(highest, Self.lastKey(of: moment)))
        var refused: Set<SearchDocKey> = []
        var orphans: Set<SearchDocKey> = []
        var refusals: [RefusedHit] = []
        var scored = 0
        var reads: Int64 = 0
        var round = 0
        while true {
            round += 1
            guard !cancelled() else {
                return nil
            }
            let found: Found
            switch request.query.order {
            case .newest, .oldest:
                found = try keyOrdered(plan, span: span, request: request, refused: refused, moment: moment, store: store)
            case .mostRelevant:
                found = try ranked(plan, span: span, request: request, use: use, refused: refused, moment: moment, store: store)
            }
            guard !found.cancelled, !cancelled() else {
                return nil
            }
            scored += found.scored
            orphans.formUnion(found.orphans)
            let judged = try judge(found.entries, plan: plan, store: store, authority: authority)
            reads += judged.reads
            for hit in judged.refused {
                refused.insert(hit.key)
                refusals.append(hit)
            }
            if judged.refused.isEmpty || round >= Self.authorityRounds {
                refusals += orphans.sorted().map { RefusedHit(key: $0, event: nil, reason: .noRecord) }
                let after = store.work
                let work = EnginePageWork(
                    statementSteps: after.statementSteps - before.statementSteps, pageRequests: after.pageRequests - before.pageRequests,
                    matchesScored: scored, authorityReads: reads)
                return RankedPage(hits: judged.hits, next: found.next(refused), ranked: found.ranked, work: work, refused: refusals)
            }
        }
    }

    /// The last document key of millisecond `moment`.
    static func lastKey(of moment: Int64) -> Int64 {
        (min(max(0, moment), SearchDocKey.timestampLimit) << 16) | SearchDocKey.tieLimit
    }

    /// The records of `entries` as the account store judges them: the hits it lets through, in order, with their
    /// marks, and the keys it refuses with why.
    private func judge<Store: SearchMatchStore & ~Copyable, Authority: SearchAuthority & ~Copyable>(
        _ entries: [TopRanked.Entry], plan: MatchPlan, store: borrowing Store, authority: borrowing Authority
    ) throws(StoreFailure) -> Judged {
        var byKey: [SearchDocKey: SearchRecord] = [:]
        for record in try store.records(entries.map(\.row.key)) {
            byKey[record.key] = record
        }
        var refused: [RefusedHit] = []
        var present: [(entry: TopRanked.Entry, record: SearchRecord)] = []
        for entry in entries {
            if let record = byKey[entry.row.key] {
                present.append((entry, record))
            } else {
                refused.append(RefusedHit(key: entry.row.key, event: nil, reason: .noRecord))
            }
        }
        let answer = try authority.standing(of: present.map(\.record))
        var hits: [RankedHit] = []
        for (index, item) in present.enumerated() {
            let standing = index < answer.standings.count ? answer.standings[index] : .withheld(.noRecord)
            switch standing {
            case .withheld(let reason):
                refused.append(RefusedHit(key: item.record.key, event: item.record.event, reason: reason))
            case .shown(let shown):
                let marks = plan.marks(item.entry.row.instances, ranges: words.wordRanges(of: item.record.text))
                hits.append(
                    RankedHit(record: item.record, score: item.entry.score, matches: marks, standing: shown, olderMention: item.entry.row.olderMention))
            }
        }
        return Judged(hits: hits, refused: refused, reads: answer.reads)
    }

    /// Matches of `query` per conversation and per sender over every match (P3), counted inside the index in one
    /// statement. Counts are of the index's matches: the account store does not judge them one by one, so a search
    /// file the store disagrees with can count a message no page would show (the pages' refusals mark it for repair).
    package func counts<Store: SearchMatchStore & ~Copyable>(_ query: EngineQuery, store: borrowing Store) throws(SearchReaderFailure) -> SearchCounts {
        let before = store.work
        let lowest = query.keys?.lower?.rawValue ?? 0
        let highest = query.keys?.upper?.rawValue ?? .max
        guard let plan = MatchPlan(query), lowest <= highest else {
            return SearchCounts(counts: [:], work: EnginePageWork(statementSteps: 0, pageRequests: 0, matchesScored: 0, authorityReads: 0))
        }
        let rows: [FacetCount]
        do {
            rows = try store.facets(KeySpan(lowest: lowest, highest: highest).probe(plan, mentions: mentions, newestFirst: true, limit: .max))
        } catch {
            throw SearchReaderFailure(error)
        }
        var counts: [SearchFacet: Int] = [:]
        for row in rows where query.visible?.contains(row.room) != false {
            counts[.conversation(row.room), default: 0] += row.count
            counts[.sender(row.sender), default: 0] += row.count
        }
        let after = store.work
        return SearchCounts(
            counts: counts,
            work: EnginePageWork(
                statementSteps: after.statementSteps - before.statementSteps, pageRequests: after.pageRequests - before.pageRequests,
                matchesScored: 0, authorityReads: 0))
    }

    /// How many messages match `query`, counted inside the index up to `cap` (one more tells whether the cap cut it).
    /// Like the counts, the total is of the index's matches, not judged one by one by the account store.
    package func total<Store: SearchMatchStore & ~Copyable>(_ query: EngineQuery, upTo cap: Int, store: borrowing Store) throws(SearchReaderFailure) -> SearchTotal {
        let before = store.work
        let lowest = query.keys?.lower?.rawValue ?? 0
        let highest = query.keys?.upper?.rawValue ?? .max
        guard let plan = MatchPlan(query), lowest <= highest, cap > 0 else {
            return SearchTotal(count: 0, exact: true, work: EnginePageWork(statementSteps: 0, pageRequests: 0, matchesScored: 0, authorityReads: 0))
        }
        let counted: Int
        do {
            let span = KeySpan(lowest: lowest, highest: highest)
            if let visible = query.visible {
                // A grant too large for the index query: count the visible conversations' matches from the facets.
                counted = try store.facets(span.probe(plan, mentions: mentions, newestFirst: true, limit: .max)).filter { visible.contains($0.room) }.reduce(0) { $0 + $1.count }
            } else {
                counted = try store.count(span.probe(plan, mentions: mentions, newestFirst: true, limit: cap + 1))
            }
        } catch {
            throw SearchReaderFailure(error)
        }
        let after = store.work
        return SearchTotal(
            count: min(counted, cap), exact: counted <= cap,
            work: EnginePageWork(
                statementSteps: after.statementSteps - before.statementSteps, pageRequests: after.pageRequests - before.pageRequests,
                matchesScored: 0, authorityReads: 0))
    }

    /// Newest or Oldest: the page after the cursor's key in listing order, without the keys the store refused. Both list
    /// the messages of one millisecond in the order they were stored (their tie, ascending), as Most Relevant breaks
    /// its ties (R9): Oldest is key order; Newest is millisecond descending, tie ascending.
    private func keyOrdered<Store: SearchMatchStore & ~Copyable>(
        _ plan: MatchPlan, span: KeySpan, request: EngineRequest, refused: Set<SearchDocKey>, moment: Int64, store: borrowing Store
    ) throws(StoreFailure) -> Found {
        guard !cancelled() else {
            return .givenUp
        }
        let after: SearchDocKey? = if case .afterKey(let cursor) = request.cursor { cursor.after } else { nil }
        let limit = request.pageSize + refused.count + 1
        var listed: [MatchedRow] = []
        var orphans: [SearchDocKey] = []
        var examined = 0
        var exhausted = true
        if request.query.order == .oldest {
            let from = after.map { span.above($0) } ?? span
            if from.lowest <= from.highest {
                let batch = try store.matches(from.probe(plan, mentions: mentions, newestFirst: false, limit: limit))
                listed = batch.rows
                orphans = batch.orphans
                examined = batch.examined
                exhausted = batch.examined < limit
            }
        } else {
            var older = span
            if let after {
                // The rest of the cursor's millisecond first, in tie order, then the older milliseconds.
                let tail = KeySpan(lowest: max(span.lowest, after.rawValue + 1), highest: min(span.highest, Self.lastKey(of: after.milliseconds)))
                if tail.lowest <= tail.highest {
                    let batch = try store.matches(tail.probe(plan, mentions: mentions, newestFirst: false, limit: Int(SearchDocKey.tieLimit) + 1))
                    listed = batch.rows
                    orphans = batch.orphans
                    examined = batch.examined
                }
                older = span.below(SearchDocKey(rawValue: after.milliseconds << 16))
            }
            if older.lowest <= older.highest {
                let batch = try store.matches(older.probe(plan, mentions: mentions, newestFirst: true, limit: limit))
                examined += batch.examined
                orphans += batch.orphans
                exhausted = batch.examined < limit
                var rows = batch.rows
                if !exhausted, let cut = rows.last?.key.milliseconds {
                    // The batch may have cut its oldest millisecond: read that millisecond whole.
                    rows.removeAll { $0.key.milliseconds == cut }
                    let group = KeySpan(lowest: max(older.lowest, cut << 16), highest: min(older.highest, Self.lastKey(of: cut)))
                    let whole = try store.matches(group.probe(plan, mentions: mentions, newestFirst: true, limit: Int(SearchDocKey.tieLimit) + 1))
                    rows += whole.rows
                    orphans += whole.orphans
                }
                listed += Self.tieOrdered(rows)
            }
        }
        let kept = listed.filter { !refused.contains($0.key) && request.query.visible?.contains($0.room) != false }
        let page = kept.prefix(request.pageSize).map { TopRanked.Entry(score: 0, whole: true, row: $0) }
        let more = kept.count > request.pageSize || !exhausted
        let last = kept.count > request.pageSize ? page.last?.row.key : listed.last?.key
        return Found(
            entries: Array(page), ranked: .everyMatch,
            next: { _ in more ? last.map { EngineCursor.afterKey(KeyCursor(after: $0, asOf: moment)) } : nil }, scored: examined,
            orphans: orphans)
    }

    /// Rows read newest first with each millisecond's rows put in tie order (ascending).
    static func tieOrdered(_ newestFirst: [MatchedRow]) -> [MatchedRow] {
        var ordered: [MatchedRow] = []
        var group: [MatchedRow] = []
        for row in newestFirst {
            if let first = group.first, first.key.milliseconds != row.key.milliseconds {
                ordered += group.reversed()
                group = []
            }
            group.append(row)
        }
        return ordered + group.reversed()
    }

    /// Whether a visible candidate relies on a literal compound part to match a term. A part in an attachment
    /// name does not count when a better match in the message already satisfies that term. Walk the part postings
    /// within the ranking bound, using the same span and visibility on every page.
    private func hasCompoundPart<Store: SearchMatchStore & ~Copyable>(
        _ ranking: RelevanceRanking, span: KeySpan, visible: Set<RoomId>?, store: borrowing Store
    ) throws(StoreFailure) -> Bool {
        guard let part = ranking.plan.compoundPartProbe else { return false }
        var remaining = span
        var unread = rankingLimit
        while remaining.lowest <= remaining.highest && unread > 0 && !cancelled() {
            let limit = min(64, unread)
            let batch = try store.matches(remaining.probe(part, mentions: mentions, newestFirst: true, limit: limit))
            if batch.rows.contains(where: {
                visible?.contains($0.room) != false && ranking.requirementGrades($0.instances).contains(MatchGrade.part.rawValue)
            }) {
                return true
            }
            unread -= batch.examined
            guard batch.examined == limit, let last = batch.lastKey(newestFirst: true) else { break }
            remaining = remaining.below(last)
        }
        return false
    }

    /// Most Relevant: the walk with its bound, past the keys shown before and those the store refused.
    private func ranked<Store: SearchMatchStore & ~Copyable>(
        _ plan: MatchPlan, span: KeySpan, request: EngineRequest, use: UseFacts, refused: Set<SearchDocKey>, moment: Int64, store: borrowing Store
    ) throws(StoreFailure) -> Found {
        let earlier: RankedCursor? = if case .ranked(let cursor) = request.cursor { cursor } else { nil }
        let rankedAt = moment
        let shown = Set(earlier?.shown ?? [])
        let ranking = RelevanceRanking(plan: plan, use: use, rankedAt: rankedAt, query: request.query)
        let matchesParts = try hasCompoundPart(ranking, span: span, visible: request.query.visible, store: store)
        var top = TopRanked(capacity: request.pageSize)
        var remaining = span
        var batch = Self.firstBatch
        var stopped = false
        var limited = false
        var rowsRead = 0
        var orphans: [SearchDocKey] = []
        var contextCeiling = ranking.ceiling
        var checkedContext = false
        walk: while remaining.lowest <= remaining.highest {
            guard !cancelled() else {
                return .givenUp
            }
            // One row past the limit tells whether the limit cut anything.
            let asked = min(batch, rankingLimit - rowsRead + 1)
            let read = try store.matches(remaining.probe(plan, mentions: mentions, newestFirst: true, limit: asked))
            orphans += read.orphans
            for row in read.rows {
                // No match at this key or older can enter the page: the last kept is a whole-word match (an older
                // whole-word match still outranks a part-of-word one) and the best possible score is below it, or equal
                // to it at an older millisecond (ties go to the newer millisecond, then to the lower tie of the same
                // millisecond, R9, so an equal score in the same millisecond can still enter).
                if top.isFull, let last = top.entries.last, last.whole {
                    let best = Double(contextCeiling) - ranking.age(row.key)
                    if best < last.score || (best == last.score && row.key.milliseconds < last.row.key.milliseconds) {
                        stopped = true
                        break walk
                    }
                }
                if rowsRead == rankingLimit {
                    limited = true
                    break walk
                }
                rowsRead += 1
                if !shown.contains(row.key) && !refused.contains(row.key) && request.query.visible?.contains(row.room) != false {
                    let rank = ranking.rank(row, matchesCompoundParts: matchesParts)
                    top.offer(row, score: rank.score, whole: rank.whole)
                }
            }
            guard read.examined == asked, let last = read.lastKey(newestFirst: true) else {
                break
            }
            remaining = remaining.below(last)
            if !checkedContext, top.isFull, top.entries.last?.whole == true, !plan.mentionsMe, plan.identifierGroups.isEmpty {
                guard !cancelled() else { return .givenUp }
                checkedContext = true
                contextCeiling = try self.contextCeiling(of: ranking, remaining: remaining, store: store)
            }
            batch = min(batch * 2, Self.largestBatch)
        }
        let more = stopped || limited || top.offered > top.capacity
        let entries = top.entries
        return Found(
            entries: entries, ranked: limited ? .newest(rankingLimit) : .everyMatch,
            next: { refused in
                more ? EngineCursor.ranked(RankedCursor(rankedAt: rankedAt, shown: Array(shown.union(refused)) + entries.map(\.row.key))) : nil
            }, scored: top.offered, orphans: orphans)
    }

    /// Proves which bonuses can still enter the ranking, using the field postings rather than reading every older body.
    private func contextCeiling<Store: SearchMatchStore & ~Copyable>(
        of ranking: RelevanceRanking, remaining: KeySpan, store: borrowing Store
    ) throws(StoreFailure) -> Int {
        guard remaining.lowest <= remaining.highest else { return ranking.ceiling }
        func hasMatch(_ fields: [FieldToken]) throws(StoreFailure) -> Bool {
            if cancelled() { return true }
            let plan = ranking.plan.restricted(byAny: fields)
            return try store.count(remaining.probe(plan, mentions: nil, newestFirst: true, limit: 1)) != 0
        }
        var ceiling = ranking.ceiling
        if try !hasMatch([.kind(.pin), .kind(.reaction)]) { ceiling -= RelevanceRanking.marked }
        if ranking.senderCeiling > 0, ranking.use.people.count < 32,
           try !hasMatch(ranking.use.people.union([ranking.use.me]).map(FieldToken.sender)) {
            ceiling -= ranking.senderCeiling
        }
        if ranking.usedCeiling > 0, ranking.use.usedConversations.count < 32,
           try !hasMatch(ranking.use.usedConversations.map(FieldToken.conversation)) {
            ceiling -= ranking.usedCeiling
        }
        return ceiling
    }
}

/// What the account store made of a page's matches.
private struct Judged {
    /// The hits it lets through, in order.
    let hits: [RankedHit]
    /// The hits it refused, with why.
    let refused: [RefusedHit]
    /// Its point reads.
    let reads: Int64
}

/// What a page found before its records are read.
private struct Found {
    /// The page's matches in order, with their scores.
    let entries: [TopRanked.Entry]
    /// Which matches were ranked.
    let ranked: RankingBound
    /// Where the next page starts, given every key the store refused for this page (a ranked cursor carries them
    /// past, so a later page does not ask about them again).
    let next: (Set<SearchDocKey>) -> EngineCursor?
    /// Matches read and scored.
    let scored: Int
    /// Matching keys read that have no record.
    let orphans: [SearchDocKey]
    /// Whether the walk was given up between batches.
    var cancelled = false

    /// The answer of a walk given up between batches.
    static var givenUp: Found {
        Found(entries: [], ranked: .everyMatch, next: { _ in nil }, scored: 0, orphans: [], cancelled: true)
    }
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
    func probe(_ plan: MatchPlan, mentions: (any SearchMentionMatching)?, newestFirst: Bool, limit: Int) -> MatchProbe {
        MatchProbe(
            plan: plan, lowest: SearchDocKey(rawValue: lowest), highest: SearchDocKey(rawValue: highest), newestFirst: newestFirst,
            limit: limit, mentions: plan.mentionsMe ? mentions : nil)
    }
}
