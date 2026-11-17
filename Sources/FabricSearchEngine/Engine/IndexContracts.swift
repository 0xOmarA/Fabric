package import FabricCore
package import FabricSearch
package import FabricStore

/// The writer's and the reader's contracts over the search file (search engine options 4.4, 4.5, 4.7).
///
/// The reader takes an `EngineQuery`: part F's structured query (`StructuredQuery`, `SearchSort`, `SearchScope`) after
/// its terms are analysed and its filters resolved to identifiers. The translation from part F's types to this one is
/// the reader branch's; nothing here parses text, and no user text ever becomes FTS5 syntax (SEARCH-03).

/// A message ready to index: its record and its tokens.
package struct AnalyzedRecord: Sendable, Equatable {
    /// The record.
    package let record: SearchRecord
    /// Its text's tokens, from `SearchAnalyzing.document`.
    package let tokens: [IndexToken]
    /// The analysis that cut them.
    package let revision: AnalyzerRevision

    /// A record and its tokens.
    package init(record: SearchRecord, tokens: [IndexToken], revision: AnalyzerRevision) {
        self.record = record
        self.tokens = tokens
        self.revision = revision
    }
}

/// What writes the search file (`search-writer`): the sync's transaction for live messages, a job's transaction for a
/// batch of history. Every change also leaves its outbox row in the account store when the transaction spans both
/// files (search engine options 4.4).
package protocol SearchIndexWriting {
    /// Writes records and their tokens; a record whose `contentVersion` is already stored is left as it is.
    mutating func upsert(_ records: [AnalyzedRecord]) throws(StoreFailure)
    /// Removes the records and tokens of `events` (redaction, a forgotten conversation, sign-out's clearing).
    mutating func remove(_ events: [EventId]) throws(StoreFailure)
    /// Sets a record's kinds after indexing (a pin, a reaction, a save) and rewrites its field tokens.
    mutating func setKinds(_ kinds: SearchMessageKinds, of event: EventId) throws(StoreFailure)
    /// Records one use of a conversation or a person.
    mutating func recordUse(_ use: UseEvent) throws(StoreFailure)
}

/// One clause of an engine query.
package enum EngineClause: Sendable, Hashable {
    /// One term: any of its alternatives (Q1).
    case term(AnalyzedTerm)
    /// Terms adjacent and in order (`"…"`, Q3): one token per position, each the first alternative of its term.
    case phrase([AnalyzedTerm])
    /// A field token of column `f` (`from:`, `in:`, `has:`, `is:`, a scope), matched inside the index.
    case field(FieldToken)
}

/// One condition of a requirement: a clause, or its exclusion (`-word`, `-from:@bob`, Q2).
package struct EngineCondition: Sendable, Hashable {
    /// Whether a message meets the condition by NOT matching `clause`.
    package let excluded: Bool
    /// What is matched.
    package let clause: EngineClause

    /// A condition from its parts.
    package init(excluded: Bool, clause: EngineClause) {
        self.excluded = excluded
        self.clause = clause
    }
}

/// One requirement: a message meets it when it meets at least one of its conditions (`OR`, Q1; `in:` several
/// conversations, Q5).
package struct EngineRequirement: Sendable, Hashable {
    /// The conditions, at least one.
    package let anyOf: [EngineCondition]

    /// A requirement from its conditions.
    package init(anyOf: [EngineCondition]) {
        self.anyOf = anyOf
    }
}

/// The order of a page (spec R1).
package enum RankOrder: Sendable, Hashable {
    /// R10's score over every match, best first (R11).
    case mostRelevant
    /// Document key, newest first.
    case newest
    /// Document key, oldest first.
    case oldest
}

/// Document keys a query keeps, both ends included (dates resolved with O2's exclusive `before:` and `after:`).
package struct SearchKeyRange: Sendable, Hashable {
    /// The smallest key kept, if any.
    package let lower: SearchDocKey?
    /// The largest key kept, if any.
    package let upper: SearchDocKey?

    /// A range from its ends.
    package init(lower: SearchDocKey?, upper: SearchDocKey?) {
        self.lower = lower
        self.upper = upper
    }
}

/// A query as the engine runs it: part F's `StructuredQuery` with its terms analysed and its filters resolved to
/// field tokens and document keys (`EngineQueryBuilder`).
package struct EngineQuery: Sendable, Hashable {
    /// Every requirement must be met (R3).
    package let requirements: [EngineRequirement]
    /// The document keys kept.
    package let keys: SearchKeyRange?
    /// The page order.
    package let order: RankOrder
    /// The only conversations a hit, a count or a total may come from (a program's grant), when the grant is too large
    /// to write into the index query; nil when every conversation may (a small grant is a requirement instead).
    package let visible: Set<RoomId>?

    /// A query from its parts.
    package init(requirements: [EngineRequirement], keys: SearchKeyRange?, order: RankOrder, visible: Set<RoomId>? = nil) {
        self.requirements = requirements
        self.keys = keys
        self.order = order
        self.visible = visible
    }
}

/// Where the next page starts.
package enum EngineCursor: Sendable, Hashable {
    /// After this key in key order (Newest, Oldest).
    case afterKey(KeyCursor)
    /// The next best matches not yet shown (Most Relevant).
    case ranked(RankedCursor)
}

/// Where a Newest or Oldest page after the first starts, and the first page's moment.
package struct KeyCursor: Sendable, Hashable {
    /// The last key shown.
    package let after: SearchDocKey
    /// The first page's moment, milliseconds on the homeserver's clock: keys after it are left out.
    package let asOf: Int64

    /// A cursor from its parts.
    package init(after: SearchDocKey, asOf: Int64) {
        self.after = after
        self.asOf = asOf
    }
}

/// What a "Most Relevant" page after the first needs so that no hit is shown twice or skipped, whatever arrives,
/// changes or goes between pages: the keys already shown, and the instant ages were counted from, so every page
/// of one query ranks by the same clock. A position in score order would not do: an edit, a pin or a reaction
/// between pages moves a message's score across it.
package struct RankedCursor: Sendable, Hashable {
    /// The instant ages are counted from, in milliseconds on the homeserver's clock (the first page's).
    package let rankedAt: Int64
    /// The keys of every hit shown so far, ascending.
    package let shown: [SearchDocKey]

    /// A cursor from its parts; `shown` is kept sorted.
    package init(rankedAt: Int64, shown: [SearchDocKey]) {
        self.rankedAt = rankedAt
        self.shown = shown.sorted()
    }
}

/// One page request.
package struct EngineRequest: Sendable, Hashable {
    /// The query.
    package let query: EngineQuery
    /// Where the page starts; nil for the first.
    package let cursor: EngineCursor?
    /// Hits per page (30, P2).
    package let pageSize: Int

    /// A request from its parts.
    package init(query: EngineQuery, cursor: EngineCursor?, pageSize: Int) {
        self.query = query
        self.cursor = cursor
        self.pageSize = pageSize
    }
}

/// One result.
package struct RankedHit: Sendable, Equatable {
    /// The message's record.
    package let record: SearchRecord
    /// R10's score (Most Relevant), or 0 under the key orders.
    package let score: Double
    /// What to mark in its text.
    package let matches: [MatchSpan]
    /// What the account store said of it: a left conversation is shown and says so; an evicted event's card is drawn
    /// from the record alone.
    package let standing: ShownHit

    /// A hit from its parts.
    package init(record: SearchRecord, score: Double, matches: [MatchSpan], standing: ShownHit) {
        self.record = record
        self.score = score
        self.matches = matches
        self.standing = standing
    }
}

/// Counted work of one engine page (docs/TESTING.md rule 4): statement steps do not see FTS5's own reads, so the page
/// counts pager page requests too (search engine options 3.2).
package struct EnginePageWork: Sendable, Hashable {
    /// Virtual-machine steps of the page's statements.
    package let statementSteps: Int64
    /// Pager page requests, cache hits and misses, on the search file.
    package let pageRequests: Int64
    /// Matches scored by the walk.
    package let matchesScored: Int
    /// Point reads of the account store that checked the page's hits (`SearchAuthority`).
    package let authorityReads: Int64

    /// Work from its parts.
    package init(statementSteps: Int64, pageRequests: Int64, matchesScored: Int, authorityReads: Int64) {
        self.statementSteps = statementSteps
        self.pageRequests = pageRequests
        self.matchesScored = matchesScored
        self.authorityReads = authorityReads
    }
}

/// One page of results.
package struct RankedPage: Sendable, Equatable {
    /// Hits in order.
    package let hits: [RankedHit]
    /// The next page's start, nil at the end.
    package let next: EngineCursor?
    /// Which matches were ranked.
    package let ranked: RankingBound
    /// The page's counted work.
    package let work: EnginePageWork
    /// Hits the account store did not vouch for (review of the sealed file layer, finding 6; the lead's ledger of
    /// 2026-11-17). Each goes to the damage sink, so the writer re-indexes or deletes it.
    package let refused: [RefusedHit]

    /// A page from its parts.
    package init(hits: [RankedHit], next: EngineCursor?, ranked: RankingBound, work: EnginePageWork, refused: [RefusedHit]) {
        self.hits = hits
        self.next = next
        self.ranked = ranked
        self.work = work
        self.refused = refused
    }

    /// The refused hits counted by reason.
    package var withheld: [WithheldReason: Int] {
        refused.reduce(into: [:]) { counts, hit in counts[hit.reason, default: 0] += 1 }
    }
}

/// A hit the account store did not vouch for.
package struct RefusedHit: Sendable, Hashable {
    /// Its document key in the search file.
    package let key: SearchDocKey
    /// Its event, when the search file holds its record.
    package let event: EventId?
    /// Why.
    package let reason: WithheldReason

    /// A refused hit from its parts.
    package init(key: SearchDocKey, event: EventId?, reason: WithheldReason) {
        self.key = key
        self.event = event
        self.reason = reason
    }
}

/// What the results page counts matches by (P3).
package enum SearchFacet: Sendable, Hashable {
    /// Matches in one conversation.
    case conversation(RoomId)
    /// Matches from one sender.
    case sender(UserId)
}

/// What reads the search file (`search-reader`), in one snapshot.
package protocol SearchIndexReading {
    /// One page of `request`, ranked by `use` under Most Relevant.
    func page(_ request: EngineRequest, use: UseFacts) throws(SearchReaderFailure) -> RankedPage
    /// Matches of `query` per conversation and per sender, for the tabs and filters (after the first page, P3).
    func counts(_ query: EngineQuery) throws(SearchReaderFailure) -> SearchCounts
    /// How many messages match `query`, counted up to `cap` (the tool's `total`, the results page's count line).
    func total(_ query: EngineQuery, upTo cap: Int) throws(SearchReaderFailure) -> SearchTotal
    /// Words of the index within the edit distance T1 allows of `typed`, most likely first (T1, T2), each with how many
    /// messages hold it and how far it is from `typed`, so the caller can rank and word its offer (spelling help, SP1
    /// to SP12).
    func corrections(of typed: UserText) throws(SearchReaderFailure) -> [SearchCorrection]
}

/// One word the index offers for a typed word.
package struct SearchCorrection: Sendable, Hashable {
    /// The word as the index holds it (an unmarked token of column `t`).
    package let word: UserText
    /// How many messages hold it, from the index's word list.
    package let messages: Int
    /// Its edit distance from the typed word, an adjacent swap counting one (T1).
    package let distance: Int

    /// A correction from its parts.
    package init(word: UserText, messages: Int, distance: Int) {
        self.word = word
        self.messages = messages
        self.distance = distance
    }
}

/// How many messages match a query, counted up to a cap.
package struct SearchTotal: Sendable, Equatable {
    /// The count, at most the cap.
    package let count: Int
    /// Whether `count` is every match (false when counting stopped at the cap).
    package let exact: Bool
    /// The counting statement's work.
    package let work: EnginePageWork

    /// A total from its parts.
    package init(count: Int, exact: Bool, work: EnginePageWork) {
        self.count = count
        self.exact = exact
        self.work = work
    }
}

/// Why the reader gave no answer.
package enum SearchReaderFailure: Error, Sendable, Equatable {
    /// The search file failed, and asking again may answer.
    case store(StoreFailure)
    /// A page of the search file failed its seal (`StoreFailure.io(code: 8202)`, `SQLITE_IOERR_DATA` from the sealed
    /// page layer): the file is damaged and is being rebuilt. The caller says so ("search is being rebuilt"), marks
    /// the rebuild and does not ask again; no partial list ever leaves the reader as if it were whole.
    case searchFileDamaged
    /// That part of the reader is not built yet; an empty answer would read as "nothing".
    case notBuilt(SearchReaderPart)
    /// The search was given up between two batches of its walk (a newer search replaced it, P4): nothing to show.
    case cancelled
}

extension SearchReaderFailure {
    /// The extended result code the sealed page layer reports for a page that fails its seal.
    package static var damagedPageCode: Int32 { 8202 }

    /// What a failure of the search file means to the reader: a damaged page, or a failure worth another try.
    package init(_ failure: StoreFailure) {
        if case .io(let code) = failure, code == Self.damagedPageCode {
            self = .searchFileDamaged
        } else {
            self = .store(failure)
        }
    }
}

/// A part of the reader that may not be built yet.
package enum SearchReaderPart: Sendable, Hashable {
    /// Corrections of typing mistakes (`search-corrections-suggestions`, T1, T2).
    case corrections
}

/// Matches per conversation and per sender, and what counting them cost.
package struct SearchCounts: Sendable, Equatable {
    /// The counts; a conversation or sender with no match is absent.
    package let counts: [SearchFacet: Int]
    /// The work: statement steps and page requests of the counting statement (no matches are scored).
    package let work: EnginePageWork

    /// Counts from their parts.
    package init(counts: [SearchFacet: Int], work: EnginePageWork) {
        self.counts = counts
        self.work = work
    }
}
