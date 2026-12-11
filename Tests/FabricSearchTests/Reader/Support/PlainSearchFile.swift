import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import Foundation
import Testing

@testable import FabricSearch
@testable import FabricSearchEngine

/// The search file's index on a plain (unsealed) file: `SearchFileModule`'s tables over the FTS5 bridge (the tokenizer
/// `fabric` and `fabric_instances`), rows written with `SearchTextColumns`, and the reader's statement. Sealing pages
/// is the file layer's (`search-sealed-pages`) and changes no statement here; opening the file attached to an account
/// store's connection, as the app will, is not proven by these tests.
final class PlainSearchFile: SearchMatchStore {
    /// The connection.
    let connection: SQLiteConnection
    /// The analyser documents are cut with.
    let analyzer: any SearchAnalyzing
    /// The next tie of each millisecond.
    private var ties: [Int64: Int64] = [:]

    /// A new file in the test's scratch folder, its documents cut by `analyzer`.
    init(named name: String = "search", analyzer: any SearchAnalyzing = StandInAnalyzer()) throws {
        self.analyzer = analyzer
        let folder = try TestScratch.newFolder(named: name)
        connection = try SQLiteConnection(path: folder.appending(path: "search.sqlite").path(percentEncoded: false), mode: .createIfMissing)
        try connection.registerFabricText()
        try connection.execute("PRAGMA journal_mode = WAL")
        for statement in SearchFileModule.creation {
            try connection.execute("\(statement)")
        }
    }

    deinit {
        connection.close()
    }

    // MARK: writing

    /// Indexes one message sent at `milliseconds`; returns its key.
    @discardableResult
    func add(
        _ text: String, at milliseconds: Int64, room: RoomId, sender: UserId, kinds: [SearchMessageKind] = [],
        thread: EventId? = nil, event: EventId? = nil
    ) throws -> SearchDocKey {
        let tie = ties[milliseconds, default: 0]
        ties[milliseconds] = tie + 1
        let key = SearchDocKey(rawValue: (milliseconds << 16) | tie)
        let record = SearchRecord(
            key: key, event: event ?? TestIDs.event("m\(key.rawValue)"), room: room, sender: sender, threadRoot: thread,
            kinds: SearchMessageKinds(kinds), contentVersion: [1], text: UserText(text))
        try write(record)
        return key
    }

    /// Writes `record` and its tokens, replacing what its key held (an edit re-indexes under the same key).
    func write(_ record: SearchRecord) throws {
        try remove(record.key)
        let tokens = analyzer.document(record.text)
        try run(
            "INSERT INTO search_record (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)",
            [
                .integer(record.key.rawValue), .text(record.event.rawValue), .text(record.room.rawValue), .text(record.sender.rawValue),
                record.threadRoot.map { .text($0.rawValue) } ?? .null, .integer(record.kinds.rawValue), .blob(record.contentVersion),
                .text(record.text.revealForDisplay()),
            ])
        var fields = [FieldToken.conversation(record.room), .sender(record.sender)] + record.kinds.kinds.map(FieldToken.kind)
        if let root = record.threadRoot {
            fields.append(.thread(root))
        } else if record.kinds.contains(.thread) {
            // A message with replies is in its own thread (Q table 2.3's `is:thread`), as the yardstick's file writes it.
            fields.append(.thread(record.event))
        }
        try run(
            "INSERT INTO search_text (rowid, t, f) VALUES (?, ?, ?)",
            [.integer(record.key.rawValue), .text(try SearchTextColumns.text(tokens)), .text(SearchTextColumns.fields(fields))])
    }

    /// Removes the record and tokens of `key`, if any (a redaction).
    func remove(_ key: SearchDocKey) throws {
        try run("DELETE FROM search_text WHERE rowid = ?", [.integer(key.rawValue)])
        try run("DELETE FROM search_record WHERE doc_id = ?", [.integer(key.rawValue)])
    }

    /// Fills the file with `count` generated messages, one every `spacing` milliseconds back from `newest`, inside
    /// SQLite so a hundred thousand take about a second: 200 conversations, 500 senders, "the" in two messages of
    /// five, a reaction on one in 23, and two words of a small vocabulary each.
    func fill(count: Int, newest: Int64, spacing: Int64, withReactions: Bool = true) throws {
        try connection.execute("BEGIN")
        try run(
            """
            WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < ? - 1)
            INSERT INTO search_record (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis)
            SELECT (? - i * ?) << 16, '$f' || i, '!r' || (i % 200) || ':fabric.test', '@u' || (i % 500) || ':fabric.test', NULL,
              CASE WHEN i % 23 = 0 AND ? THEN 8 ELSE 0 END, x'01',
              CASE WHEN i % 5 < 2 THEN 'the ' ELSE '' END || 'alpha' || (i % 97) || ' beta' || (i % 1009), 0
            FROM n
            """, [.integer(Int64(count)), .integer(newest), .integer(spacing), .integer(withReactions ? 1 : 0)])
        try run(
            """
            INSERT INTO search_text (rowid, t, f)
            SELECT doc_id, replace(text, ' ', char(31)), 'c:' || room_id || char(31) || 's:' || sender_id || CASE WHEN kinds & 8 THEN char(31) || 'k:3' ELSE '' END
            FROM search_record WHERE event_id GLOB '$f*'
            """)
        try connection.execute("COMMIT")
    }

    /// Runs `body` in one transaction, so a thousand adds commit once.
    func transaction(_ body: () throws -> Void) throws {
        try connection.execute("BEGIN")
        do {
            try body()
            try connection.execute("COMMIT")
        } catch {
            try? connection.execute("ROLLBACK")
            throw error
        }
    }

    /// The record of `key`.
    func record(_ key: SearchDocKey) throws -> SearchRecord? {
        try records([key]).first
    }

    /// Runs one statement to its end.
    func run(_ sql: String, _ values: [SQLiteValue] = []) throws {
        let statement = try connection.prepared(sql)
        defer { try? statement.reset() }
        for (index, value) in values.enumerated() {
            try statement.bind(value, at: Int32(index + 1))
        }
        while try statement.step() == .row {}
    }

    // MARK: SearchMatchStore

    func matches(_ probe: MatchProbe) throws(StoreFailure) -> MatchBatch {
        let order = probe.newestFirst ? "DESC" : "ASC"
        let found = try rows(
            """
            SELECT search_text.rowid, fabric_instances(search_text), search_record.room_id, search_record.sender_id, search_record.kinds
            FROM search_text LEFT JOIN search_record ON search_record.doc_id = search_text.rowid
            WHERE search_text MATCH ? AND search_text.rowid BETWEEN ? AND ? ORDER BY search_text.rowid \(order) LIMIT ?
            """,
            [.text(probe.plan.expression), .integer(probe.lowest.rawValue), .integer(probe.highest.rawValue), .integer(Int64(probe.limit))])
        var matched: [MatchedRow] = []
        var orphans: [SearchDocKey] = []
        for row in found {
            guard case .integer(let key) = row[0] else {
                throw .corrupt
            }
            guard case .text(let room) = row[2], case .text(let sender) = row[3], case .integer(let kinds) = row[4] else {
                orphans.append(SearchDocKey(rawValue: key))
                continue
            }
            let blob: [UInt8] = if case .blob(let bytes) = row[1] { bytes } else { [] }
            guard let roomID = try? RoomId(room), let senderID = try? UserId(sender), let instances = try? MatchInstances(blob: blob) else {
                throw .corrupt
            }
            matched.append(
                MatchedRow(
                    key: SearchDocKey(rawValue: key), room: roomID, sender: senderID, kinds: SearchMessageKinds(rawValue: kinds),
                    instances: probe.plan.instances(instances)))
        }
        return MatchBatch(rows: matched, orphans: orphans)
    }

    func facets(_ probe: MatchProbe) throws(StoreFailure) -> [FacetCount] {
        try rows(
            """
            SELECT search_record.room_id, search_record.sender_id, count(*)
            FROM search_text JOIN search_record ON search_record.doc_id = search_text.rowid
            WHERE search_text MATCH ? AND search_text.rowid BETWEEN ? AND ? GROUP BY 1, 2
            """,
            [.text(probe.plan.expression), .integer(probe.lowest.rawValue), .integer(probe.highest.rawValue)]
        ).compactMap { row in
            guard case .text(let room) = row[0], case .text(let sender) = row[1], case .integer(let count) = row[2],
                let roomID = try? RoomId(room), let senderID = try? UserId(sender)
            else {
                return nil
            }
            return FacetCount(room: roomID, sender: senderID, count: Int(count))
        }
    }

    func count(_ probe: MatchProbe) throws(StoreFailure) -> Int {
        let found = try rows(
            """
            SELECT count(*) FROM (SELECT rowid FROM search_text WHERE search_text MATCH ? AND rowid BETWEEN ? AND ? LIMIT ?)
            """,
            [.text(probe.plan.expression), .integer(probe.lowest.rawValue), .integer(probe.highest.rawValue), .integer(Int64(probe.limit))])
        guard case .integer(let count) = found.first?.first else {
            throw .corrupt
        }
        return Int(count)
    }

    func threadRoots(writtenBy sender: UserId) throws(StoreFailure) -> Set<EventId> {
        let found = try rows(
            """
            SELECT DISTINCT coalesce(search_record.thread_root_id, CASE WHEN search_record.kinds & 32 THEN search_record.event_id END)
            FROM search_text JOIN search_record ON search_record.doc_id = search_text.rowid
            WHERE search_text MATCH ?
            """,
            [.text("f : " + SearchTextColumns.quoted(FieldToken.sender(sender).stored))])
        return Set(found.compactMap { row in if case .text(let id) = row[0] { try? EventId(id) } else { nil } })
    }

    func records(_ keys: [SearchDocKey]) throws(StoreFailure) -> [SearchRecord] {
        var records: [SearchRecord] = []
        for key in keys {
            let found = try rows(
                "SELECT event_id, room_id, sender_id, thread_root_id, kinds, content_version, text FROM search_record WHERE doc_id = ?",
                [.integer(key.rawValue)])
            guard let row = found.first else {
                continue
            }
            guard case .text(let event) = row[0], case .text(let room) = row[1], case .text(let sender) = row[2],
                case .integer(let kinds) = row[4], case .blob(let version) = row[5], case .text(let text) = row[6],
                let eventID = try? EventId(event), let roomID = try? RoomId(room), let senderID = try? UserId(sender)
            else {
                throw .corrupt
            }
            let root: EventId? = if case .text(let value) = row[3] { try? EventId(value) } else { nil }
            records.append(
                SearchRecord(
                    key: key, event: eventID, room: roomID, sender: senderID, threadRoot: root, kinds: SearchMessageKinds(rawValue: kinds),
                    contentVersion: version, text: UserText(text)))
        }
        return records
    }

    var work: SearchFileWork {
        SearchFileWork(statementSteps: connection.virtualMachineSteps, pageRequests: connection.pageRequests)
    }

    /// Every row of a statement.
    private func rows(_ sql: String, _ values: [SQLiteValue]) throws(StoreFailure) -> [[SQLiteValue]] {
        do {
            let statement = try connection.prepared(sql)
            defer { try? statement.reset() }
            for (index, value) in values.enumerated() {
                try statement.bind(value, at: Int32(index + 1))
            }
            var rows: [[SQLiteValue]] = []
            while try statement.step() == .row {
                rows.append((0..<statement.columnCount).map { statement.column(at: $0) })
            }
            return rows
        } catch {
            Issue.record("the plain search file failed: \(error)")
            throw .corrupt
        }
    }
}
