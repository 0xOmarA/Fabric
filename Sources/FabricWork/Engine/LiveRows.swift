internal import FabricCore
internal import FabricStore

/// The live rows of a scheduling snapshot while `EngineSnapshotReader.read` puts them in start order (DC 5.2): the
/// reader works on any collection of this kind, so a test hands it one that counts every row it reads, writes and
/// swaps around the production buffer (`LiveRowBuffer`), and the reader's handling of the rows is an exact count.
protocol LiveRowCollection: MutableCollection, RandomAccessCollection where Element == IntentHeader, Index == Int {
    /// The rows in their order now, as the snapshot keeps them: the same buffer, with its count in the census.
    consuming func frozen() -> LiveRows
}

/// The live rows of one scheduling snapshot in the one buffer the store's query returned them in, counted in
/// `work.engineSnapshotRows` (a count of rows, not bytes) while that buffer lives (backbone 6.4, 9.1). A reconcile follows
/// every batch of commits, and each copy of thousands of live rows was a block of hundreds of kilobytes, so the rows are
/// reordered where they are, by `swapAt`. Like an array, a buffer shared with another copy of this value is copied before
/// it changes; that copy is a second `LiveRowStorage` and counts its rows too, so a second storage of the rows held
/// beside the first shows as a doubled peak of the meter rather than as a footprint reading. Only this type's storages
/// count: a plain array built from the rows (`rows.map { $0 }`, a loop that appends them) and any array built later from
/// the snapshot's `LiveRows` are not counted, and review keeps them out, not a count.
struct LiveRowBuffer: LiveRowCollection {
    /// The buffer, shared by copies of this value until one of them changes it.
    private var storage: LiveRowStorage

    /// The live rows of `snapshot` in creation order (`IntentHeaderQuery.live`), kept in the array the query decoded
    /// them into and counted in `census`.
    init(reading snapshot: borrowing ReadTransaction, census: ResourceCensus) throws(StoreFailure) {
        storage = LiveRowStorage(rows: try snapshot.query(IntentHeaderQuery.live, NoBindings()), census: census)
    }

    /// The first position.
    var startIndex: Int {
        storage.rows.startIndex
    }

    /// Past the last position.
    var endIndex: Int {
        storage.rows.endIndex
    }

    /// The row at `position`; writing it first gives this value a buffer of its own if it shares one.
    subscript(position: Int) -> IntentHeader {
        get {
            storage.rows[position]
        }
        set {
            ownStorage()
            storage.rows[position] = newValue
        }
    }

    /// Exchanges two rows where they are; a buffer shared with another copy is copied first, and that copy counts.
    mutating func swapAt(_ first: Int, _ second: Int) {
        guard first != second else {
            return
        }
        ownStorage()
        storage.rows.swapAt(first, second)
    }

    /// The rows as the snapshot keeps them: the same array and the same count in the census, nothing copied.
    consuming func frozen() -> LiveRows {
        LiveRows(rows: storage.rows, held: storage.held)
    }

    /// Gives this value a buffer of its own when another copy shares it, so a change never shows through that copy.
    private mutating func ownStorage() {
        guard !isKnownUniquelyReferenced(&storage) else {
            return
        }
        storage = storage.copy()
    }
}

/// The buffer of a `LiveRowBuffer` and its rows' count in `work.engineSnapshotRows`, released when the buffer goes.
private final class LiveRowStorage {
    /// The rows.
    var rows: [IntentHeader]
    /// The rows' count in the census.
    let held: HeldAmount
    /// The census, for a copy.
    private let census: ResourceCensus

    /// Holds `rows`, counted in `census`.
    init(rows: [IntentHeader], census: ResourceCensus) {
        self.rows = rows
        self.census = census
        held = HeldAmount(in: census.heldBytes(CensusName("work.engineSnapshotRows")))
        held.holds(rows.count)
    }

    /// A buffer of the same rows that counts them again: its array is copied when either buffer next changes its rows.
    func copy() -> LiveRowStorage {
        LiveRowStorage(rows: rows, census: census)
    }
}

/// The live rows of a scheduling snapshot in start order, read-only, in the buffer `LiveRowBuffer` read them into and
/// still counted in `work.engineSnapshotRows` until the last copy of the snapshot, or of this value, goes. Only a
/// `LiveRowBuffer` makes one, so the snapshot's own field holds no rows the census does not count. Copies made from it
/// are another matter: an array built from these rows once the snapshot is built (`Array(snapshot.headers)`, a `map`
/// over them) is not counted anywhere, and review keeps it out, not a count.
struct LiveRows: RandomAccessCollection, Sendable {
    /// The rows.
    private let rows: [IntentHeader]
    /// Their count in the census, taken over from the buffer.
    private let held: HeldAmount

    /// `rows`, with the holding that counts them.
    fileprivate init(rows: [IntentHeader], held: HeldAmount) {
        self.rows = rows
        self.held = held
    }

    /// The first position.
    var startIndex: Int {
        rows.startIndex
    }

    /// Past the last position.
    var endIndex: Int {
        rows.endIndex
    }

    /// The row at `position`.
    subscript(position: Int) -> IntentHeader {
        rows[position]
    }
}
