import FabricCore
import FabricSQLite
import FabricStore
import FabricTestScratch
import Foundation
import Testing

@testable import FabricSearch

/// A plain (unsealed) SQLite file in the search file's shape, standing in for `search.sqlite` until the FTS5 bridge
/// and the sealed-page layer land: `search_record` exactly as `SearchFileModule` creates it, and `search_text` with
/// the same columns, options and token spellings, cut by SQLite's own tokenizer with every character but white
/// space a token character (the `fabric` tokenizer does not exist yet).
///
/// Two differences from the bridge, both inside this file only. SQLite's tokenizer cannot put two tokens at one
/// position, so a row's words fill `t` in order and its other spellings follow them: MATCH, phrases and beginnings
/// select the same rows, but FTS5's positions of the other spellings are not the words'. So this file reports a
/// row's instances (`xInst`) from the row's tokens kept in `standin_tokens`, as the bridge's instance function
/// will from the index: same phrases, same positions, one more statement per row in the counted work.
final class PlainSearchFile: SearchMatchStore {
    /// The connection.
    let connection: SQLiteConnection
    /// The analyser documents are cut with.
    let analyzer = StandInAnalyzer()
    /// The next tie of each millisecond.
    private var ties: [Int64: Int64] = [:]

    /// A new file in the test's scratch folder.
    init(named name: String = "search") throws {
        let folder = try TestScratch.newFolder(named: name)
        connection = try SQLiteConnection(path: folder.appending(path: "search.sqlite").path(percentEncoded: false), mode: .createIfMissing)
        try connection.execute("PRAGMA journal_mode = WAL")
        try connection.execute("\(SearchFileModule.creation[0])")
        try connection.execute("\(SearchFileModule.creation[1])")
        try connection.execute(
            """
            CREATE VIRTUAL TABLE search_text USING fts5(
              t, f, content='', contentless_delete=1, detail=full,
              tokenize="unicode61 remove_diacritics 0 categories 'L* M* N* P* S* Cc Co'", prefix='3'
            )
            """)
        try connection.execute("CREATE TABLE standin_tokens (doc_id INTEGER PRIMARY KEY, tokens TEXT NOT NULL) STRICT")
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
        let words = tokens.filter { $0.mark == .word }.map(\.stored)
        let others = tokens.filter { $0.mark != .word }.map(\.stored)
        var fields = [FieldToken.conversation(record.room), .sender(record.sender)] + record.kinds.kinds.map(FieldToken.kind)
        if let root = record.threadRoot {
            fields.append(.thread(root))
        }
        try run(
            "INSERT INTO search_text (rowid, t, f) VALUES (?, ?, ?)",
            [.integer(record.key.rawValue), .text((words + others).joined(separator: " ")), .text(fields.map(\.stored).joined(separator: " "))])
        try run("INSERT INTO standin_tokens (doc_id, tokens) VALUES (?, ?)", [.integer(record.key.rawValue), .text(Self.encode(tokens))])
    }

    /// Removes the record and tokens of `key`, if any (a redaction).
    func remove(_ key: SearchDocKey) throws {
        try run("DELETE FROM search_text WHERE rowid = ?", [.integer(key.rawValue)])
        try run("DELETE FROM search_record WHERE doc_id = ?", [.integer(key.rawValue)])
        try run("DELETE FROM standin_tokens WHERE doc_id = ?", [.integer(key.rawValue)])
    }

    /// Fills the file with `count` generated messages, one every `spacing` milliseconds back from `newest`, inside
    /// SQLite so a hundred thousand take about a second: 200 conversations, 500 senders, "the" in two messages of
    /// five, a reaction on one in 23, and two words of a small vocabulary each.
    func fill(count: Int, newest: Int64, spacing: Int64) throws {
        try connection.execute("BEGIN")
        try run(
            """
            WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < ? - 1)
            INSERT INTO search_record (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis)
            SELECT (? - i * ?) << 16, '$f' || i, '!r' || (i % 200) || ':fabric.test', '@u' || (i % 500) || ':fabric.test', NULL,
              CASE WHEN i % 23 = 0 THEN 8 ELSE 0 END, x'01',
              CASE WHEN i % 5 < 2 THEN 'the ' ELSE '' END || 'alpha' || (i % 97) || ' beta' || (i % 1009), 0
            FROM n
            """, [.integer(Int64(count)), .integer(newest), .integer(spacing)])
        try run(
            """
            INSERT INTO search_text (rowid, t, f)
            SELECT doc_id, text, 'c:' || room_id || ' s:' || sender_id || CASE WHEN kinds & 8 THEN ' k:3' ELSE '' END
            FROM search_record WHERE event_id GLOB '$f*'
            """)
        try run("INSERT INTO standin_tokens (doc_id, tokens) SELECT doc_id, replace(text, ' ', char(10)) FROM search_record WHERE event_id GLOB '$f*'")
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
        let keys = try rows(
            "SELECT rowid FROM search_text WHERE search_text MATCH ? AND rowid BETWEEN ? AND ? ORDER BY rowid \(order) LIMIT ?",
            [.text(probe.plan.expression), .integer(probe.lowest.rawValue), .integer(probe.highest.rawValue), .integer(Int64(probe.limit))]
        ).compactMap { row -> Int64? in if case .integer(let key) = row[0] { key } else { nil } }
        var matched: [MatchedRow] = []
        var orphans: [SearchDocKey] = []
        for key in keys {
            let found = try rows(
                "SELECT r.room_id, r.sender_id, r.kinds, s.tokens FROM search_record r JOIN standin_tokens s ON s.doc_id = r.doc_id WHERE r.doc_id = ?",
                [.integer(key)])
            guard let row = found.first else {
                orphans.append(SearchDocKey(rawValue: key))
                continue
            }
            guard case .text(let room) = row[0], case .text(let sender) = row[1], case .integer(let kinds) = row[2],
                case .text(let tokens) = row[3], let roomID = try? RoomId(room), let senderID = try? UserId(sender)
            else {
                throw .corrupt
            }
            matched.append(
                MatchedRow(
                    key: SearchDocKey(rawValue: key), room: roomID, sender: senderID, kinds: SearchMessageKinds(rawValue: kinds),
                    instances: Self.instances(of: probe.plan, in: Self.decode(tokens))))
        }
        return MatchBatch(rows: matched, orphans: orphans)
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

    // MARK: instances

    /// What the bridge's instance function reports for a row holding `positions`: for each text phrase of the plan
    /// outside an exclusion, every position where its tokens stand in order (the last one as a beginning when the
    /// phrase says so).
    static func instances(of plan: MatchPlan, in positions: [[String]]) -> [PhraseInstance] {
        var instances: [PhraseInstance] = []
        for (number, phrase) in plan.phrases.enumerated() where phrase.column == .text && phrase.role != .excluded {
            guard positions.count >= phrase.length else {
                continue
            }
            for start in 0...(positions.count - phrase.length) {
                let holds = phrase.tokens.enumerated().allSatisfy { index, token in
                    let here = positions[start + index]
                    let last = index == phrase.tokens.count - 1
                    return last && phrase.beginning ? here.contains { $0.hasPrefix(token) } : here.contains(token)
                }
                if holds {
                    instances.append(PhraseInstance(phrase: number, offset: start))
                }
            }
        }
        return instances
    }

    /// Tokens by position: positions on lines, tokens of one position separated by tabs.
    static func encode(_ tokens: [IndexToken]) -> String {
        let count = Int(tokens.map(\.position).max() ?? -1) + 1
        var positions = [[String]](repeating: [], count: count)
        for token in tokens {
            positions[Int(token.position)].append(token.stored)
        }
        return positions.map { $0.joined(separator: "\t") }.joined(separator: "\n")
    }

    /// The inverse of `encode`.
    static func decode(_ text: String) -> [[String]] {
        text.isEmpty ? [] : text.split(separator: "\n", omittingEmptySubsequences: false).map { $0.split(separator: "\t").map(String.init) }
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
