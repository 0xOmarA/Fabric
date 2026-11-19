import FabricCore
import FabricSQLite
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// The search file as it will ship, measured at a million messages (the lead's question of 2026-11-17 14:41): its
/// schema (`SearchFileModule`, created through the attachment with `creationSettings` and `attachedCreation`), the
/// tokenizer `fabric` over `SearchTextColumns`, records with their text, field tokens, and the move's
/// `move_conversation`. Figures: the file's size, its bytes per message and per table (`dbstat`), the cost
/// of the move's 256-message transaction and of a live one-message transaction, and the move's first transaction, a
/// row per conversation. Not yet in it: the sealed pages (28 reserved bytes a page, about 1 µs a page opened, search
/// engine options 3.4) and the analyser's exact tokens (this corpus colocates a form with 30% of words and an accented
/// spelling with 4%, as the lab measured). `FABRIC_SEARCH_FILE_MESSAGES` lowers the count. Only `scripts/test.sh
/// report` runs it (`.reportRun`).
@Suite(.scratchDirectory, .serialized, .reportRun)
struct SearchFileSizeReportTests {
    /// Messages written.
    private static var messages: Int {
        Int(ProcessInfo.processInfo.environment["FABRIC_SEARCH_FILE_MESSAGES"] ?? "") ?? 1_000_000
    }
    /// Messages per move transaction.
    private static let batch = 256
    /// Live one-message transactions timed after the move.
    private static let liveWrites = 2_000
    /// Conversation counts of the move's first transaction.
    private static let conversationCounts = [1_000, 10_000, 100_000]

    /// The search file at `url`, created through its attachment to a scratch main database, which stays attached as
    /// `search` on the returned connection with the attached settings.
    private static func created(_ url: URL) throws -> SQLiteConnection {
        let main = url.deletingLastPathComponent().appending(path: "main.sqlite")
        let connection = try SQLiteConnection(path: main.path(percentEncoded: false), mode: .createIfMissing)
        try connection.registerFabricText()
        try connection.execute("PRAGMA temp_store = MEMORY")
        try connection.execute("ATTACH DATABASE '\(url.path(percentEncoded: false).replacing("'", with: "''"))' AS search")
        for setting in SearchFileModule.creationSettings + SearchFileModule.attachedSettings {
            try connection.execute(setting)
        }
        for statement in SearchFileModule.attachedCreation {
            try connection.execute(statement)
        }
        return connection
    }

    /// Writes messages `range` of `corpus`, one transaction.
    private static func write(_ range: Range<Int>, of corpus: inout SyntheticMessages, on connection: SQLiteConnection) throws {
        try connection.execute("BEGIN")
        let record = try connection.prepareUncached(
            """
            INSERT INTO search.search_record (doc_id, event_id, room_id, sender_id, thread_root_id, kinds, content_version, text, analysis)
            VALUES (?1, ?2, ?3, ?4, NULL, ?5, ?6, ?7, 1)
            """)
        let text = try connection.prepareUncached("INSERT INTO search.search_text (rowid, t, f) VALUES (?1, ?2, ?3)")
        for index in range {
            let message = corpus.message(index)
            try record.bind(.integer(message.key), at: 1)
            try record.bind(.text(message.event), at: 2)
            try record.bind(.text(message.room.rawValue), at: 3)
            try record.bind(.text(message.sender.rawValue), at: 4)
            try record.bind(.integer(message.kinds), at: 5)
            try record.bind(.blob(message.version), at: 6)
            try record.bind(.text(message.text), at: 7)
            _ = try record.step()
            try record.reset()
            try text.bind(.integer(message.key), at: 1)
            try text.bind(.text(try SearchTextColumns.text(message.tokens)), at: 2)
            try text.bind(.text(SearchTextColumns.fields(message.fields)), at: 3)
            _ = try text.step()
            try text.reset()
        }
        try connection.execute("COMMIT")
    }

    /// The move's first transaction on a new file: a row per conversation, timed.
    private static func firstMoveTransaction(conversations: Int, on connection: SQLiteConnection) throws -> Duration {
        try connection.execute("DELETE FROM search.move_conversation")
        let start = ContinuousClock.now
        try connection.execute("BEGIN")
        let insert = try connection.prepareUncached(
            "INSERT INTO search.move_conversation (room_id, below_event, to_move, done) VALUES (?1, NULL, 0, 0)")
        for index in 0..<conversations {
            try insert.bind(.text("!conversation\(index):example.org"), at: 1)
            _ = try insert.step()
            try insert.reset()
        }
        try connection.execute("COMMIT")
        return start.duration(to: ContinuousClock.now)
    }

    /// One integer a query returns.
    private static func integer(_ sql: String, on connection: SQLiteConnection) throws -> Int64 {
        let select = try connection.prepareUncached(sql)
        guard try select.step() == .row, case .integer(let value) = select.column(at: 0) else {
            return 0
        }
        return value
    }

    /// Every table's and index's bytes in the search file, from `dbstat`.
    private static func tableBytes(on connection: SQLiteConnection) throws -> [(String, Int64)] {
        let select = try connection.prepareUncached("SELECT name, sum(pgsize) FROM dbstat('search') GROUP BY name ORDER BY name")
        var tables: [(String, Int64)] = []
        while try select.step() == .row {
            if case .text(let name) = select.column(at: 0), case .integer(let bytes) = select.column(at: 1) {
                tables.append((name, bytes))
            }
        }
        return tables
    }

    /// A million messages written by the move in transactions of 256, then live one-message transactions; the file's
    /// size after a checkpoint; and the move's first transaction for 1,000, 10,000 and 100,000 conversations.
    @Test func searchFileSizeAndWriteCostReport() throws {
        // Arrange
        let file = try TestScratch.newFolder(named: "search-file-size").appending(path: "search.sqlite")
        let connection = try Self.created(file)
        var corpus = SyntheticMessages(seed: 1_117)
        let total = Self.messages

        // Act
        var batches: [Duration] = []
        var written = 0
        while written < total {
            let end = min(written + Self.batch, total)
            let start = ContinuousClock.now
            try Self.write(written..<end, of: &corpus, on: connection)
            batches.append(start.duration(to: ContinuousClock.now))
            written = end
        }
        var live: [Duration] = []
        for index in total..<(total + Self.liveWrites) {
            let start = ContinuousClock.now
            try Self.write(index..<(index + 1), of: &corpus, on: connection)
            live.append(start.duration(to: ContinuousClock.now))
        }
        try connection.execute("PRAGMA search.wal_checkpoint(TRUNCATE)")
        let pages = try Self.integer("PRAGMA search.page_count", on: connection)
        let free = try Self.integer("PRAGMA search.freelist_count", on: connection)
        let bytes = (pages - free) * 4_096
        let tables = try Self.tableBytes(on: connection)
        let moves = try Self.conversationCounts.map { try Self.firstMoveTransaction(conversations: $0, on: connection) }
        connection.close()

        // Assert
        #expect(bytes > 0)
        try ReportRun.record(try ReportFigure(scenario: "search.file.bytes", unit: .bytes, samples: [bytes]))
        try ReportRun.record(
            try ReportFigure(scenario: "search.file.bytesPerMessage", unit: .bytes, samples: [bytes / Int64(total + Self.liveWrites)]))
        try ReportRun.record(try ReportFigure(scenario: "search.file.moveBatch256", durations: batches))
        try ReportRun.record(try ReportFigure(scenario: "search.file.liveWrite", durations: live))
        for (name, tableBytes) in tables {
            try ReportRun.record(try ReportFigure(scenario: "search.file.table.\(name)", unit: .bytes, samples: [tableBytes]))
        }
        for (count, duration) in zip(Self.conversationCounts, moves) {
            try ReportRun.record(try ReportFigure(scenario: "search.file.moveFirstTransaction.\(count)", durations: [duration]))
        }
    }
}

/// One synthetic message as the writer would hand it to the search file.
private struct SyntheticMessage {
    /// The document key.
    let key: Int64
    /// The event ID.
    let event: String
    /// The conversation.
    let room: RoomId
    /// The sender.
    let sender: UserId
    /// The kinds' bits.
    let kinds: Int64
    /// The content version, 32 bytes.
    let version: [UInt8]
    /// The plain text.
    let text: String
    /// Column `t`'s tokens.
    let tokens: [IndexToken]
    /// Column `f`'s tokens.
    let fields: [FieldToken]
}

/// A repeatable corpus: 60,000 pseudo-words drawn by a Zipf law (exponent 1.07), 3 to 30 words a message (about 12),
/// a form colocated with 30% of words and an accented spelling with 4%, 2,000 conversations and 400 senders.
private struct SyntheticMessages {
    /// The words.
    private let words: [String]
    /// The Zipf law's cumulative weights.
    private let cumulative: [Double]
    /// The conversations.
    private let rooms: [RoomId]
    /// The senders.
    private let senders: [UserId]
    /// The generator.
    private var random: SeededNumbers

    /// The corpus of `seed`.
    init(seed: UInt64) {
        var random = SeededNumbers(seed: seed)
        let syllables = ["ka", "lo", "mi", "ne", "ru", "sa", "te", "vo", "zi", "pa", "dre", "qua", "ston", "ber", "lin", "gor"]
        var words: [String] = []
        var seen: Set<String> = []
        while words.count < 60_000 {
            let length = 1 + Int(random.next() % 4)
            let word = (0..<length).map { _ in syllables[Int(random.next() % UInt64(syllables.count))] }.joined()
            if seen.insert(word).inserted {
                words.append(word)
            }
        }
        var total = 0.0
        cumulative = (1...words.count).map { rank in
            total += 1 / pow(Double(rank), 1.07)
            return total
        }
        self.words = words
        rooms = (0..<2_000).map { try! RoomId("!r\($0):example.org") }
        senders = (0..<400).map { try! UserId("@u\($0):example.org") }
        self.random = random
    }

    /// Message `index`.
    mutating func message(_ index: Int) -> SyntheticMessage {
        let count = 3 + Int(random.next() % 10) + Int(random.next() % 10) + Int(random.next() % 9)
        var tokens: [IndexToken] = []
        var text: [String] = []
        for position in 0..<count {
            let word = words[rank()]
            text.append(word)
            tokens.append(IndexToken(position: Int32(position), mark: .word, text: word))
            let roll = random.next() % 100
            if roll < 30, word.count > 4 {
                tokens.append(IndexToken(position: Int32(position), mark: .form, text: String(word.dropLast(2))))
            }
            if roll >= 96 {
                tokens.append(IndexToken(position: Int32(position), mark: .accented, text: word + "é"))
            }
        }
        let room = rooms[Int(random.next() % UInt64(rooms.count))]
        let sender = senders[Int(random.next() % UInt64(senders.count))]
        var version: [UInt8] = []
        for _ in 0..<4 {
            let value = random.next()
            for shift in stride(from: 0, to: 64, by: 8) {
                version.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
            }
        }
        return SyntheticMessage(
            key: Int64(index) << 16, event: "$m\(index):example.org", room: room, sender: sender, kinds: 1 << 8, version: version,
            text: text.joined(separator: " "), tokens: tokens, fields: [.conversation(room), .sender(sender)])
    }

    /// A word's rank by the Zipf law.
    private mutating func rank() -> Int {
        let target = Double(random.next() % 1_000_000_007) / 1_000_000_007 * (cumulative.last ?? 1)
        var low = 0
        var high = cumulative.count - 1
        while low < high {
            let middle = (low + high) / 2
            if cumulative[middle] < target {
                low = middle + 1
            } else {
                high = middle
            }
        }
        return low
    }
}

/// A repeatable generator (SplitMix64).
private struct SeededNumbers {
    /// The state.
    private var state: UInt64

    /// The generator of `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next number.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
