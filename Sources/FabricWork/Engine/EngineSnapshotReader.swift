internal import FabricCore
internal import FabricStore

/// Reads what the engine's scheduling needs from one snapshot, and matches observation watches against the
/// changes of commits (DC 5.2, 5.4).
enum EngineSnapshotReader {
    /// Live rows, dependencies, watches, and the stored state of waited-for intents that are not live.
    static func read(waitingFor waited: Set<IntentID>, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> EngineSnapshot
    {
        let headers = try snapshot.query(IntentHeaderQuery.live, NoBindings())
        let live = Set(headers.map(\.id))
        let settled = try waited.subtracting(live).map { id throws(StoreFailure) -> (IntentID, SettledWait) in
            switch try IntentRecords.header(of: id, in: snapshot) {
            case .found(let header):
                return (id, .kept(header.state))
            case .noRow:
                let tombstones = try snapshot.query(TombstonePresenceQuery.count, id.bytes).first ?? 0
                return (id, .noRow(imported: tombstones > 0 ? .tombstoned : .none))
            }
        }
        return EngineSnapshot(
            headers: headers, dependencies: try snapshot.query(DependencyAllQuery.all, NoBindings()),
            watches: try snapshot.query(WatchAllQuery.all, NoBindings()),
            settledWaits: Dictionary(settled, uniquingKeysWith: { first, _ in first }))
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
    private let heads: [String: IntentID]
    /// Intents with at least one dependency row.
    private let waiting: Set<IntentID>

    /// The schedule of a snapshot.
    init(_ snapshot: EngineSnapshot) {
        let serial = snapshot.headers.compactMap { header -> (String, IntentHeader)? in
            guard case .serial(let lane, _) = header.lane else { return nil }
            return (lane, header)
        }
        heads = Dictionary(serial, uniquingKeysWith: { first, second in
            Self.position(of: first) <= Self.position(of: second) ? first : second
        }).mapValues(\.id)
        waiting = Set(snapshot.dependencies.map(\.dependent))
    }

    /// Whether a pending row may run now: it heads its lane (or has none) and waits for no dependency.
    func mayRun(_ header: IntentHeader) -> Bool {
        guard !waiting.contains(header.id) else {
            return false
        }
        switch header.lane {
        case .independent: return true
        case .serial(let lane, _): return heads[lane] == header.id
        }
    }

    /// A row's lane position.
    private static func position(of header: IntentHeader) -> Int64 {
        switch header.lane {
        case .independent: 0
        case .serial(_, let position): position
        }
    }
}
