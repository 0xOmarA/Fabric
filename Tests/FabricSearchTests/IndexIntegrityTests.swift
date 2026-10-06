import FabricCore
import FabricSearch
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// C95: the index lives in the account store, survives kills during indexing, detects damage to FTS5's shadow
/// pages and rebuilds locally, without network, to the same results.
@Suite(.serialized, .scratchDirectory)
struct IndexIntegrityTests {
    /// Events in the corpus.
    static let eventCount = 200_000
    /// The occurrence of `search.inIndexChunk` each of the ten children is killed at.
    static let killPoints = [3, 1, 8, 2, 13, 5, 1, 21, 4, 9]
    /// The queries compared before and after.
    static let queries = ["alpha", "bravo charlie", "delta", "echo", "\"foxtrot golf\"", "hotel", "india juliet kilo", "lima"]

    /// The corpus is stored in transactions of 500 (64 indexed inline each, the rest queued); ten child processes
    /// draining the `searchIndex` job are each killed with `SIGKILL` inside a chunk's transaction, then the parent
    /// finishes the drain: every query equals the brute-force oracle. Then a byte of FTS5's structure record (a
    /// shadow-table row of `search_fts_data`) is flipped in the closed file: a query reports `indexDamaged`, a
    /// verification run detects the damage (`SQLITE_CORRUPT_VTAB`, D15), the rebuild re-indexes from the event
    /// store, and every query returns exactly what it returned before the damage.
    @Test(.enabled(if: !SearchChild.isChild))
    func killDuringIndexingAndFlippedShadowByteRebuildToIdenticalResults() async throws {
        // Arrange
        let room = TestIDs.room("integrity")
        let corpus = Self.corpus()
        let store = try await SearchStore.make(named: "integrity")
        try await store.store(corpus, in: room, perTransaction: 500)
        let root = store.root
        await store.close()
        var children: [SearchChild] = []
        for point in Self.killPoints {
            children.append(try await SearchChild.run(root: root, crashRule: "search.inIndexChunk(\(point))=terminate"))
        }
        let resumed = try await SearchStore.open(root: root)
        _ = try await resumed.drain()
        let before = try await Self.results(of: resumed)
        let oracle = Self.oracle(corpus)
        await resumed.close()
        try await StoreSurgery.flipStructureByte(root: root)
        let damaged = try await SearchStore.open(root: root)

        // Act
        let damage = RecordingDamage()
        let failure = await Self.failure(of: damaged, damage: damage)
        try await damaged.write { txn throws(StoreFailure) in try SearchVerificationJob.scheduleRun(in: &txn) }
        let report = try await damaged.drain()
        let after = try await Self.results(of: damaged)
        let rows = try await IndexRows.read(damaged, room: room)

        // Assert
        let killed = children.map(\.wasKilled)
        #expect(killed == Array(repeating: true, count: Self.killPoints.count))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: SearchChild.finishedMarker).path(percentEncoded: false)))
        #expect(before == oracle)
        #expect(failure == "indexDamaged")
        #expect(damage.count == 1)
        #expect(report.contains(SearchVerificationJob.name))
        #expect(after == before)
        #expect(rows.documents == Int64(Self.eventCount))
        #expect(rows.pending.isEmpty)
        await damaged.close()
    }

    /// Every query's hits, as event IDs in result order.
    static func results(of store: SearchStore) async throws -> [String: [EventId]] {
        var results: [String: [EventId]] = [:]
        for query in queries {
            results[query] = try await store.searchAll(query).map(\.event)
        }
        return results
    }

    /// The brute-force answer: events whose body holds every term, newest first.
    static func oracle(_ corpus: [TestEvent]) -> [String: [EventId]] {
        var results: [String: [EventId]] = [:]
        for query in queries {
            let terms = query.contains("\"") ? [query.replacing("\"", with: "")] : query.split(separator: " ").map(String.init)
            results[query] = corpus.filter { event in terms.allSatisfy { BruteForce.contains(event.body, $0) } }
                .sorted { $0.timestamp > $1.timestamp }.map(\.id)
        }
        return results
    }

    /// The first query's failure, as a name.
    static func failure(of store: SearchStore, damage: RecordingDamage) async -> String {
        let session = SearchSession(readers: store.readers, damage: damage)
        do throws(SearchFailure) {
            _ = try await session.firstPage(SearchQuery(text: UserText("alpha"), scope: .account, sequence: 1))
            return "none"
        } catch .indexDamaged {
            return "indexDamaged"
        } catch {
            return "\(error)"
        }
    }

    /// Messages of three to eight words from a 12-word vocabulary, at distinct timestamps.
    static func corpus() -> [TestEvent] {
        let words = ["alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet", "kilo", "lima"]
        var generator = SeededGenerator(seed: 95)
        return (0..<eventCount).map { index in
            let body = (0..<Int.random(in: 3...8, using: &generator)).map { _ in words.randomElement(using: &generator) ?? "alpha" }
                .joined(separator: " ")
            return TestEvent.text("c\(index)", "\(body) \(index)", at: 1_600_000_000_000 + Int64(index) * 1_000)
        }
    }
}

/// Byte surgery on a closed store file.
enum StoreSurgery {
    /// Checkpoints the WAL into the file, then flips one byte of `table`'s FTS5 structure record (row 10 of its
    /// `_data` table) where it lies in the file, so the next statement that writes `table` fails with
    /// `SQLITE_CORRUPT_VTAB`. The record is looked for in the whole file, and when it occurs more than once (the
    /// directory tables receive the same writes, so their records can be equal) in the `_data` table's root page.
    static func flipStructureByte(root: URL, of table: FullTextTable = .messages) async throws {
        let location = StoreLocation(root: FabricPaths(root: root), account: try AccountKey("0123456789abcdef0123456789abcdef"))
        let readers = try ReaderPool(store: location, connections: ReaderCount(1), profile: .host, sealing: FixedKeys())
        let layout = try await readers.read { snapshot throws(StoreFailure) in
            StructureLayout(
                record: try snapshot.query(StructureRecordQuery.record(table), NoBindings()).first ?? [],
                rootPage: try snapshot.query(DataRootPageQuery.rootPage(table), NoBindings()).first ?? 0,
                pageSize: try snapshot.query(PageSizeQuery.pageSize, NoBindings()).first ?? 0)
        }.value
        _ = try await WALCheckpointer(store: location, profile: .host).truncate()
        let file = location.paths.store
        var bytes = [UInt8](try Data(contentsOf: file))
        guard let position = layout.position(in: bytes) else {
            throw StoreSurgeryError.structureNotFound
        }
        bytes[position + 5] ^= 0xFF
        try Data(bytes).write(to: file)
    }
}

/// An FTS5 table of the search module.
enum FullTextTable: Sendable, CaseIterable, CustomTestStringConvertible {
    /// `search_fts`.
    case messages
    /// `room_directory_tri`.
    case roomTrigram
    /// `room_directory_word`.
    case roomWord
    /// `people_tri`.
    case peopleTrigram
    /// `people_word`.
    case peopleWord

    /// The four directory tables.
    static let directories: [FullTextTable] = [.roomTrigram, .roomWord, .peopleTrigram, .peopleWord]

    /// The table's name.
    var testDescription: String {
        switch self {
        case .messages: "search_fts"
        case .roomTrigram: "room_directory_tri"
        case .roomWord: "room_directory_word"
        case .peopleTrigram: "people_tri"
        case .peopleWord: "people_word"
        }
    }
}

/// Where a structure record lies.
private struct StructureLayout {
    /// The record's bytes.
    let record: [UInt8]
    /// The `_data` table's root page number.
    let rootPage: Int64
    /// The database page size.
    let pageSize: Int64

    /// The record's offset in `bytes`: its only occurrence in the file, else its only one in the root page.
    func position(in bytes: [UInt8]) -> Int? {
        guard record.count > 6 else {
            return nil
        }
        let everywhere = bytes.ranges(of: record).map(\.lowerBound)
        if everywhere.count == 1 {
            return everywhere.first
        }
        let start = Int((rootPage - 1) * pageSize)
        let end = Int(rootPage * pageSize)
        guard rootPage > 0, pageSize > 0, end <= bytes.count else {
            return nil
        }
        let inRoot = everywhere.filter { $0 >= start && $0 + record.count <= end }
        return inRoot.count == 1 ? inRoot.first : nil
    }
}

/// Why the surgery could not run.
enum StoreSurgeryError: Error {
    /// The structure record is not found exactly once in the file or in its root page.
    case structureNotFound
}

/// Reads an FTS5 table's structure record.
enum StructureRecordQuery: StoreQuery {
    /// Row 10 of the table's `_data` table.
    case record(FullTextTable)
    /// No parameters.
    typealias Bindings = NoBindings
    /// The block.
    typealias Row = [UInt8]
    /// The SQL.
    var sql: StaticString {
        switch self {
        case .record(.messages): "SELECT block FROM search_fts_data WHERE id = 10"
        case .record(.roomTrigram): "SELECT block FROM room_directory_tri_data WHERE id = 10"
        case .record(.roomWord): "SELECT block FROM room_directory_word_data WHERE id = 10"
        case .record(.peopleTrigram): "SELECT block FROM people_tri_data WHERE id = 10"
        case .record(.peopleWord): "SELECT block FROM people_word_data WHERE id = 10"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the root page of an FTS5 table's `_data` table.
enum DataRootPageQuery: StoreQuery {
    /// From the schema table.
    case rootPage(FullTextTable)
    /// No parameters.
    typealias Bindings = NoBindings
    /// The page number.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString {
        switch self {
        case .rootPage(.messages): "SELECT rootpage FROM sqlite_schema WHERE name = 'search_fts_data'"
        case .rootPage(.roomTrigram): "SELECT rootpage FROM sqlite_schema WHERE name = 'room_directory_tri_data'"
        case .rootPage(.roomWord): "SELECT rootpage FROM sqlite_schema WHERE name = 'room_directory_word_data'"
        case .rootPage(.peopleTrigram): "SELECT rootpage FROM sqlite_schema WHERE name = 'people_tri_data'"
        case .rootPage(.peopleWord): "SELECT rootpage FROM sqlite_schema WHERE name = 'people_word_data'"
        }
    }
    /// `search`.
    var module: SchemaModuleID { .search }
}

/// Reads the database page size.
enum PageSizeQuery: StoreQuery {
    /// The pragma.
    case pageSize
    /// No parameters.
    typealias Bindings = NoBindings
    /// The size in bytes.
    typealias Row = Int64
    /// The SQL.
    var sql: StaticString { "SELECT page_size FROM pragma_page_size" }
    /// `search`.
    var module: SchemaModuleID { .search }
}
