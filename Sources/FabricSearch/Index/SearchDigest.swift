internal import FabricCore
package import FabricStore

/// The audit digests of one room's index (backbone 2.3, BB-A9): what the rows should say, from primary data,
/// against what they say.
///
/// Both sides walk the same events (the room's candidate events and the events its documents name) in integer
/// order and add one entry per counted event: `indexed` with its content version, `unindexable` with its
/// content version, or `waitingForKeys`. A pending row the job has not drained yet counts as `indexed` at the
/// event's current version, because indexing it is only a matter of time; a document of a stale version, a
/// missing row, a row for an uncounted event, or counters that disagree with the rows make the digests differ.
/// The room's coverage counters (indexed and pending summed) and reach close each digest.
package enum SearchDigest {
    /// The digest of a room the store never interned.
    package static let empty = ProjectionDigester().finish()

    /// What the index should hold for `room`.
    static func expected(room: RoomNid, classifier: SearchClassifier, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ProjectionDigest
    {
        var digester = ProjectionDigester()
        var totals = CoverageCounts.zero
        for event in try events(of: room, in: snapshot) {
            switch try classifier.classify(event, in: snapshot) {
            case .notCounted:
                continue
            case .indexable(let counted, _, _):
                add(event, .indexed, version: counted.version, to: &digester, totals: &totals)
            case .unindexable(let counted):
                add(event, .unindexable, version: counted.version, to: &digester, totals: &totals)
            case .waiting:
                add(event, .waitingForKeys, version: [], to: &digester, totals: &totals)
            }
        }
        let reach = try snapshot.query(TopItemQuery.ofRoom, room).first?.reach ?? .gapsRemain
        close(&digester, totals: totals, reach: reach)
        return digester.finish()
    }

    /// What the index rows hold for `room`.
    static func stored(room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        var digester = ProjectionDigester()
        var ignored = CoverageCounts.zero
        for event in try events(of: room, in: snapshot) {
            switch try StoredStanding.read(event, in: snapshot) {
            case .none:
                continue
            case .document(let document, let hasText):
                add(event, hasText ? .indexed : .unindexable, version: document.version, to: &digester, totals: &ignored)
            case .pending(let row) where row.reason == .awaitingPlaintext:
                add(event, .waitingForKeys, version: [], to: &digester, totals: &ignored)
            case .pending:
                let version = try snapshot.query(ContentVersionQuery.byNid, event).first?.version ?? []
                add(event, .indexed, version: version, to: &digester, totals: &ignored)
            }
        }
        let row = try snapshot.query(CoverageQuery.ofRoom, room).first
        let counts = row?.counts ?? .zero
        let totals = CoverageCounts(
            indexed: counts.indexed &+ counts.pending, pending: 0, undecryptable: counts.undecryptable, unindexable: counts.unindexable)
        close(&digester, totals: totals, reach: row?.reach ?? .gapsRemain)
        return digester.finish()
    }

    /// The events both sides walk: the room's candidates and the events its documents name, in integer order.
    private static func events(of room: RoomNid, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [EventNid] {
        let candidates = try snapshot.query(RoomCandidatesQuery.ofRoom, room)
        let documented = try snapshot.query(RoomDocumentsQuery.ofRoom, room).map(\.event)
        return Array(Set(candidates).union(documented)).sorted()
    }

    /// Adds one counted event.
    private static func add(
        _ event: EventNid, _ standing: SearchStanding, version: [UInt8], to digester: inout ProjectionDigester,
        totals: inout CoverageCounts
    ) {
        digester.add(event.value)
        digester.add(code(of: standing))
        digester.add(version)
        totals.add(standing, 1)
    }

    /// Closes a digest with the room's counters and reach.
    private static func close(_ digester: inout ProjectionDigester, totals: CoverageCounts, reach: HistoryReach) {
        digester.add(-1)
        digester.add(totals.indexed)
        digester.add(totals.undecryptable)
        digester.add(totals.unindexable)
        digester.add(reach.rawValue)
    }

    /// A stable code per standing.
    private static func code(of standing: SearchStanding) -> Int64 {
        switch standing {
        case .notCounted: 0
        case .indexed: 1
        case .unindexable: 2
        case .pending: 3
        case .waitingForKeys: 4
        }
    }
}
