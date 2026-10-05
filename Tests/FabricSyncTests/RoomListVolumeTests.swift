import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// C28: the store is normalised, so the first frame reads 60 summary rows and a batch writes pages in
/// proportion to what it changes, never in proportion to the account (DC 17, backbone 9.1).
///
/// These assertions count rows and pages, so they hold on any machine under any load. The wall-clock budgets
/// of the same scenario are in `RoomListBudgetTests`, which runs with the bench suite.
@Suite(.serialized, .scratchDirectory)
struct RoomListVolumeTests {
    /// On a 2,000-room store the first page holds the 60 most recent rooms in order and reports more rows, and a
    /// batch with one new message writes at most 16 pages, no more than the same batch on a 200-room store plus
    /// three B-tree levels, while 50 rooms write more than one room and at most 50 times as much.
    @Test func twoThousandRoomsServeTheFirstPageAndWriteInProportionToChange() async throws {
        // Arrange
        let large = try await Self.seeded(rooms: 2_000)
        let small = try await Self.seeded(rooms: 200)

        // Act
        let coldStart = try await Self.coldStart(large)
        let largeOne = try await Self.walPages(large, newMessagesIn: [1_000], at: 1_800_000_000_000)
        let smallOne = try await Self.walPages(small, newMessagesIn: [100], at: 1_800_000_000_000)
        let largeFifty = try await Self.walPages(large, newMessagesIn: (0..<50).map { $0 * 40 }, at: 1_800_000_001_000)

        // Assert
        #expect(coldStart.rooms.count == 60)
        #expect(coldStart.rooms.first == RoomListSeeder.roomID(1_999))
        #expect(coldStart.rooms.last == RoomListSeeder.roomID(1_940))
        #expect(coldStart.hasMore)
        #expect(largeOne <= 16, "\(largeOne) \(smallOne) \(largeFifty)")
        #expect(largeOne <= smallOne + 3)
        #expect(largeFifty > largeOne)
        #expect(largeFifty <= 50 * largeOne)
    }

    /// A store of `rooms` rooms with ten events each.
    static func seeded(rooms: Int) async throws -> SchemaFixture {
        let fixture = try SchemaFixture.fresh()
        let writer = try await fixture.writer()
        try await RoomListSeeder.seed(writer, rooms: rooms, eventsPerRoom: 10)
        await writer.release()
        return fixture
    }

    /// Opens readers as a launching app does and reads the first page, then times the query alone.
    static func coldStart(_ fixture: SchemaFixture) async throws -> ColdStart {
        let clock = ContinuousClock()
        let started = clock.now
        let readers = try OpenedStore.readers(
            try StoreOpening.openReaders(
                fixture.store, modules: fixture.modules, connections: .forRole(.app), profile: .app, sealing: fixture.keys))
        let pages = RoomListPages(reader: RepositoryReader(readers: readers, area: .roomList, migrations: .empty))
        let first = try await pages.firstPage(limit: try PageLimit(60)).value
        let toFirstPage = clock.now - started
        var durations: [Duration] = []
        for _ in 0..<20 {
            let start = clock.now
            _ = try await pages.firstPage(limit: try PageLimit(60))
            durations.append(clock.now - start)
        }
        let hasMore =
            switch first.continuation {
            case .more: true
            case .end: false
            }
        return ColdStart(
            toFirstPage: toFirstPage, firstPageQueryMedian: durations.sorted()[durations.count / 2],
            rooms: first.items.map(\.room.rawValue), hasMore: hasMore)
    }

    /// The WAL pages one batch with a new message in each of `rooms` appends, measured from an empty WAL.
    private static func walPages(_ fixture: SchemaFixture, newMessagesIn rooms: [Int], at timestamp: Int64) async throws -> Int64 {
        let writer = try await fixture.writer()
        try RawStore.checkpoint(fixture.store.paths.store)
        let wal = URL(filePath: fixture.store.paths.store.path(percentEncoded: false) + "-wal")
        let before = try FileBytes.size(wal)
        try await SchemaFixture.write(writer) { txn throws(StoreFailure) in
            try RoomListSeeder.newMessages(in: rooms, at: timestamp, &txn)
        }
        let after = try FileBytes.size(wal)
        await writer.release()
        return (after - max(before, 32)) / (4_096 + 24)
    }
}

/// What a launch reads and how long it takes.
struct ColdStart: Sendable {
    /// Opening the readers through the first page.
    let toFirstPage: Duration
    /// The median of 20 first-page reads on open readers.
    let firstPageQueryMedian: Duration
    /// The room IDs of the first page, in order.
    let rooms: [String]
    /// Whether the page reports more rows.
    let hasMore: Bool
}

/// The wall-clock budgets of C28 (DC 17): opening readers through the first page of a 2,000-room room list and
/// the first-page query itself.
///
/// Budgets are measured, not counted, so they run in the bench suite (`scripts/test.sh bench`), alone and without
/// parallel tests, never in `unit`, where other suites share the machine. FabricBench takes them over once it can
/// reach FabricSync (W9.1). DC 17's release budgets hold in this debug build only with a wide margin.
@Suite(.serialized, .scratchDirectory)
struct RoomListBudgetTests {
    /// A cold start on a 2,000-room store reaches the first page within 350 ms and the first-page query's median
    /// stays under 5 ms.
    @Test func twoThousandRoomsReachTheFirstPageWithinTheFrameBudget() async throws {
        // Arrange
        let large = try await RoomListVolumeTests.seeded(rooms: 2_000)

        // Act
        let coldStart = try await RoomListVolumeTests.coldStart(large)

        // Assert
        #expect(coldStart.toFirstPage < .milliseconds(350))
        #expect(coldStart.firstPageQueryMedian < .milliseconds(5))
    }
}
