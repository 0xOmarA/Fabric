import FabricCore
import FabricStore
import FabricTestScratchTesting
@testable import FabricWork
import Testing

/// The start ordering of a reconcile's live rows reorders a ranking kind's intents where they were read (DC 5.2,
/// backbone 9.1): it reads each row a fixed number of times, writes none and only swaps, so it holds no copy of the
/// rows beside the snapshot. The deleted footprint test bounded this through a memory reading; here the rows sit behind
/// a collection that counts every read, write and swap, and a copy of a row has to read it.
@Suite(.scratchDirectory) struct StartOrderingInPlaceTests {
    /// 96 live intents read in creation order (one commit, so by intent ID), 32 of a kind with creation order and 64 of a
    /// ranking kind that leaves two of its intents out and ranks the rest in the reverse of the order they were read:
    /// the ordering lists the kinds (96 reads), finds the ranking kind's places (96 reads) and its ranks (64 reads),
    /// writes no row and makes 31 swaps, one per pair of ranked rows that trade places. The creation-order kind keeps
    /// its places, the two left out lead the ranking kind's places in the order they were read, and the ranked ones
    /// follow in rank order. Copying the kind's rows to reorder them would read and write each of them once more, and
    /// a copy of all the rows would read each once more.
    @Test func rankingKindIsReorderedBySwapsWithEachRowReadAFixedNumberOfTimes() async throws {
        // Arrange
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
        let kinds = engine.kinds
        let read = try await engine.owner.readers.read { snapshot throws(StoreFailure) -> [IntentID] in
            try snapshot.query(IntentHeaderQuery.live, NoBindings()).map(\.id)
        }.value
        let ranked = read.filter { !others.contains($0) }
        board.rank(Array(ranked.dropFirst(2).reversed()))

        // Act
        let ordered = try await engine.owner.readers.read { snapshot throws(StoreFailure) -> OrderedRows in
            var rows = CountedRows(try snapshot.query(IntentHeaderQuery.live, NoBindings()))
            try StartOrdering.apply(to: &rows, kinds: kinds, in: snapshot)
            return rows.result
        }.value

        // Assert
        var rankedOrder = (ranked.prefix(2) + ranked.dropFirst(2).reversed()).makeIterator()
        let expected = read.compactMap { id in others.contains(id) ? id : rankedOrder.next() }
        #expect(ordered.ids == expected)
        #expect(ordered.access == RowAccess(reads: 96 + 96 + 64, writes: 0, swaps: 31))
    }
}

/// How often the start ordering touched the rows.
struct RowAccess: Sendable, Equatable {
    /// Rows read through the subscript (the iterator reads through it too).
    var reads = 0
    /// Rows written through the subscript.
    var writes = 0
    /// Swaps of two rows.
    var swaps = 0
}

/// What a counted ordering left: the rows' intents in their final order, and the access counts.
struct OrderedRows: Sendable {
    /// The intents in order.
    let ids: [IntentID]
    /// How the rows were touched.
    let access: RowAccess
}

/// Live rows behind a collection that counts each read, write and swap, so the ordering's handling of the rows is an
/// exact count: any copy of a row, whole or one at a time, reads it here.
struct CountedRows: MutableCollection, RandomAccessCollection {
    /// The rows.
    private var rows: [IntentHeader]
    /// The counts.
    private let tally = AccessTally()

    /// `rows`, nothing touched yet.
    init(_ rows: [IntentHeader]) {
        self.rows = rows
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

    /// The rows' intents and the counts so far.
    var result: OrderedRows {
        OrderedRows(ids: rows.map(\.id), access: tally.access)
    }
}

/// The counts of one `CountedRows`, shared by its copies so a read through a copy counts too.
final class AccessTally {
    /// The counts.
    var access = RowAccess()

    /// Nothing counted.
    init() {}
}
