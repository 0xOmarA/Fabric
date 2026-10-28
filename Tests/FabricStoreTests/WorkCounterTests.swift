import FabricCore
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Testing

/// `ReadTransaction.statementSteps` (docs/TESTING.md rule 4): a snapshot counts the SQLite steps of its own queries
/// only, so tests can compare the work of a read across store sizes without a clock.
@Suite(.scratchDirectory)
struct WorkCounterTests {
    /// The room every filler item belongs to.
    private static let room = "!fill:example.org"

    /// A store whose probe table holds `items` filler items of `room`, with the room's total stored, and a pool of
    /// one reader connection on it, so every snapshot of a test shares one connection's counters.
    private static func readers(items: Int) async throws -> ReaderPool {
        let fixture = try StoreFixture.fresh()
        let writer = try await fixture.writer()
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in
            try txn.execute(ProbeFill.items, Parameters(Int64(items), room), effect: .bookkeeping)
            try txn.execute(ProbeTotalRecompute.room, room, effect: .bookkeeping)
        }
        return try fixture.readers(connections: 1)
    }

    /// The steps of one snapshot that reads the stored total by its key (a seek).
    private static func seekSteps(on readers: ReaderPool) async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in
            _ = try snapshot.query(ProbeTotals.stored, room)
            return snapshot.statementSteps
        }.value
    }

    /// The steps of one snapshot that recomputes the total from every item (a full scan of the probe table).
    private static func scanSteps(on readers: ReaderPool) async throws -> Int64 {
        try await readers.read { snapshot throws(StoreFailure) in
            _ = try snapshot.query(ProbeTotals.computed, room)
            return snapshot.statementSteps
        }.value
    }

    /// A snapshot that runs nothing counts no steps even after a large scan ran on the same connection, and two
    /// snapshots running the same seek count the same steps: each counts only its own statements.
    @Test func snapshotCountsOnlyTheStepsOfItsOwnStatements() async throws {
        // Arrange
        let readers = try await Self.readers(items: 500)
        _ = try await Self.scanSteps(on: readers)

        // Act
        let idle = try await readers.read { snapshot throws(StoreFailure) in snapshot.statementSteps }.value
        let firstSeek = try await Self.seekSteps(on: readers)
        let secondSeek = try await Self.seekSteps(on: readers)

        // Assert
        #expect(idle == 0)
        #expect(firstSeek > 0)
        #expect(firstSeek == secondSeek)
    }

    /// A write transaction that runs nothing counts no steps even after a large fill, and two transactions running
    /// the same insert count the same steps: the counts the statements add themselves stay within the transaction
    /// that ran them (`WriteTransaction.statementSteps`).
    @Test func writeTransactionCountsOnlyTheStepsOfItsOwnStatements() async throws {
        // Arrange
        let writer = try await StoreFixture.fresh().writer()
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in
            try txn.execute(ProbeFill.items, Parameters(Int64(500), Self.room), effect: .bookkeeping)
        }

        // Act
        let idle = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in txn.statementSteps
        }.value
        let first = try await Self.insertSteps(with: writer, label: "first")
        let second = try await Self.insertSteps(with: writer, label: "second")

        // Assert
        #expect(idle == 0)
        #expect(first > 0)
        #expect(first == second)
    }

    /// The transaction-control statements the store runs as scripts count in the transaction that ran them: a
    /// savepoint around an empty body (`SAVEPOINT` and `RELEASE`) adds steps to a transaction that runs no
    /// other statement, the same steps every time.
    @Test func savepointStatementsCountInTheTransactionsSteps() async throws {
        // Arrange
        let writer = try await StoreFixture.fresh().writer()

        // Act
        let first = try await Self.isolatedSteps(with: writer)
        let second = try await Self.isolatedSteps(with: writer)

        // Assert
        #expect(first > 0)
        #expect(first == second)
    }

    /// The steps of one write transaction whose only work is an empty account-wide savepoint.
    private static func isolatedSteps(with writer: FencedWriter) async throws -> Int64 {
        try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in
            try txn.isolated(.account) { _ throws(StoreFailure) in }
            return txn.statementSteps
        }.value
    }

    /// The steps of one write transaction that inserts a single probe item.
    private static func insertSteps(with writer: FencedWriter, label: String) async throws -> Int64 {
        try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) {
            txn throws(StoreFailure) in
            try txn.execute(ProbeInsert.item, Parameters(room, label, Int64(1)), effect: .bookkeeping)
            return txn.statementSteps
        }.value
    }

    /// Over 100 and 1,000 items a key seek counts exactly the same steps, while a full scan's steps depend on the
    /// table and grow at most linearly with it: the counter tells a bounded read from one that walks the table.
    @Test func seekStepsStayFlatWhileScanStepsGrowWithTheTable() async throws {
        // Arrange
        let stores = [100: try await Self.readers(items: 100), 1_000: try await Self.readers(items: 1_000)]

        // Act
        let seek = try await WorkScaling.expectIndependent(sizes: [100, 1_000], tolerance: 0) { items in
            try await Self.seekSteps(on: try #require(stores[items]))
        }
        let scanIndependent = try await WorkScaling.expectIndependent(sizes: [100, 1_000], tolerance: 0) { items in
            try await Self.scanSteps(on: try #require(stores[items]))
        }
        let scanLinear = try await WorkScaling.expectAtMostLinear(sizes: [100, 1_000], tolerance: 0) { items in
            try await Self.scanSteps(on: try #require(stores[items]))
        }

        // Assert
        #expect(seek.violations == [])
        #expect(scanIndependent.violations.count == 1)
        #expect(scanIndependent.samples.map(\.work).allSatisfy { $0 > 0 })
        #expect(scanLinear.violations == [])
    }
}
