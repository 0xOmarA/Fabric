package import FabricCore
package import FabricStore

/// The search file as the reader reads it in production: the account store's read transaction with `search.sqlite`
/// attached as `search` (`SearchFileAttachment.schema`, the `fabric` tokenizer and `fabric_instances` registered on the
/// connection), so one snapshot holds both files. The reader reads the search file first and vouches from the store
/// after, which keeps every hit's check on a store snapshot no older than the one the file was read under.
///
/// ```swift
/// try readers.read { snapshot throws(StoreFailure) in
///     try reader.page(request, use: facts, store: snapshot, authority: snapshot)
/// }
/// ```
extension ReadTransaction: SearchMatchStore {
    /// The matching rows of the probe, with their records' facts and their instances.
    package func matches(_ probe: MatchProbe) throws(StoreFailure) -> MatchBatch {
        if probe.plan.mentionsMe {
            guard let mentions = probe.mentions else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "missing mention evidence for search"))
            }
            return try mentionMatches(probe, using: mentions)
        }
        let checksIdentifiers = !probe.plan.identifierGroups.isEmpty
        let limit = checksIdentifiers ? min(256, probe.limit) : probe.limit
        var lowest = probe.lowest.rawValue
        var highest = probe.highest.rawValue
        var matched: [MatchedRow] = []
        var orphans: [SearchDocKey] = []
        while lowest <= highest && matched.count + orphans.count < probe.limit && !Task.isCancelled {
            let bindings = Parameters(probe.plan.expression, lowest, highest, Int64(limit), Int64(checksIdentifiers ? 1 : 0))
            let rows = try query(probe.newestFirst ? SearchFileMatchQuery.newestFirst : .oldestFirst, bindings)
            for row in rows {
                let key = SearchDocKey(rawValue: row.key)
                if let room = row.room, let sender = row.sender, let kinds = row.kinds {
                    guard let roomID = try? RoomId(room), let senderID = try? UserId(sender), let raw = try? MatchInstances(blob: row.instances)
                    else {
                        throw .corrupt
                    }
                    let rowKinds = SearchMessageKinds(rawValue: kinds)
                    if let instances = probe.plan.checkedInstances(raw, text: row.text, kinds: rowKinds) {
                        matched.append(MatchedRow(key: key, room: roomID, sender: senderID, kinds: rowKinds, instances: instances))
                    }
                } else {
                    orphans.append(key)
                }
                if matched.count + orphans.count == probe.limit { break }
            }
            guard checksIdentifiers, rows.count == limit, let last = rows.last else { break }
            if probe.newestFirst {
                highest = last.key - 1
            } else {
                guard last.key < .max else { break }
                lowest = last.key + 1
            }
        }
        return MatchBatch(rows: matched, orphans: orphans)
    }

    /// The matches of the probe per conversation and sender pair.
    package func facets(_ probe: MatchProbe) throws(StoreFailure) -> [FacetCount] {
        if probe.plan.mentionsMe || !probe.plan.identifierGroups.isEmpty {
            return try checkedFacets(probe)
        }
        return try query(SearchFileFacetQuery.pairs, Parameters(probe.plan.expression, probe.lowest.rawValue, probe.highest.rawValue)).compactMap { row in
            guard let room = try? RoomId(row.room), let sender = try? UserId(row.sender) else {
                return nil
            }
            return FacetCount(room: room, sender: sender, count: Int(row.count))
        }
    }

    /// The matches of the probe, counted up to its limit.
    package func count(_ probe: MatchProbe) throws(StoreFailure) -> Int {
        if probe.plan.mentionsMe || !probe.plan.identifierGroups.isEmpty {
            return try matches(probe).rows.count
        }
        let counted = try query(
            SearchFileCountQuery.upToLimit, Parameters(probe.plan.expression, probe.lowest.rawValue, probe.highest.rawValue, Int64(probe.limit)))
        return Int(counted.first ?? 0)
    }

    /// Aggregates verified matches in batches after applying the query's account or identifier checks.
    private func checkedFacets(_ probe: MatchProbe) throws(StoreFailure) -> [FacetCount] {
        var counts: [RoomId: [UserId: Int]] = [:]
        var high = probe.highest
        while high >= probe.lowest {
            let batch = MatchProbe(plan: probe.plan, lowest: probe.lowest, highest: high, newestFirst: true, limit: 256, mentions: probe.mentions)
            let found = try matches(batch)
            for row in found.rows {
                counts[row.room, default: [:]][row.sender, default: 0] += 1
            }
            guard found.examined == batch.limit, let last = found.lastKey(newestFirst: true) else { break }
            high = SearchDocKey(rawValue: last.rawValue - 1)
        }
        return counts.flatMap { room, senders in
            senders.map { sender, count in FacetCount(room: room, sender: sender, count: count) }
        }
    }

    /// The roots of the threads `sender` wrote in.
    package func threadRoots(writtenBy sender: UserId) throws(StoreFailure) -> Set<EventId> {
        let roots = try query(SearchFileThreadRootsQuery.ofSender, "f : " + SearchTextColumns.quoted(FieldToken.sender(sender).stored))
        return Set(roots.compactMap { try? EventId($0) })
    }

    /// The records of `keys`, one point read each.
    package func records(_ keys: [SearchDocKey]) throws(StoreFailure) -> [SearchRecord] {
        var records: [SearchRecord] = []
        for key in keys {
            guard let row = try query(SearchFileRecordQuery.byKey, key.rawValue).first else {
                continue
            }
            guard let event = try? EventId(row.event), let room = try? RoomId(row.room), let sender = try? UserId(row.sender) else {
                throw .corrupt
            }
            let root: EventId? = row.threadRoot.flatMap { try? EventId($0) }
            records.append(
                SearchRecord(
                    key: key, event: event, room: room, sender: sender, threadRoot: root, kinds: SearchMessageKinds(rawValue: row.kinds),
                    contentVersion: row.contentVersion, text: UserText(row.text)))
        }
        return records
    }

    /// The snapshot's statement steps and page requests, the search file's and the store's alike (one connection).
    package var work: SearchFileWork {
        SearchFileWork(statementSteps: statementSteps, pageRequests: pageRequests)
    }
}

/// The account store vouching for the search file's hits from the same snapshot the file was read in.
extension ReadTransaction: SearchAuthority {
    /// The account store's word on each record, in the same snapshot (`StoreSearchAuthority`).
    package func standing(of records: [SearchRecord]) throws(StoreFailure) -> AuthorityAnswer {
        try StoreSearchAuthority.standing(of: records, in: self)
    }
}

/// One matching row of `search_text` with its record's facts (absent when the record is missing).
struct SearchFileMatchRow: SQLRowDecodable, Sendable {
    /// The document key.
    let key: Int64
    /// `fabric_instances(search_text)`.
    let instances: [UInt8]
    /// The record's conversation.
    let room: String?
    /// The record's sender.
    let sender: String?
    /// The record's kinds.
    let kinds: Int64?

    /// The body when the probe needs to verify identifier boundaries.
    let text: String?

    /// Decodes `rowid, instances, room_id, sender_id, kinds, text`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.int64(0)
        instances = try row.optionalBlob(1) ?? []
        room = try row.optionalText(2)
        sender = try row.optionalText(3)
        kinds = try row.optionalInt64(4)
        text = try row.optionalText(5)
    }
}

/// Reads matching rows of the search file in key order.
enum SearchFileMatchQuery: StoreQuery {
    /// Newest first.
    case newestFirst
    /// Oldest first.
    case oldestFirst

    /// The MATCH expression, the lowest and highest keys, the limit, and whether to read text.
    typealias Bindings = Parameters<String, Int64, Int64, Int64, Int64>
    /// One row.
    typealias Row = SearchFileMatchRow

    /// The SQL: FTS5 walks its rowid order between the keys and stops at the limit.
    var sql: StaticString {
        switch self {
        case .newestFirst:
            """
            SELECT search_text.rowid, fabric_instances(search_text), r.room_id, r.sender_id, r.kinds, CASE WHEN ?5 = 1 THEN r.text END
            FROM search.search_text LEFT JOIN search.search_record AS r ON r.doc_id = search_text.rowid
            WHERE search_text MATCH ?1 AND search_text.rowid BETWEEN ?2 AND ?3 ORDER BY search_text.rowid DESC LIMIT ?4
            """
        case .oldestFirst:
            """
            SELECT search_text.rowid, fabric_instances(search_text), r.room_id, r.sender_id, r.kinds, CASE WHEN ?5 = 1 THEN r.text END
            FROM search.search_text LEFT JOIN search.search_record AS r ON r.doc_id = search_text.rowid
            WHERE search_text MATCH ?1 AND search_text.rowid BETWEEN ?2 AND ?3 ORDER BY search_text.rowid ASC LIMIT ?4
            """
        }
    }
    /// The search file's tables.
    var module: SchemaModuleID { .searchFile }
    /// Every page's walk.
    var heat: StatementHeat { .hot }
}

/// Matches per conversation and sender pair.
struct SearchFileFacetRow: SQLRowDecodable, Sendable {
    /// The conversation.
    let room: String
    /// The sender.
    let sender: String
    /// The matches.
    let count: Int64

    /// Decodes `room_id, sender_id, count`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        room = try row.text(0)
        sender = try row.text(1)
        count = try row.int64(2)
    }
}

/// Counts matches per conversation and sender pair.
enum SearchFileFacetQuery: StoreQuery {
    /// Every pair.
    case pairs

    /// The MATCH expression, the lowest and highest keys.
    typealias Bindings = Parameters<String, Int64, Int64>
    /// One pair.
    typealias Row = SearchFileFacetRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT r.room_id, r.sender_id, count(*)
        FROM search.search_text JOIN search.search_record AS r ON r.doc_id = search_text.rowid
        WHERE search_text MATCH ?1 AND search_text.rowid BETWEEN ?2 AND ?3 GROUP BY r.room_id, r.sender_id
        """
    }
    /// The search file's tables.
    var module: SchemaModuleID { .searchFile }
    /// After a first page, for the filters.
    var heat: StatementHeat { .ordinary }
}

/// Counts matches up to a limit.
enum SearchFileCountQuery: StoreQuery {
    /// Up to the limit.
    case upToLimit

    /// The MATCH expression, the lowest and highest keys, the limit.
    typealias Bindings = Parameters<String, Int64, Int64, Int64>
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        """
        SELECT count(*) FROM (
          SELECT rowid FROM search.search_text WHERE search_text MATCH ?1 AND rowid BETWEEN ?2 AND ?3 LIMIT ?4
        )
        """
    }
    /// The search file's tables.
    var module: SchemaModuleID { .searchFile }
    /// Once per search, for the count line.
    var heat: StatementHeat { .ordinary }
}

/// Reads the roots of the threads a sender wrote in, through the sender's field token.
enum SearchFileThreadRootsQuery: StoreQuery {
    /// By sender token.
    case ofSender

    /// The MATCH expression of the sender's field token.
    typealias Bindings = String
    /// A root's event ID.
    typealias Row = String

    /// The SQL: each reply's root, and each message that has replies as its own root.
    var sql: StaticString {
        """
        SELECT root FROM (
          SELECT DISTINCT coalesce(r.thread_root_id, CASE WHEN r.kinds & 32 THEN r.event_id END) AS root
          FROM search.search_text JOIN search.search_record AS r ON r.doc_id = search_text.rowid
          WHERE search_text MATCH ?1
        ) WHERE root IS NOT NULL
        """
    }
    /// The search file's tables.
    var module: SchemaModuleID { .searchFile }
    /// Once per person of a query's `with:`.
    var heat: StatementHeat { .ordinary }
}

/// One record of the search file.
struct SearchFileRecordRow: SQLRowDecodable, Sendable {
    /// The event.
    let event: String
    /// The conversation.
    let room: String
    /// The sender.
    let sender: String
    /// The thread root, if any.
    let threadRoot: String?
    /// The kinds.
    let kinds: Int64
    /// The content version.
    let contentVersion: [UInt8]
    /// The text.
    let text: String

    /// Decodes `event_id, room_id, sender_id, thread_root_id, kinds, content_version, text`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        event = try row.text(0)
        room = try row.text(1)
        sender = try row.text(2)
        threadRoot = try row.optionalText(3)
        kinds = try row.int64(4)
        contentVersion = try row.blob(5)
        text = try row.text(6)
    }
}

/// Reads one record by its key.
enum SearchFileRecordQuery: StoreQuery {
    /// By document key.
    case byKey

    /// The key.
    typealias Bindings = Int64
    /// The record.
    typealias Row = SearchFileRecordRow

    /// The SQL.
    var sql: StaticString {
        "SELECT event_id, room_id, sender_id, thread_root_id, kinds, content_version, text FROM search.search_record WHERE doc_id = ?"
    }
    /// The search file's tables.
    var module: SchemaModuleID { .searchFile }
    /// Once per hit of every page.
    var heat: StatementHeat { .hot }
}
