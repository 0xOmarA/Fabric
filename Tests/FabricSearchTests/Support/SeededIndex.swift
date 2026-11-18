import FabricCore
import FabricStore

@testable import FabricSearch

/// A message index of 10,000 documents that grows by gaining older history (to 100,000 for counting the work of a
/// first page, to 1,000,000 for the report that times it; DC 17, SEARCH-07, attack R2-PERFORMANCE-05).
///
/// Documents lie 250 ms apart. The newest 10,000 hold one quiet room of 300 documents, spread evenly among them, and
/// 200 busy rooms; the older documents `grow` adds belong to the busy rooms. "update" is in 60% of the documents,
/// "deploy" and "rollback" in 10% each and both together in 5%, chosen by a fixed hash of its position, so every run
/// builds the same index; a document with none of them holds one of 100 two-letter filler words instead. The texts
/// are short, so the index grows by few postings per document.
///
/// The documents a correct first page reads are written as the projection writes them (`search_doc` with the sealed
/// text, `search_fts` with the blind tokens and the room token): the quiet room's and the newest 700, which hold the
/// newest 30 matches of every query the budget names (the 30th newest "deploy rollback" is the 609th newest
/// document). Every other document is an index row only, written by one `INSERT ... SELECT` so the index grows in
/// milliseconds; a query that reads one finds no document behind it, so a page that examines more candidates than it
/// finds hits shows it.
struct SeededIndex {
    /// The quiet room.
    static let quietRoom = TestIDs.room("quiet")
    /// The busy rooms, by index.
    static let busyRooms = (0..<200).map { TestIDs.room("busy\($0)") }
    /// Documents of the quiet room.
    static let quietCount = 300
    /// Documents of the first index; `grow` adds older ones.
    static let initialCount = 10_000
    /// The position after the newest document: positions count from the oldest document of the largest index.
    static let endPosition = 1_000_000
    /// The newest documents written in full.
    static let newestInFull = 700
    /// Filler words.
    static let fillerWords = 100
    /// The distance between quiet documents among the newest 10,000.
    static let quietStride = initialCount / quietCount

    /// The store.
    let store: SearchStore
    /// The documents the index holds.
    private(set) var documents: Int
    /// The template columns and room tokens under the store's search key.
    private let templates: Templates

    /// A fresh store holding the newest `initialCount` documents.
    static func make() async throws -> SeededIndex {
        let store = try await SearchStore.make(named: "seeded-index")
        let blind = BlindTokenizer(key: try await store.read { snapshot throws(StoreFailure) in try snapshot.derivedKey(.searchIndex) })
        let full = fullPositions()
        let templates = Templates(blind: blind)
        try await store.write { txn throws(StoreFailure) in
            for position in full {
                try insertInFull(position, templates: templates, in: &txn)
            }
            try txn.execute(
                FillerInsert.positions,
                Parameters(
                    Int64(endPosition - initialCount), Int64(endPosition), templates.json, templates.roomsJSON,
                    Int64(endPosition - initialCount), Int64(quietStride), Int64(quietCount), Int64(endPosition - newestInFull)),
                effect: .bookkeeping)
        }
        return SeededIndex(store: store, documents: initialCount, templates: templates)
    }

    /// Adds older documents of the busy rooms until the index holds `count`, all index rows only.
    mutating func grow(to count: Int) async throws {
        let templates = self.templates
        let first = Self.endPosition - count
        let end = Self.endPosition - documents
        try await store.write { txn throws(StoreFailure) in
            try txn.execute(
                FillerInsert.positions,
                Parameters(
                    Int64(first), Int64(end), templates.json, templates.roomsJSON, Int64(Self.endPosition - Self.initialCount),
                    Int64(Self.quietStride), Int64(Self.quietCount), Int64(Self.endPosition - Self.newestInFull)),
                effect: .bookkeeping)
        }
        documents = count
    }

    /// The positions written in full: the quiet room's and the newest `newestInFull`.
    static func fullPositions() -> [Int] {
        let quiet = (0..<quietCount).map { endPosition - initialCount + $0 * quietStride }
        let newest = Array((endPosition - newestInFull)..<endPosition).filter { !isQuiet($0) }
        return quiet + newest
    }

    /// Whether the document at `position` belongs to the quiet room (the SQL of `FillerInsert` says the same).
    static func isQuiet(_ position: Int) -> Bool {
        let offset = position - (endPosition - initialCount)
        return offset >= 0 && offset % quietStride == 0 && offset / quietStride < quietCount
    }

    /// The room of the document at `position`.
    static func room(at position: Int) -> RoomId {
        isQuiet(position) ? quietRoom : busyRooms[position % busyRooms.count]
    }

    /// The template of the document at `position` (the SQL of `FillerInsert` computes the same from the same hash).
    static func template(at position: Int) -> Int {
        let hash = (Int64(position) * 2_654_435_761) % 4_294_967_296
        let update = hash % 100 < 60 ? 4 : 0
        let deploy = (hash / 100) % 10 == 0 ? 2 : 0
        let rollback = [0, 11].contains((hash / 100) % 20) ? 1 : 0
        return (update + deploy + rollback) * fillerWords + Int((hash / 10_000) % Int64(fillerWords))
    }

    /// The text of template `index`: the terms its flags name, or its two-letter filler word when it names none.
    static func text(ofTemplate index: Int) -> String {
        let flags = index / fillerWords
        let terms = [(4, "update"), (2, "deploy"), (1, "rollback")].filter { flags & $0.0 != 0 }.map(\.1)
        guard terms.isEmpty else {
            return terms.joined(separator: " ")
        }
        let letters = Array("bcfghjkmnq")
        let word = index % fillerWords
        return String([letters[word / letters.count], letters[word % letters.count]])
    }

    /// The document key of `position`: its millisecond, tie 0.
    static func key(at position: Int) -> SearchDocKey {
        SearchDocKey(
            milliseconds: ClampedTimestamp(1_500_000_000_000 + Int64(position) * 250, receivedBy: SearchStore.receiveLimit), tie: 0)
    }

    /// Writes the document at `position` as the projection writes it: its event interned in its room, its sealed text
    /// in `search_doc` and its blind tokens with the room token in `search_fts`.
    private static func insertInFull(_ position: Int, templates: Templates, in txn: inout WriteTransaction) throws(StoreFailure) {
        let room = room(at: position)
        let template = template(at: position)
        let text = text(ofTemplate: template)
        let roomNid = try txn.intern(room)
        let event = try txn.intern(TestIDs.event("seed\(position)"), receivedIn: roomNid).nid
        let key = key(at: position)
        let sealed = try txn.seal(Array(text.utf8), column: SearchDocText.column, rowKey: SearchDocText.rowKey(event))
        try txn.execute(DocumentWrite.insert, Parameters(key.rawValue, event, roomNid, [UInt8](), sealed, .message), effect: .bookkeeping)
        try txn.execute(IndexRowWrite.insert, Parameters(key.rawValue, templates.column(template, in: room)), effect: .bookkeeping)
    }
}

/// The first pages the search budget names (DC 17), over a `SeededIndex`.
enum SeededQuery: CaseIterable, Sendable, CustomStringConvertible {
    /// "update", in 60% of the documents, account-wide.
    case commonTerm
    /// "deploy rollback", both in 5% of the documents, account-wide.
    case twoTerms
    /// "update" scoped to the quiet room.
    case quietRoom
    /// "updat", a word still being typed: no message holds it whole, so the page reads the whole-word group's one
    /// empty batch and then the word-beginning group.
    case typedWord

    /// The query.
    var search: SearchQuery {
        switch self {
        case .commonTerm: SearchQuery(text: UserText("update"), scope: .account, sequence: 1)
        case .twoTerms: SearchQuery(text: UserText("deploy rollback"), scope: .account, sequence: 1)
        case .quietRoom: SearchQuery(text: UserText("update"), scope: .rooms(SearchRooms(single: SeededIndex.quietRoom)), sequence: 1)
        case .typedWord: SearchQuery(text: UserText("updat"), scope: .account, sequence: 1)
        }
    }

    /// The candidate statements the first page runs: one per result group it reads.
    var candidateBatches: Int {
        switch self {
        case .commonTerm, .twoTerms, .quietRoom: 1
        case .typedWord: 2
        }
    }

    /// The events of the newest 30 matching documents, newest first, from the seed's own description of every
    /// document (the oracle).
    var newestMatches: [EventId] {
        let flags: Int
        switch self {
        case .commonTerm, .quietRoom, .typedWord: flags = 4
        case .twoTerms: flags = 3
        }
        let positions = stride(from: SeededIndex.endPosition - 1, through: 0, by: -1)
            .lazy
            .filter { (SeededIndex.template(at: $0) / SeededIndex.fillerWords) & flags == flags }
            .filter { self != .quietRoom || SeededIndex.isQuiet($0) }
            .prefix(SearchSession.pageSize)
        return positions.map { TestIDs.event("seed\($0)") }
    }

    /// The query's name.
    var description: String {
        switch self {
        case .commonTerm: "update"
        case .twoTerms: "deploy rollback"
        case .quietRoom: "update in the quiet room"
        case .typedWord: "updat"
        }
    }
}

/// The blind tokens of every template and of every room, hashed once per distinct token, and the JSON arrays the
/// filler statement indexes.
private struct Templates: Sendable {
    /// Each template's distinct blind tokens, by template index.
    private let tokens: [[String]]
    /// Each room's token.
    private let rooms: [RoomId: String]
    /// The templates' columns without the room token, as a JSON array by template index.
    let json: String
    /// The busy rooms' tokens by index, then the quiet room's, as a JSON array.
    let roomsJSON: String

    /// The tokens under `blind`.
    init(blind: BlindTokenizer) {
        let texts = (0..<(8 * SeededIndex.fillerWords)).map(SeededIndex.text(ofTemplate:))
        var tokensOfText: [String: [SearchToken]] = [:]
        for text in Set(texts) {
            tokensOfText[text] = Array(SearchTokenizer.documentTokens(of: SearchNormalizer.normalize(text)))
        }
        let plain = texts.map { tokensOfText[$0] ?? [] }
        let distinct = Array(Set(plain.flatMap(\.self)))
        let hashes = Dictionary(uniqueKeysWithValues: zip(distinct, blind.hash(distinct).map(\.text)))
        let templateTokens = plain.map { template in template.compactMap { hashes[$0] }.sorted() }
        let roomOrder = SeededIndex.busyRooms + [SeededIndex.quietRoom]
        let roomTokens = roomOrder.map { blind.roomToken($0).text }
        tokens = templateTokens
        rooms = Dictionary(uniqueKeysWithValues: zip(roomOrder, roomTokens))
        json = "[" + templateTokens.map { "\"\($0.joined(separator: " "))\"" }.joined(separator: ",") + "]"
        roomsJSON = "[" + roomTokens.map { "\"\($0)\"" }.joined(separator: ",") + "]"
    }

    /// The `tokens` column of a document of `template` in `room`, as `BlindTokenizer.documentColumn` writes it: the
    /// distinct tokens and the room token, sorted.
    func column(_ template: Int, in room: RoomId) -> String {
        (tokens[template] + [rooms[room] ?? ""]).sorted().joined(separator: " ")
    }
}

/// Index rows of every position in a range that is not written in full, in one statement.
private enum FillerInsert: StoreStatement {
    /// Positions `?1 ..< ?2`, with the template columns `?3` and room tokens `?4`; the quiet room starts at `?5`, every
    /// `?6`th document of `?7`; positions from `?8` are written in full elsewhere.
    case positions

    /// first, end, templates, rooms, quiet start, quiet stride, quiet count, first newest written in full.
    typealias Bindings = Parameters<Int64, Int64, String, String, Int64, Int64, Int64, Int64>

    /// The SQL: the template and room of a position follow `SeededIndex.template(at:)` and `room(at:)`.
    var sql: StaticString {
        """
        WITH RECURSIVE
          position(p) AS (SELECT ?1 UNION ALL SELECT p + 1 FROM position WHERE p + 1 < ?2),
          mixed(p, h, quiet) AS (
            SELECT p, (p * 2654435761) % 4294967296, p >= ?5 AND (p - ?5) % ?6 = 0 AND (p - ?5) / ?6 < ?7 FROM position
          ),
          template(id, tokens) AS MATERIALIZED (SELECT CAST(key AS INTEGER), value FROM json_each(?3)),
          room(id, token) AS MATERIALIZED (SELECT CAST(key AS INTEGER), value FROM json_each(?4))
        INSERT INTO search_fts (rowid, tokens)
        SELECT (1500000000000 + mixed.p * 250) * 65536, template.tokens || ' ' || room.token
        FROM mixed
        JOIN template ON template.id =
          (CASE WHEN mixed.h % 100 < 60 THEN 4 ELSE 0 END + CASE WHEN (mixed.h / 100) % 10 = 0 THEN 2 ELSE 0 END
           + CASE WHEN (mixed.h / 100) % 20 IN (0, 11) THEN 1 ELSE 0 END) * 100 + (mixed.h / 10000) % 100
        JOIN room ON room.id = CASE WHEN mixed.quiet THEN 200 ELSE mixed.p % 200 END
        WHERE NOT mixed.quiet AND mixed.p < ?8
        """
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}
