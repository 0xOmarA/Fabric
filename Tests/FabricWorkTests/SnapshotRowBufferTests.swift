import FabricCore
import FabricStore
import FabricTestScratchTesting
@testable import FabricWork
import Testing

/// A scheduling snapshot keeps its live rows in the one buffer the store's query read them into, and the reader puts
/// them in start order there (DC 5.2, backbone 9.1). The deleted footprint test bounded this through a memory reading;
/// here it is two exact counts: the census counts every `LiveRowBuffer` storage of rows (`work.engineSnapshotRows`), so a
/// second storage, made when a copy of the buffer changes, doubles the meter's peak, and the reader works on a
/// collection that counts every row it reads, writes and swaps, so a pass the reader adds over the rows shows as extra
/// reads. Neither count sees a plain array built from the rows in place of a pass the reader already makes (it reads
/// each row as that pass did) or an array built from the snapshot's `LiveRows` after the read; review keeps those out.
@Suite(.scratchDirectory) struct SnapshotRowBufferTests {
    /// 96 live intents read in creation order (one commit, so by intent ID), 32 of a kind with creation order and 64 of a
    /// ranking kind that leaves two of its intents out and ranks the rest in the reverse of the order they were read, with
    /// handles waiting for one live intent and for one the store never held. The reader lists the kinds (96 reads), finds
    /// the ranking kind's places (96 reads) and its ranks (64 reads), writes no row and makes 31 swaps, one per pair of
    /// ranked rows that trade places, then reads every row's ID once to find the waited intents that are not live (96
    /// reads). The creation-order kind keeps its places, the two left out lead the ranking kind's places in the order
    /// they were read and the ranked ones follow in rank order; the intent never held has no row and no import. While the
    /// snapshot lives the census holds one snapshot of 96 rows and has never held more, and once it is gone both read 0.
    /// A copy of the rows' buffer that the ordering or the reader then changes is a second `LiveRowBuffer` storage and
    /// peaks at 192, and a pass the reader adds over the rows reads each once more; a plain array that takes the place of
    /// a pass the reader already makes, such as the pass over the IDs, reads each row as that pass did and is not seen
    /// here (`readerWithNoHandleWaitingReadsTheRowsOnlyToOrderThem` sees one the reader makes whether or not a handle
    /// waits).
    @Test func readerOrdersTheQueriedRowsInTheirOneBufferReadingEachAFixedNumberOfTimes() async throws {
        // Arrange
        let rows = try await RankedLiveRows.stored()
        let neverHeld = IntentID.random()
        let waited: Set<IntentID> = [rows.ranked[5], neverHeld]
        let census = ResourceCensus.standalone()

        // Act
        let ordered = try await rows.readCounted(waitingFor: waited, census: census)
        let afterwards = SnapshotCensusReading(census.snapshot())

        // Assert
        #expect(ordered.ids == rows.startOrder)
        #expect(ordered.settledWaits == [neverHeld: .noRow(imported: .none)])
        #expect(ordered.access == RowAccess(reads: 96 + 96 + 64 + 96, writes: 0, swaps: 31))
        #expect(ordered.held == SnapshotCensusReading(snapshots: 1, rows: 96, peakRows: 96, imbalances: 0))
        #expect(afterwards == SnapshotCensusReading(snapshots: 0, rows: 0, peakRows: 96, imbalances: 0))
    }

    /// The same 96 live intents with no handle waiting: the reader lists the kinds (96 reads), finds the ranking kind's
    /// places (96 reads) and its ranks (64 reads), writes no row, makes the same 31 swaps and reads no row's ID, since
    /// no waited intent needs one; the rows come out in the same start order, nothing settles, and the census holds one
    /// snapshot of 96 rows while it lives and 0 once it is gone. Any pass over the rows the reader makes without a waiting
    /// handle shows here as extra reads, an unconditional `rows.map { $0 }` among them, even one whose array then takes
    /// the place of the pass over the IDs when a handle waits; an array built only when a handle waits, in place of that
    /// pass, or built in place of a pass of the ordering, reads each row as that pass did and is not seen.
    @Test func readerWithNoHandleWaitingReadsTheRowsOnlyToOrderThem() async throws {
        // Arrange
        let rows = try await RankedLiveRows.stored()
        let census = ResourceCensus.standalone()

        // Act
        let ordered = try await rows.readCounted(waitingFor: [], census: census)
        let afterwards = SnapshotCensusReading(census.snapshot())

        // Assert
        #expect(ordered.ids == rows.startOrder)
        #expect(ordered.settledWaits.isEmpty)
        #expect(ordered.access == RowAccess(reads: 96 + 96 + 64, writes: 0, swaps: 31))
        #expect(ordered.held == SnapshotCensusReading(snapshots: 1, rows: 96, peakRows: 96, imbalances: 0))
        #expect(afterwards == SnapshotCensusReading(snapshots: 0, rows: 0, peakRows: 96, imbalances: 0))
    }

    /// The census sees a copy of the rows' buffer: three live rows read into a buffer count 3, a copy of the value shares
    /// the buffer and counts nothing more, and a swap in the copy gives it a buffer of its own, so the meter holds 6 while
    /// both live; the original keeps its order and the copy has the first and last rows exchanged. Once both are gone the
    /// meter reads 0 with its peak at 6. A buffer that let the copy's swap show through the original, or that did not
    /// count its copy, fails here, and the census readings of the reader tests above would no longer see a second
    /// storage of the rows; an array built from the rows is no storage, and the census never counts it.
    @Test func swapInACopyThatSharesTheRowsCountsASecondBufferUntilBothGo() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let engine = try await SerialIndependentEngine.make(fixture, server: FakeServer(), board: RankingBoard())
        let creator = IntentCreator(kinds: engine.kinds)
        let intents = (0..<3).map { newIntent(UnrankedFetchKind.self, KeyPayload(key: "row-\($0)")) }
        try await engine.owner.write { txn throws(StoreFailure) in
            for intent in intents {
                _ = try creator.insert(intent, in: &txn)
            }
        }
        let census = ResourceCensus.standalone()

        // Act
        let copied = try await engine.owner.readers.read { snapshot throws(StoreFailure) -> CopiedRows in
            let rows = try LiveRowBuffer(reading: snapshot, census: census)
            let read = SnapshotCensusReading(census.snapshot())
            var copy = rows
            let shared = SnapshotCensusReading(census.snapshot())
            copy.swapAt(0, 2)
            let swapped = SnapshotCensusReading(census.snapshot())
            return CopiedRows(
                original: rows.map(\.id), copy: copy.map(\.id), counts: [read.rows, shared.rows, swapped.rows])
        }.value
        let afterwards = SnapshotCensusReading(census.snapshot())

        // Assert
        let ids = copied.original
        #expect(Set(ids) == Set(intents.map(\.id)))
        #expect(copied.copy == [ids[2], ids[1], ids[0]])
        #expect(copied.counts == [3, 3, 6])
        #expect(afterwards == SnapshotCensusReading(snapshots: 0, rows: 0, peakRows: 6, imbalances: 0))
    }
}

/// 96 live intents committed at once and so read in creation order, by intent ID: 32 of a kind with creation order and
/// 64 of a ranking kind whose ranking leaves out the first two of its intents read and lists the rest in the reverse of
/// the order they were read.
struct RankedLiveRows {
    /// The owner and the kinds.
    let engine: SerialIndependentEngine
    /// Every live intent in the order the store's query returns them.
    let read: [IntentID]
    /// The ranking kind's intents, in that order.
    let ranked: [IntentID]
    /// The creation-order kind's intents.
    let others: Set<IntentID>

    /// The 96 intents in a fresh store of the test's scratch scope, with the ranking set on the kind's board.
    static func stored() async throws -> RankedLiveRows {
        let fixture = try await WorkFixture.fresh()
        let board = RankingBoard()
        let engine = try await SerialIndependentEngine.make(fixture, server: FakeServer(), board: board)
        let creator = IntentCreator(kinds: engine.kinds)
        let other = (0..<32).map { newIntent(UnrankedFetchKind.self, KeyPayload(key: "other-\($0)")) }
        let ranking = (0..<64).map { newIntent(RankedFetchKind.self, KeyPayload(key: "ranked-\($0)")) }
        try await engine.owner.write { txn throws(StoreFailure) in
            for intent in other {
                _ = try creator.insert(intent, in: &txn)
            }
            for intent in ranking {
                _ = try creator.insert(intent, in: &txn)
            }
        }
        let others = Set(other.map(\.id))
        let read = try await engine.owner.readers.read { snapshot throws(StoreFailure) -> [IntentID] in
            try snapshot.query(IntentHeaderQuery.live, NoBindings()).map(\.id)
        }.value
        let ranked = read.filter { !others.contains($0) }
        board.rank(Array(ranked.dropFirst(2).reversed()))
        return RankedLiveRows(engine: engine, read: read, ranked: ranked, others: others)
    }

    /// The start order the reader owes: the creation-order kind's intents keep their places, the two the ranking leaves
    /// out lead the ranking kind's places in the order they were read, and the ranked ones follow in rank order.
    var startOrder: [IntentID] {
        var rankedOrder = (ranked.prefix(2) + ranked.dropFirst(2).reversed()).makeIterator()
        return read.compactMap { id in others.contains(id) ? id : rankedOrder.next() }
    }

    /// The snapshot `EngineSnapshotReader.read` makes of the stored rows behind `CountedRows`, with handles waiting for
    /// `waited` and counted in `census`, which is read while the snapshot lives.
    func readCounted(waitingFor waited: Set<IntentID>, census: ResourceCensus) async throws -> ReadRows {
        let kinds = engine.kinds
        return try await engine.owner.readers.read { snapshot throws(StoreFailure) -> ReadRows in
            let tally = AccessTally()
            let made = try EngineSnapshotReader.read(
                CountedRows(try LiveRowBuffer(reading: snapshot, census: census), tally: tally), waitingFor: waited,
                kinds: kinds, in: snapshot, census: census)
            let held = withExtendedLifetime(made) { SnapshotCensusReading(census.snapshot()) }
            return ReadRows(ids: made.headers.map(\.id), settledWaits: made.settledWaits, access: tally.access, held: held)
        }.value
    }
}

/// What the counted reader left: the snapshot's intents in their order, its settled waits, the access counts and the
/// census while the snapshot lived.
struct ReadRows: Sendable {
    /// The intents in order.
    let ids: [IntentID]
    /// The settled waits.
    let settledWaits: [IntentID: SettledWait]
    /// How the rows were touched.
    let access: RowAccess
    /// The census while the snapshot lived.
    let held: SnapshotCensusReading
}

/// A buffer of rows and a copy of it after a swap in the copy, and the rows the census held at each step.
struct CopiedRows: Sendable {
    /// The original's intents.
    let original: [IntentID]
    /// The copy's intents.
    let copy: [IntentID]
    /// Rows held after the read, after the copy and after the swap.
    let counts: [Int]
}

/// How often the reader touched the rows.
struct RowAccess: Sendable, Equatable {
    /// Rows read through the subscript (the iterator reads through it too).
    var reads = 0
    /// Rows written through the subscript.
    var writes = 0
    /// Swaps of two rows.
    var swaps = 0
}

/// The production buffer of live rows behind a collection that counts each read, write and swap, so the reader's
/// handling of the rows is an exact count: a pass the reader adds over the rows, a copy of them included, adds one read
/// of each row here, and a second storage of the buffer, made when a copy of it changes, is counted by the buffer in the
/// census (`LiveRowBuffer`). A copy that takes the place of a pass the reader already makes reads each row as that pass
/// did and leaves the count as it was.
struct CountedRows: LiveRowCollection {
    /// The rows.
    private var rows: LiveRowBuffer
    /// The counts, shared by copies so a read through a copy counts too.
    private let tally: AccessTally

    /// `rows`, counted in `tally`.
    init(_ rows: LiveRowBuffer, tally: AccessTally) {
        self.rows = rows
        self.tally = tally
    }

    /// The first position.
    var startIndex: Int {
        rows.startIndex
    }

    /// Past the last position.
    var endIndex: Int {
        rows.endIndex
    }

    /// The row at `position`, each read and write counted.
    subscript(position: Int) -> IntentHeader {
        get {
            tally.access.reads += 1
            return rows[position]
        }
        set {
            tally.access.writes += 1
            rows[position] = newValue
        }
    }

    /// Exchanges two rows where they are, counted as one swap and no read or write.
    mutating func swapAt(_ first: Int, _ second: Int) {
        tally.access.swaps += 1
        rows.swapAt(first, second)
    }

    /// The buffer's rows as the snapshot keeps them.
    consuming func frozen() -> LiveRows {
        rows.frozen()
    }
}

/// The counts of one `CountedRows`, shared by its copies so a read through a copy counts too.
final class AccessTally {
    /// The counts.
    var access = RowAccess()

    /// Nothing counted.
    init() {}
}
