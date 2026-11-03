internal import FabricCore
internal import FabricStore

/// Reads what the engine's scheduling needs from one snapshot, and matches observation watches against the
/// changes of commits (DC 5.2, 5.4).
enum EngineSnapshotReader {
    /// Live rows in start order (`StartOrdering`), dependencies, watches, and the stored state of waited-for
    /// intents that are not live. `rows` holds the live rows as the store's query returned them (a `LiveRowBuffer`; a
    /// test wraps one in a collection that counts its reads, writes and swaps); they are put in start order where they
    /// are and become the snapshot's rows in the same buffer. Being consumed, `rows` admits no implicit copy of the
    /// buffer value here, but nothing stops an explicit array built from its rows: the census never counts one, and in
    /// the counted test it shows as extra reads only when it adds a pass, with or without a waiting handle, not when it
    /// takes the place of a pass this reader already makes (one of the ordering's, or the pass over the identifiers
    /// when a handle waits); review keeps it out. The live identifiers are read only when a handle waits: a reconcile
    /// runs after every batch of commits, and with thousands of live intents each extra copy of the rows was a block of
    /// hundreds of kilobytes (backbone 9.1). The snapshot counts in `census` for as long as it lives
    /// (`SnapshotHolding`), its rows for as long as their buffer does.
    static func read<Rows: LiveRowCollection>(
        _ rows: consuming Rows, waitingFor waited: Set<IntentID>, kinds: IntentKindRegistry,
        in snapshot: borrowing ReadTransaction, census: ResourceCensus
    ) throws(StoreFailure) -> EngineSnapshot {
        try StartOrdering.apply(to: &rows, kinds: kinds, in: snapshot)
        let notLive = waited.isEmpty ? waited : waited.subtracting(rows.lazy.map(\.id))
        let settled = try notLive.map { id throws(StoreFailure) -> (IntentID, SettledWait) in
            switch try IntentRecords.header(of: id, in: snapshot) {
            case .found(let header):
                return (id, .kept(header.state))
            case .noRow:
                let tombstones = try snapshot.query(TombstonePresenceQuery.count, id.bytes).first ?? 0
                return (id, .noRow(imported: tombstones > 0 ? .tombstoned : .none))
            }
        }
        let dependencies = try snapshot.query(DependencyAllQuery.all, NoBindings())
        let watches = try snapshot.query(WatchAllQuery.all, NoBindings())
        return EngineSnapshot(
            headers: rows.frozen(), dependencies: dependencies, watches: watches,
            settledWaits: Dictionary(settled, uniquingKeysWith: { first, _ in first }), statementSteps: snapshot.statementSteps,
            holding: SnapshotHolding(census: census))
    }

    /// The intents whose watches the changes can satisfy: same input kind at a covering scope (the account
    /// scope covers everything, a room scope covers every scope inside the room), and every `*` watch when
    /// anything changed.
    static func touched(_ watches: [WatchRow], by changes: DirtySet) -> Set<IntentID> {
        guard !changes.isEmpty else {
            return []
        }
        let candidates = Set(
            changes.marks.flatMap { kind, scopes in
                scopes.flatMap { scope in
                    coveringScopes(of: scope).map { WatchKey(scope: $0, kind: String(describing: kind)) }
                }
            })
        let coarseKinds = Set(
            changes.marks.compactMap { kind, scopes in scopes.contains(.account) ? String(describing: kind) : nil })
        return Set(
            watches.filter { watch in
                watch.scope == "*" || coarseKinds.contains(watch.kind)
                    || candidates.contains(WatchKey(scope: watch.scope, kind: watch.kind))
            }.map(\.intent))
    }

    /// The watch scopes a change at `scope` satisfies.
    private static func coveringScopes(of scope: DirtyScope) -> [String] {
        switch scope.room {
        case .inside(let room): [scope.encoded, DirtyScope.room(room).encoded, DirtyScope.account.encoded]
        case .outsideRooms: [scope.encoded, DirtyScope.account.encoded]
        }
    }
}

/// Puts each kind's live intents in the order the kind ranks them (`IntentKind.startOrder(in:)`, DC 5.2,
/// CR-W0-12), so a reconcile, which starts due intents in list order until the slots are full, starts the most
/// urgent first. Each kind's intents keep the places they hold in creation order, so no kind moves ahead of
/// another; a kind with `.creation` order costs nothing. The rows are reordered in place, by swaps along the positions
/// and ranks of a ranking kind's rows: a reconcile follows every batch of commits, and copying the live rows to reorder
/// them made a block of hundreds of kilobytes each time (backbone 9.1). The ordering works on any mutable collection of
/// rows, so a test hands it one that counts its reads, writes and swaps around the production `LiveRowBuffer`: the
/// ordering reads each row a fixed number of times, writes none and only swaps, so a pass it adds over the rows shows as
/// extra reads, and a copy of their buffer that one side then changes shows in the census as a second storage. A plain
/// array of the rows built in place of one of its passes reads each row just as that pass did and is seen by neither
/// count; review keeps it out.
enum StartOrdering {
    /// Reorders `headers` (creation order): every ranking kind's intents within their own places, those the ranking
    /// leaves out first in creation order, then the ranked ones in rank order. It reads every row once to list the
    /// kinds present and, per ranking kind, every row once more to find the kind's places and each of the kind's rows
    /// once for its rank; then it swaps, one swap fewer than the rows of each cycle of the kind's permutation.
    static func apply<Rows: MutableCollection & RandomAccessCollection>(
        to headers: inout Rows, kinds: IntentKindRegistry, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) where Rows.Element == IntentHeader, Rows.Index == Int {
        var present: [IntentKindID] = []
        for header in headers where !present.contains(header.kind) {
            present.append(header.kind)
        }
        for kind in present {
            guard let registered = kinds.kind(kind), case .ranked(let list) = try registered.behaviour.startOrder(in: snapshot) else {
                continue
            }
            let rank = Dictionary(list.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            let places = headers.indices.filter { headers[$0].kind == kind }
            let keys = places.map { rank[headers[$0].id].map(RankPlace.ranked) ?? .unranked }
            let order = keys.indices.sorted { lhs, rhs in keys[lhs] == keys[rhs] ? lhs < rhs : keys[lhs] < keys[rhs] }
            permute(&headers, at: places, taking: order)
        }
    }

    /// Moves the row at `places[order[i]]` to `places[i]` for every `i` by swapping along each cycle of the
    /// permutation: each swap puts one row in its final place, so no row is held aside and none is copied.
    private static func permute<Rows: MutableCollection>(_ headers: inout Rows, at places: [Int], taking order: [Int])
    where Rows.Element == IntentHeader, Rows.Index == Int {
        var moved = [Bool](repeating: false, count: order.count)
        for start in order.indices where !moved[start] {
            moved[start] = true
            var current = start
            while order[current] != start {
                let source = order[current]
                headers.swapAt(places[current], places[source])
                moved[source] = true
                current = source
            }
        }
    }
}

/// Where a live intent sorts within its kind's places: those the ranking leaves out first, then by rank.
private enum RankPlace: Comparable {
    /// Not in the kind's ranking.
    case unranked
    /// At this place of the ranking, 0 first.
    case ranked(Int)
}

/// A watch row's matching key.
private struct WatchKey: Hashable {
    /// The scope text.
    let scope: String
    /// The input kind name.
    let kind: String
}

/// Lane heads and dependency waits of one snapshot (DC 5.2).
struct LaneSchedule {
    /// The head of each serial lane: the live row with the lowest position, whatever its state, so a parked or
    /// failed head blocks its lane (C54) and a foreign head holds it in this build.
    private let heads: [String: LaneHead]
    /// Intents with at least one dependency row.
    private let waiting: Set<IntentID>

    /// The schedule of a snapshot, in one pass over its rows that keeps one head per lane (not a copy of every
    /// serial row).
    init(_ snapshot: EngineSnapshot) {
        var heads: [String: LaneHead] = [:]
        for header in snapshot.headers {
            guard case .serial(let lane, let position) = header.lane else {
                continue
            }
            if let head = heads[lane], head.position <= position {
                continue
            }
            heads[lane] = LaneHead(id: header.id, position: position)
        }
        self.heads = heads
        waiting = Set(snapshot.dependencies.map(\.dependent))
    }

    /// Whether a pending row may run now: it heads its lane (or has none) and waits for no dependency.
    func mayRun(_ header: IntentHeader) -> Bool {
        guard !waiting.contains(header.id) else {
            return false
        }
        switch header.lane {
        case .independent: return true
        case .serial(let lane, _): return heads[lane]?.id == header.id
        }
    }

}

/// The lowest-positioned row of a serial lane seen so far.
private struct LaneHead {
    /// The row.
    let id: IntentID
    /// Its lane position.
    let position: Int64
}
