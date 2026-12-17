internal import FabricCore
internal import FabricStore
internal import Synchronization

/// During a rebuild, group successive coverage rows into 64 KiB bitmaps. An unset bit
/// rules out a whole group without touching its events. A set bit proves nothing.
/// Reuse a negative answer only while coverage is unchanged. Nothing survives the move or
/// writes to disk. The oldest rows beyond 32 MiB are always scanned.
struct RecoveryRanges: Sendable {
    private struct Block: Sendable {
        let first: Int64
        var bits = [UInt64](repeating: 0, count: 8192)
        var complete = true

        // The upper nineteen bits of each three-byte code address one bit.
        private func slot(_ bytes: [UInt8], at i: Int) -> Int {
            Int(bytes[i]) << 11 | Int(bytes[i + 1]) << 3 | Int(bytes[i + 2]) >> 5
        }

        mutating func add(_ hint: [UInt8]) {
            for i in stride(from: 0, through: hint.count - 3, by: 3) {
                let slot = slot(hint, at: i)
                bits[slot >> 6] |= 1 << (slot & 63)
            }
        }

        func contains(_ probe: [UInt8]) -> Bool {
            let slot = slot(probe, at: 0)
            return !complete || bits[slot >> 6] & (1 << (slot & 63)) != 0
        }
    }

    private let version: StoreVersion
    private static let maxBlocks = 512
    private var blocks: [Block] = []

    init(snapshot: borrowing ReadTransaction) throws(StoreFailure) {
        version = snapshot.version
        var below = Int64.max
        while blocks.count < Self.maxBlocks {
            let rows = try snapshot.query(hintsBelow, below)
            guard let last = rows.last else { break }
            var block = Block(first: last.key)
            for row in rows {
                if row.legacy {
                    block.complete = false
                    break
                }
                block.add(row.hint)
            }
            blocks.append(block)
            below = last.key
            if rows.count < 4096 { break }
        }
    }

    /// The owning process and every hint must still match. Receipts and other unrelated
    /// commits during a long rebuild do not invalidate the map.
    func current(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        if snapshot.version == version { return true }
        guard snapshot.version.generation == version.generation, snapshot.version > version else { return false }
        return try snapshot.query(changedCoverage, version.commitSeq.value).isEmpty
    }

    func candidates(for probes: [[UInt8]], below: Int64) -> [Range<Int64>] {
        var result: [Range<Int64>] = []
        var top = below
        for block in blocks where block.first < top {
            if probes.allSatisfy(block.contains) {
                if let last = result.last, last.lowerBound == top {
                    result[result.count - 1] = block.first..<last.upperBound
                } else {
                    result.append(block.first..<top)
                }
            }
            top = block.first
        }
        if blocks.count == Self.maxBlocks { result.append(Int64.min..<top) }
        return result
    }
}

private struct CoverageHintRow: SQLRowDecodable {
    let key: Int64
    let hint: [UInt8]
    let legacy: Bool

    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.int64(0)
        hint = try row.blob(1)
        legacy = try row.int64(2) != 0
    }
}

private let changedCoverage: some StoreQuery<Int64, Int64> = SearchModule.query(
    "SELECT 1 FROM search_coverage WHERE updated_commit > ? LIMIT 1"
)

private let hintsBelow: some StoreQuery<Int64, CoverageHintRow> = SearchModule.query(
    "SELECT doc_id, hint, legacy_kind FROM search_doc WHERE doc_id < ?1 ORDER BY doc_id DESC LIMIT 4096"
)

extension SearchFileHandle {
    func prepareRecoveryRanges(for salt: SearchFileSalt, from readers: ReaderPool) async {
        let ranges = try? await readers.read { snapshot throws(StoreFailure) -> RecoveryRanges? in
            guard try SearchMoveMirror.moved(in: snapshot) != salt else { return nil }
            return try RecoveryRanges(snapshot: snapshot)
        }
        recovery.withLock { $0 = ranges?.value }
    }
}
