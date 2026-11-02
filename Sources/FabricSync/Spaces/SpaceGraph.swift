internal import FabricCore
package import FabricStore

/// The space graph projection (DC 9.6, backbone 2.3): `space_edge` between parents and children and
/// `space_closure`, the descendants of every joined space with their depth.
///
/// It runs at the `crossRoom` stage on `roomState`, `accountData` and `summary` (a room becoming a joined
/// space, or leaving, changes its child edges). For each room named by a dirty scope it recomputes the edges
/// that can involve the room (`SpaceEdges.pairs`), then the closure of every joined space whose edges changed
/// and of the spaces above it. The closure is a breadth-first walk over displayed edges with a visited set,
/// so a cycle (A child of B, B child of A) ends instead of looping, reading each space's edges once
/// (`spaceCycleReadsEachSpaceEdgeOnce`), bounded by the space's size and capped at `depthLimit` levels.
///
/// ```swift
/// let registry = try ProjectionRegistry([RoomSummary(...), RoomListOrder(), SpaceGraph()])
/// ```
package struct SpaceGraph: Projection {
    /// `SpaceGraph`.
    package static let name = ProjectionName("SpaceGraph")
    /// Cross-room.
    package static let stage = ProjectionStage.crossRoom
    /// The inputs of DC 4.2.
    package static let inputs: Set<InputKind> = [.roomState, .accountData, .summary]
    /// The space graph.
    package static let output = InputKind.spaceGraph
    /// The deepest level a closure records (DC 9.6).
    package static let depthLimit: Int64 = 16

    /// The projection.
    package init() {}

    /// Recomputes the edges around the dirty rooms and the closures above them.
    package func apply(_ dirty: DirtySet, in txn: inout WriteTransaction) throws(StoreFailure) {
        var changedParents: Set<RoomNid> = []
        for roomId in Self.rooms(in: dirty) {
            guard case .interned(let room) = try txn.lookup(roomId) else {
                continue
            }
            changedParents.insert(room)
            for pair in try SpaceEdges.pairs(around: room, in: txn).sorted() {
                if try writeEdge(pair, in: &txn) {
                    changedParents.insert(pair.parent)
                }
            }
        }
        var spaces = changedParents
        for parent in changedParents {
            spaces.formUnion(try txn.query(SpaceAncestorQuery.ofRoom, parent))
        }
        for space in spaces.sorted() {
            try writeClosure(of: space, in: &txn)
        }
    }

    /// Recomputes the scope's room's edges and its closure.
    package func rebuild(_ scope: DirtyScope, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try txn.lookup(roomId) else {
            return
        }
        for pair in try SpaceEdges.pairs(around: room, in: txn).sorted() {
            _ = try writeEdge(pair, in: &txn)
        }
        try writeClosure(of: room, in: &txn)
    }

    /// The digest of the scope's room's child edges from current state and of its closure from the stored
    /// edges (the closure is a function of the edges, which this digest checks separately).
    package func digest(_ scope: DirtyScope, from snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return Self.digest(edges: [], closure: [:])
        }
        var edges: [SpaceEdgeValue] = []
        for pair in try SpaceEdges.pairs(around: room, in: snapshot).sorted() where pair.parent == room {
            if let edge = try SpaceEdges.edge(pair, in: snapshot) {
                edges.append(edge)
            }
        }
        return Self.digest(edges: edges, closure: try Self.closure(of: room, in: snapshot))
    }

    /// The digest of the scope's room's stored child edges and closure.
    package func storedDigest(_ scope: DirtyScope, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ProjectionDigest {
        guard case .inside(let roomId) = scope.room, case .interned(let room) = try snapshot.lookup(roomId) else {
            return Self.digest(edges: [], closure: [:])
        }
        let closure = Dictionary(
            try snapshot.query(SpaceClosureQuery.ofSpace, room).map { ($0.room, $0.depth) }, uniquingKeysWith: { first, _ in first })
        return Self.digest(edges: try snapshot.query(SpaceEdgeQuery.ofParent, room), closure: closure)
    }

    /// The descendants of `space` with their depth: a breadth-first walk over displayed edges with a visited
    /// set, at most `depthLimit` levels; empty for a room that is not a joined space.
    package static func closure<Store: SummaryReading & ~Copyable>(of space: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> [RoomNid: Int64]
    {
        guard try store.query(SpaceRoomQuery.ofRoom, space).first?.isJoinedSpace == true else {
            return [:]
        }
        return try walk(from: space) { node throws(StoreFailure) in try displayedChildren(of: node, in: store) }
    }

    /// The children `node`'s displayed edges name, read from its stored edges (one `SpaceEdgeQuery.ofParent` read).
    package static func displayedChildren<Store: SummaryReading & ~Copyable>(of node: RoomNid, in store: borrowing Store)
        throws(StoreFailure) -> [RoomNid]
    {
        try store.query(SpaceEdgeQuery.ofParent, node).filter(\.isDisplayed).map(\.child)
    }

    /// The breadth-first walk of `closure(of:in:)` below `space`, reading each node's children through `children`.
    ///
    /// A node enters the frontier only the first time it is reached, so each node's children are read at most once
    /// and a cycle ends the walk instead of looping; the walk reads no node below level `depthLimit`.
    package static func walk(from space: RoomNid, children: (RoomNid) throws(StoreFailure) -> [RoomNid]) throws(StoreFailure)
        -> [RoomNid: Int64]
    {
        var depths: [RoomNid: Int64] = [:]
        var visited: Set<RoomNid> = [space]
        var frontier = [space]
        var depth: Int64 = 0
        while !frontier.isEmpty, depth < depthLimit {
            depth += 1
            var next: [RoomNid] = []
            for node in frontier {
                for child in try children(node) where visited.insert(child).inserted {
                    depths[child] = depth
                    next.append(child)
                }
            }
            frontier = next
        }
        return depths
    }

    /// Writes the pair's edge when it changed; returns whether it did.
    private func writeEdge(_ pair: EdgePair, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        let stored = try txn.query(SpaceEdgeQuery.ofParent, pair.parent).first { $0.child == pair.child }
        let computed = try SpaceEdges.edge(pair, in: txn)
        guard stored != computed else {
            return false
        }
        let marks = try marks(for: [pair.parent, pair.child], in: txn)
        if let computed {
            try txn.execute(
                SpaceEdgeUpsert.row,
                Parameters(computed.parent, computed.child, computed.origin, computed.order?.rawValue, computed.timestamp), effect: marks)
        } else {
            try txn.execute(SpaceEdgeDelete.row, Parameters(pair.parent, pair.child), effect: marks)
        }
        return true
    }

    /// Rewrites the closure rows of `space` that differ from a fresh walk.
    private func writeClosure(of space: RoomNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let computed = try Self.closure(of: space, in: txn)
        let stored = Dictionary(
            try txn.query(SpaceClosureQuery.ofSpace, space).map { ($0.room, $0.depth) }, uniquingKeysWith: { first, _ in first })
        guard computed != stored else {
            return
        }
        let marks = try marks(for: [space], in: txn)
        for room in stored.keys.sorted() where computed[room] == nil {
            try txn.execute(SpaceClosureDelete.row, Parameters(space, room), effect: marks)
        }
        for (room, depth) in computed.sorted(by: { $0.key < $1.key }) where stored[room] != depth {
            try txn.execute(SpaceClosureUpsert.row, Parameters(space, room, depth), effect: marks)
        }
    }

    /// The `spaceGraph` marks at the rooms' scopes.
    private func marks(for rooms: [RoomNid], in txn: borrowing WriteTransaction) throws(StoreFailure) -> StatementEffect {
        var scopes: Set<DirtyScope> = []
        for room in rooms {
            if case .interned(let id) = try txn.identifier(of: room) {
                scopes.insert(.room(id))
            }
        }
        return .changes([.spaceGraph: scopes.isEmpty ? [.account] : scopes])
    }

    /// The rooms named by scopes of the inputs, in room-ID order.
    private static func rooms(in dirty: DirtySet) -> [RoomId] {
        let rooms = inputs.flatMap { dirty.scopes(of: $0) }.compactMap { scope -> RoomId? in
            switch scope.room {
            case .inside(let room): room
            case .outsideRooms: nil
            }
        }
        return Set(rooms).sorted()
    }

    /// The digest of a room's child edges and closure.
    private static func digest(edges: [SpaceEdgeValue], closure: [RoomNid: Int64]) -> ProjectionDigest {
        var digester = ProjectionDigester()
        for edge in edges.sorted(by: { $0.child < $1.child }) {
            digester.add(edge.child.value)
            digester.add(edge.origin.rawValue)
            digester.add(edge.order?.rawValue ?? "")
            digester.add(edge.timestamp)
        }
        digester.add(-1)
        for (room, depth) in closure.sorted(by: { $0.key < $1.key }) {
            digester.add(room.value)
            digester.add(depth)
        }
        return digester.finish()
    }
}
