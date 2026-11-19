import FabricCore
import FabricSQLite
import FabricStore
import FabricTestSearchQuality

@testable import FabricSearch
@testable import FabricSearchEngine

/// The yardstick corpus in a search file of `SearchFileModule`'s schema over the FTS5 bridge, read as the reader
/// reads it. Not `Sendable`: `ReaderEngine` holds it behind its lock.
final class ReaderEngineFile: SearchMatchStore {
    /// The connection.
    let connection: SQLiteConnection

    /// A new file at `path`.
    init(path: String) throws {
        connection = try SQLiteConnection(path: path, mode: .createIfMissing)
        try connection.registerFabricText()
        try connection.execute("PRAGMA journal_mode = WAL")
        for statement in SearchFileModule.creation {
            try connection.execute("\(statement)")
        }
    }

    deinit {
        connection.close()
    }

    /// Each message's shown text length in UTF-16, before the pills' user IDs the writer adds after it.
    private(set) var shownLengths: [EventId: Int] = [:]

    /// Writes every message of `corpus` that has text, as the writer would: its record, its tokens and its field
    /// tokens (conversation, sender, kinds, thread), its text followed by each mentioned person's user ID (the
    /// writer's text extraction keeps a pill as its name and its ID, M5).
    func fill(_ corpus: Corpus) throws {
        let analyzer = ReaderEngine.analyzer
        var ties: [Int64: Int64] = [:]
        try connection.execute("BEGIN")
        for message in corpus.messages where !message.text.isEmpty && message.availability == .onThisMac {
            let milliseconds = min(max(0, message.time), corpus.now)
            let tie = ties[milliseconds, default: 0]
            ties[milliseconds] = tie + 1
            let key = (milliseconds << 16) | tie
            let room = CorpusDirectory.room(message.conversation)
            let sender = CorpusDirectory.user(corpus.person(message.sender))
            let event = CorpusDirectory.event(message.id)
            let text = ([message.text] + message.mentions.map { corpus.person($0).userID }).joined(separator: " ")
            shownLengths[event] = message.text.utf16.count
            var kinds: [SearchMessageKind] = []
            if message.hasLink { kinds.append(.link) }
            if !message.attachments.isEmpty { kinds.append(.file) }
            if message.attachments.contains(where: { $0.kind == .image }) { kinds.append(.image) }
            if !message.reactions.isEmpty { kinds.append(.reaction) }
            if message.isPinned { kinds.append(.pin) }
            if message.isInThread { kinds.append(.thread) }
            if corpus.isDirect(message) { kinds.append(.direct) }
            if message.sender == corpus.viewer.id { kinds.append(.own) }
            let root = message.threadRoot.map(CorpusDirectory.event) ?? (message.replyCount > 0 ? event : nil)
            var fields = [FieldToken.conversation(room), .sender(sender)] + kinds.map(FieldToken.kind)
            if let root {
                fields.append(.thread(root))
            }
            try run(
                "INSERT INTO search_record (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis) VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0)",
                [
                    .integer(key), .text(event.rawValue), .text(room.rawValue), .text(sender.rawValue), message.threadRoot.map { .text(CorpusDirectory.event($0).rawValue) } ?? .null,
                    .integer(SearchMessageKinds(kinds).rawValue), .blob([1]), .text(text),
                ])
            try run(
                "INSERT INTO search_text (rowid, t, f) VALUES (?, ?, ?)",
                [.integer(key), .text(try SearchTextColumns.text(analyzer.document(UserText(text)))), .text(SearchTextColumns.fields(fields))])
        }
        try connection.execute("COMMIT")
    }

    /// Runs one statement to its end.
    private func run(_ sql: String, _ values: [SQLiteValue]) throws {
        let statement = try connection.prepared(sql)
        defer { try? statement.reset() }
        for (index, value) in values.enumerated() {
            try statement.bind(value, at: Int32(index + 1))
        }
        while try statement.step() == .row {}
    }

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
            throw .corrupt
        }
    }
}
