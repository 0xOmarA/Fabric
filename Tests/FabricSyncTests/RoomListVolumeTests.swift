import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// C28: the store is normalised, so the first frame reads 60 summary rows and a batch writes pages in
/// proportion to what it changes, never in proportion to the account (DC 17, backbone 9.1).
///
/// These assertions count rows, pages and SQLite steps, so they hold on any machine under any load (docs/TESTING.md
/// rule 4); the first page's 5 ms of DC 17 is a release-report figure, never a gate.
@Suite(.serialized, .scratchDirectory)
struct RoomListVolumeTests {
    /// On a 2,000-room store the first page holds the 60 most recent rooms in order and reports more rows, and a
    /// batch with one new message writes at most 16 pages, no more than the same batch on a 200-room store plus
    /// three B-tree levels, while 50 rooms write more than one room and at most 50 times as much.
    @Test func twoThousandRoomsServeTheFirstPageAndWriteInProportionToChange() async throws {
        let large = try await Self.seeded(rooms: 2_000)
        let small = try await Self.seeded(rooms: 200)

        let coldStart = try await Self.coldStart(large)
        let largeOne = try await Self.walPages(large, newMessagesIn: [1_000], at: 1_800_000_000_000)
        let smallOne = try await Self.walPages(small, newMessagesIn: [100], at: 1_800_000_000_000)
        let largeFifty = try await Self.walPages(large, newMessagesIn: (0..<50).map { $0 * 40 }, at: 1_800_000_001_000)

        #expect(coldStart.rooms.count == 60)
        #expect(coldStart.rooms.first == RoomListSeeder.roomID(1_999))
        #expect(coldStart.rooms.last == RoomListSeeder.roomID(1_940))
        #expect(coldStart.hasMore)
        #expect(largeOne <= 16, "\(largeOne) \(smallOne) \(largeFifty)")
        #expect(largeOne <= smallOne + 3)
        #expect(largeFifty > largeOne)
        #expect(largeFifty <= 50 * largeOne)
    }

    /// The first page's query (`ReadTransaction.roomListPage`, 60 rows of a seek down the room-list order) costs the same
    /// SQLite steps on stores of 100, 1,000 and 10,000 rooms (two orders of magnitude, each more than a page), within
    /// one step per B-tree level the larger tables gain, and on each store it returns the 60 most recent rooms and
    /// reports more. A first page that scanned or sorted the list would cost steps in proportion to the rooms.
    @Test func firstPageStepsAreEqualAtOneHundredOneThousandAndTenThousandRooms() async throws {
        let sizes = [100, 1_000, 10_000]
        var stores: [Int: SchemaFixture] = [:]
        for rooms in sizes {
            stores[rooms] = try await Self.seededWithoutEvents(rooms: rooms)
        }
        var starts: [Int: ColdStart] = [:]

        let verdict = try await WorkScaling.expectIndependent(sizes: sizes, tolerance: 4) { rooms in
            let start = try await Self.coldStart(try #require(stores[rooms]))
            starts[rooms] = start
            return start.steps
        }

        #expect(verdict.violations == [], "\(verdict.samples)")
        for rooms in sizes {
            #expect(starts[rooms]?.rooms.count == 60, "\(rooms) rooms")
            #expect(starts[rooms]?.rooms.first == RoomListSeeder.roomID(rooms - 1), "\(rooms) rooms")
            #expect(starts[rooms]?.hasMore == true, "\(rooms) rooms")
        }
    }

    @Test func aPageBoundaryNeitherSkipsTheProbeNorRepeatsTheLastRoom() async throws {
        let fixture = try await Self.seededWithoutEvents(rooms: 6)
        let limit = try PageLimit(3)
        let readers = try fixture.readers()
        let first = try await readers.read { snapshot throws(StoreFailure) in try snapshot.roomListPage(limit: limit) }.value
        let cursor = try #require(first.next)
        let last = try await readers.read { snapshot throws(StoreFailure) in try snapshot.roomListPage(after: cursor, limit: limit) }.value

        #expect((first.items + last.items).map { $0.room.rawValue } == (0..<6).reversed().map(RoomListSeeder.roomID))
        #expect(last.next == nil)
    }

    /// A store of `rooms` rooms with ten events each.
    static func seeded(rooms: Int) async throws -> SchemaFixture {
        let fixture = try SchemaFixture.fresh()
        let writer = try await fixture.writer()
        try await RoomListSeeder.seed(writer, rooms: rooms, eventsPerRoom: 10)
        await writer.release()
        return fixture
    }

    /// A store of `rooms` rooms without events, cloned from the process's store template and seeded by set-based
    /// statements (`RoomListSeeder.seedWithoutEvents`).
    static func seededWithoutEvents(rooms: Int) async throws -> SchemaFixture {
        let fixture = try await SchemaFixture.templated()
        let writer = try await fixture.writer()
        try await RoomListSeeder.seedWithoutEvents(writer, rooms: rooms)
        await writer.release()
        return fixture
    }

    /// Opens readers as a launching app does and reads the first page: its rooms, whether more follow, and the SQLite
    /// steps of its query.
    static func coldStart(_ fixture: SchemaFixture) async throws -> ColdStart {
        let readers = try OpenedStore.readers(
            try StoreOpening.openReaders(
                fixture.store, modules: fixture.modules, connections: .forRole(.app), profile: .app, sealing: fixture.keys))
        let limit = try PageLimit(60)
        let page = try await readers.read { snapshot throws(StoreFailure) in
            let before = snapshot.connectionExecutedStatements
            let result = try snapshot.roomListPage(limit: limit)
            return (result, snapshot.connectionExecutedStatements - before, snapshot.statementSteps)
        }.value
        #expect(page.1 == 1)
        return ColdStart(rooms: page.0.items.map(\.room.rawValue), hasMore: page.0.next != nil, steps: page.2)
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

/// What a launch reads first.
struct ColdStart: Sendable {
    /// The room IDs of the first page, in order.
    let rooms: [String]
    /// Whether the page reports more rows.
    let hasMore: Bool
    /// The SQLite steps of the first page's query.
    let steps: Int64
}
