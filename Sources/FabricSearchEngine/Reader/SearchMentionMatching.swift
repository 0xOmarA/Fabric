package import FabricCore
package import FabricStore

/// Account evidence for a mentions filter. The reader applies it inside the same snapshot as its key walk.
package protocol SearchMentionMatching: Sendable {
    /// The bounded JSON list of event IDs the Mentions tab still holds.
    var highlightIDs: String { get }
    /// Document keys strictly below this bound may use the older body match.
    var olderThan: Int64 { get }
    /// Whether a retained event can use the older body match as well as an evicted one.
    var ledgerIsFull: Bool { get }
    /// The signed-in user, whose own messages cannot highlight.
    var account: UserId { get }

    /// Applies the account's evidence to a candidate outside the ledger.
    func match(_ candidate: SearchMentionCandidate, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> SearchMentionMatch
}

/// A search record outside the retained highlight IDs.
package struct SearchMentionCandidate: Sendable {
    /// The record's room.
    package let room: RoomId
    /// The record's sender.
    package let sender: UserId
    /// The retained event, when still available.
    package let event: SearchMentionEvent?
    /// The retained body, present only where the older fallback is allowed.
    package let olderBody: String?
}

/// The columns the shared highlight rule reads from a retained event.
package struct SearchMentionEvent: Sendable {
    /// The event's integer.
    package let nid: Int64
    /// Its envelope type.
    package let type: String
    /// How far its envelope decoded.
    package let decode: DecodeOutcome
    /// Whether it has been redacted.
    package let redaction: RedactionState
    /// The envelope bytes.
    package let raw: [UInt8]

    /// Decodes the event at the candidate row's trailing columns after its body.
    init?(row: borrowing RowCursor) throws(StoreFailure) {
        guard try row.optionalInt64(7) != nil else {
            return nil
        }
        nid = try row.int64(7)
        type = try row.text(8)
        decode = try row.code(DecodeOutcome.self, 9)
        redaction = try row.code(RedactionState.self, 10)
        raw = try row.blob(11)
    }
}

/// Why a row satisfies the mentions filter.
package enum SearchMentionMatch: Sendable, Equatable {
    /// The row does not satisfy the filter.
    case absent
    /// The ledger or the retained event confirms the match.
    case exact
    /// Only the older retained body supports the match.
    case older
}

extension ReadTransaction {
    /// Walks bounded batches until the page has enough actual mention matches. The raw candidate key advances even
    /// when none of the candidates in a batch satisfies the shared rule.
    func mentionMatches(_ probe: MatchProbe, using mentions: any SearchMentionMatching) throws(StoreFailure) -> MatchBatch {
        var lowest = probe.lowest.rawValue
        var highest = probe.highest.rawValue
        var matches: [MatchedRow] = []
        let statement = SearchMentionCandidatesQuery(text: !probe.plan.expression.isEmpty && !probe.plan.onlyExclusions, newest: probe.newestFirst)
        while lowest <= highest && matches.count < probe.limit {
            if Task.isCancelled {
                break
            }
            let limit = min(256, max(64, probe.limit - matches.count))
            let bindings = Parameters(probe.plan.expression, lowest, highest, Int64(limit), mentions.highlightIDs,
                mentions.olderThan, Int64(mentions.ledgerIsFull ? 1 : 0), mentions.account.rawValue)
            let rows = try query(statement, bindings)
            for row in rows {
                guard let room = try? RoomId(row.room), let sender = try? UserId(row.sender) else {
                    throw .corrupt
                }
                let match: SearchMentionMatch
                if row.ledger {
                    match = .exact
                } else {
                    let candidate = SearchMentionCandidate(room: room, sender: sender, event: row.event, olderBody: row.olderBody)
                    match = try mentions.match(candidate, in: self)
                }
                guard match != .absent else {
                    continue
                }
                let instances: [PhraseInstance]
                if statement.text {
                    guard let decoded = try? MatchInstances(blob: row.instances) else {
                        throw .corrupt
                    }
                    instances = probe.plan.instances(decoded)
                } else {
                    instances = []
                }
                matches.append(
                    MatchedRow(key: SearchDocKey(rawValue: row.key), room: room, sender: sender, kinds: SearchMessageKinds(rawValue: row.kinds),
                        instances: instances, olderMention: match == .older))
                if matches.count == probe.limit {
                    break
                }
            }
            guard rows.count == limit, let last = rows.last else {
                break
            }
            if probe.newestFirst {
                highest = last.key - 1
            } else {
                guard last.key < .max else {
                    break
                }
                lowest = last.key + 1
            }
        }
        return MatchBatch(rows: matches, orphans: [])
    }

    /// Counts mention matches in fixed-size batches and groups them without retaining individual matches.
    func mentionFacets(_ probe: MatchProbe, using mentions: any SearchMentionMatching) throws(StoreFailure) -> [FacetCount] {
        var counts: [RoomId: [UserId: Int]] = [:]
        var high = probe.highest
        while high >= probe.lowest {
            let batch = MatchProbe(plan: probe.plan, lowest: probe.lowest, highest: high, newestFirst: true, limit: 256, mentions: mentions)
            let found = try mentionMatches(batch, using: mentions)
            for row in found.rows {
                counts[row.room, default: [:]][row.sender, default: 0] += 1
            }
            guard found.rows.count == batch.limit, let last = found.rows.last else {
                break
            }
            high = SearchDocKey(rawValue: last.key.rawValue - 1)
        }
        return counts.flatMap { room, senders in
            senders.map { sender, count in FacetCount(room: room, sender: sender, count: count) }
        }
    }
}

/// A bounded walk of records that have ledger evidence, a held event, or a body eligible for the older match.
/// Event bytes are never read for records already confirmed by the ledger.
private struct SearchMentionCandidatesQuery: StoreQuery {
    /// Whether an FTS expression constrains the walk.
    let text: Bool
    /// Whether to walk the keys in descending order.
    let newest: Bool

    /// The expression, bounds, batch limit, ledger IDs, older bound, older fallback flag, and own ID.
    typealias Bindings = Parameters<String, Int64, Int64, Int64, String, Int64, Int64, String>
    /// One candidate.
    typealias Row = SearchMentionCandidateRow

    /// The search file's tables and the account store's event ledger.
    var module: SchemaModuleID { .searchFile }
    /// The query runs for each batch in a page.
    var heat: StatementHeat { .hot }

    /// The query for the requested direction and whether it joins the FTS matches.
    var sql: StaticString {
        switch (text, newest) {
        case (true, true):
            """
            WITH ledger(event_id) AS MATERIALIZED (SELECT value FROM json_each(?5))
            SELECT r.doc_id, fabric_instances(search_text), r.room_id, r.sender_id, r.kinds, l.event_id IS NOT NULL,
              CASE WHEN r.doc_id < ?6 AND (?7 = 1 OR e.event_nid IS NULL) AND l.event_id IS NULL THEN r.text END,
              e.event_nid, e.type, e.decode, e.redaction, e.raw
            FROM search.search_text JOIN search.search_record r ON r.doc_id = search_text.rowid
            LEFT JOIN ledger l ON l.event_id = r.event_id
            LEFT JOIN event_ref ref ON l.event_id IS NULL AND ref.event_id = r.event_id
            LEFT JOIN event e ON e.event_nid = ref.event_nid
            WHERE search_text MATCH ?1 AND search_text.rowid BETWEEN ?2 AND ?3 AND r.sender_id <> ?8
              AND (l.event_id IS NOT NULL OR e.event_nid IS NOT NULL OR r.doc_id < ?6)
            ORDER BY search_text.rowid DESC LIMIT ?4
            """
        case (true, false):
            """
            WITH ledger(event_id) AS MATERIALIZED (SELECT value FROM json_each(?5))
            SELECT r.doc_id, fabric_instances(search_text), r.room_id, r.sender_id, r.kinds, l.event_id IS NOT NULL,
              CASE WHEN r.doc_id < ?6 AND (?7 = 1 OR e.event_nid IS NULL) AND l.event_id IS NULL THEN r.text END,
              e.event_nid, e.type, e.decode, e.redaction, e.raw
            FROM search.search_text JOIN search.search_record r ON r.doc_id = search_text.rowid
            LEFT JOIN ledger l ON l.event_id = r.event_id
            LEFT JOIN event_ref ref ON l.event_id IS NULL AND ref.event_id = r.event_id
            LEFT JOIN event e ON e.event_nid = ref.event_nid
            WHERE search_text MATCH ?1 AND search_text.rowid BETWEEN ?2 AND ?3 AND r.sender_id <> ?8
              AND (l.event_id IS NOT NULL OR e.event_nid IS NOT NULL OR r.doc_id < ?6)
            ORDER BY search_text.rowid ASC LIMIT ?4
            """
        case (false, true):
            """
            WITH ledger(event_id) AS MATERIALIZED (SELECT value FROM json_each(?5))
            SELECT r.doc_id, NULL, r.room_id, r.sender_id, r.kinds, l.event_id IS NOT NULL,
              CASE WHEN r.doc_id < ?6 AND (?7 = 1 OR e.event_nid IS NULL) AND l.event_id IS NULL THEN r.text END,
              e.event_nid, e.type, e.decode, e.redaction, e.raw
            FROM search.search_record r
            LEFT JOIN ledger l ON l.event_id = r.event_id
            LEFT JOIN event_ref ref ON l.event_id IS NULL AND ref.event_id = r.event_id
            LEFT JOIN event e ON e.event_nid = ref.event_nid
            WHERE (?1 = '' OR NOT EXISTS (
              SELECT 1 FROM search.search_text WHERE search_text MATCH ?1 AND rowid = r.doc_id
            )) AND r.doc_id BETWEEN ?2 AND ?3 AND r.sender_id <> ?8
              AND (l.event_id IS NOT NULL OR e.event_nid IS NOT NULL OR r.doc_id < ?6)
            ORDER BY r.doc_id DESC LIMIT ?4
            """
        case (false, false):
            """
            WITH ledger(event_id) AS MATERIALIZED (SELECT value FROM json_each(?5))
            SELECT r.doc_id, NULL, r.room_id, r.sender_id, r.kinds, l.event_id IS NOT NULL,
              CASE WHEN r.doc_id < ?6 AND (?7 = 1 OR e.event_nid IS NULL) AND l.event_id IS NULL THEN r.text END,
              e.event_nid, e.type, e.decode, e.redaction, e.raw
            FROM search.search_record r
            LEFT JOIN ledger l ON l.event_id = r.event_id
            LEFT JOIN event_ref ref ON l.event_id IS NULL AND ref.event_id = r.event_id
            LEFT JOIN event e ON e.event_nid = ref.event_nid
            WHERE (?1 = '' OR NOT EXISTS (
              SELECT 1 FROM search.search_text WHERE search_text MATCH ?1 AND rowid = r.doc_id
            )) AND r.doc_id BETWEEN ?2 AND ?3 AND r.sender_id <> ?8
              AND (l.event_id IS NOT NULL OR e.event_nid IS NOT NULL OR r.doc_id < ?6)
            ORDER BY r.doc_id ASC LIMIT ?4
            """
        }
    }
}

/// The projected columns of one candidate.
private struct SearchMentionCandidateRow: SQLRowDecodable, Sendable {
    /// Document key in the search file.
    let key: Int64
    /// FTS phrase instances, empty on a filter-only walk.
    let instances: [UInt8]
    /// The conversation's ID.
    let room: String
    /// The sender's ID.
    let sender: String
    /// The record's message kinds.
    let kinds: Int64
    /// Whether the Mentions tab already holds the event.
    let ledger: Bool
    /// The text where the cutoffs permit looking at it.
    let olderBody: String?
    /// The event when still stored and absent from the ledger.
    let event: SearchMentionEvent?

    /// Decodes the candidate projection.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.int64(0)
        instances = try row.optionalBlob(1) ?? []
        room = try row.text(2)
        sender = try row.text(3)
        kinds = try row.int64(4)
        ledger = try row.int64(5) != 0
        olderBody = try row.optionalText(6)
        event = try SearchMentionEvent(row: row)
    }
}
