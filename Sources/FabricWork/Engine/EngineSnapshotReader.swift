internal import FabricCore
internal import FabricStore

/// Reads what the engine's scheduling needs from one snapshot, and matches observation watches against the
/// changes of commits (DC 5.2, 5.4).
enum EngineSnapshotReader {
    /// Reorder the live rows in the query's own array. Only look up finished intents with an active waiter.
    static func read(
        waitingFor waited: Set<IntentID>, kinds: IntentKindRegistry, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> EngineSnapshot {
        var rows = try snapshot.query(IntentSQL.liveHeaders, NoBindings())
        try StartOrdering.apply(to: &rows, kinds: kinds, in: snapshot)
        let notLive = waited.isEmpty ? waited : waited.subtracting(rows.lazy.map(\.id))
        let settled = try notLive.map { id throws(StoreFailure) -> (IntentID, SettledWait) in
            switch try IntentRecords.header(of: id, in: snapshot) {
            case .found(let header):
                return (id, .kept(header.state))
            case .noRow:
                let tombstones = try snapshot.query(WorkSQL.tombstoneCount, id.bytes).first ?? 0
                return (id, .noRow(imported: tombstones > 0 ? .tombstoned : .none))
            }
        }
        let dependencies = try snapshot.query(IntentSQL.dependencies, NoBindings())
        let watches = try snapshot.query(WorkSQL.allWatches, NoBindings())
        return EngineSnapshot(
            headers: rows, dependencies: dependencies, watches: watches,
            settledWaits: Dictionary(settled, uniquingKeysWith: { first, _ in first }), statementSteps: snapshot.statementSteps)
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

/// Move a kind's intents only within its original slots. Unranked rows keep creation order
/// and precede the ranked work, so a gap fill with no remaining work can finish immediately.
private enum StartOrdering {
    static func apply(
        to headers: inout [IntentHeader], kinds: IntentKindRegistry, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) {
        var present: [IntentKindID] = []
        for header in headers where !present.contains(header.kind) {
            present.append(header.kind)
        }
        for kind in present {
            guard let registered = kinds.kind(kind) else { continue }
            let list = try registered.behaviour.startOrder(in: snapshot)
            guard !list.isEmpty else {
                continue
            }
            let rank = Dictionary(list.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
            let places = headers.indices.filter { headers[$0].kind == kind }
            let keys = places.map { rank[headers[$0].id] ?? -1 }
            let order = keys.indices.sorted { keys[$0] < keys[$1] }
            permute(&headers, at: places, taking: order)
        }
    }

    /// Follow cycles of indices to avoid copying the headers into a second sorted array.
    private static func permute(_ headers: inout [IntentHeader], at places: [Int], taking order: [Int]) {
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

/// A watch row's matching key.
private struct WatchKey: Hashable {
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
    let position: Int64
}
