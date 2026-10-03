internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore

/// The edge formula of the space graph (DC 9.6): whether a parent and a child are linked, by which events,
/// and in which order.
///
/// A child edge comes from an `m.space.child` event in a joined space whose content has a non-empty `via`; a
/// redacted or empty-content child event is no edge (rooms M7). A parent edge comes from the child's
/// `m.space.parent` event with a non-empty `via`: a claim, promoted to canonical when it says `canonical` and
/// its sender may send `m.space.child` in the parent (known only when the store holds the parent's state).
/// Claims never place a room under a space in Fabric's display (element-meta#306); only child edges and
/// canonical parents do (`isDisplayed`).
enum SpaceEdges {
    /// The edge between `parent` and `child` from current state, nil when they are not linked.
    static func edge<Store: SummaryReading & ~Copyable>(_ pair: EdgePair, in store: borrowing Store) throws(StoreFailure)
        -> SpaceEdgeValue?
    {
        switch (try childLink(pair, in: store), try parentLink(pair, in: store)) {
        case (.some(let child), .some):
            SpaceEdgeValue(parent: pair.parent, child: pair.child, origin: .both, order: child.order, timestamp: child.timestamp)
        case (.some(let child), .none):
            SpaceEdgeValue(parent: pair.parent, child: pair.child, origin: .child, order: child.order, timestamp: child.timestamp)
        case (.none, .some(let parent)):
            SpaceEdgeValue(parent: pair.parent, child: pair.child, origin: parent.origin, order: nil, timestamp: parent.timestamp)
        case (.none, .none):
            nil
        }
    }

    /// The pairs whose edge may involve `room`: its own child and parent events and its stored edges.
    static func pairs<Store: SummaryReading & ~Copyable>(around room: RoomNid, in store: borrowing Store) throws(StoreFailure)
        -> Set<EdgePair>
    {
        var pairs: Set<EdgePair> = []
        for row in try store.query(SpaceStateQuery.ofType, Parameters(room, SpaceTypes.child)) {
            if let child = try reference(row.stateKey, in: store) {
                pairs.insert(EdgePair(parent: room, child: child))
            }
        }
        for row in try store.query(SpaceStateQuery.ofType, Parameters(room, SpaceTypes.parent)) {
            if let parent = try reference(row.stateKey, in: store) {
                pairs.insert(EdgePair(parent: parent, child: room))
            }
        }
        for edge in try store.query(SpaceEdgeQuery.ofParent, room) + store.query(SpaceEdgeQuery.ofChild, room) {
            pairs.insert(EdgePair(parent: edge.parent, child: edge.child))
        }
        return pairs.filter { $0.parent != $0.child }
    }

    /// The child link of a pair: the parent's `m.space.child` for the child, when the parent is a joined space.
    private static func childLink<Store: SummaryReading & ~Copyable>(_ pair: EdgePair, in store: borrowing Store)
        throws(StoreFailure) -> ChildLink?
    {
        guard try store.query(SpaceRoomQuery.ofRoom, pair.parent).first?.isJoinedSpace == true,
            case .interned(let childID) = try store.identifier(of: pair.child),
            let row = try store.query(SpaceStateKeyQuery.byKey, Parameters(pair.parent, SpaceTypes.child, childID.rawValue)).first,
            let content = try validContent(row).flatMap({ try? SpaceChildContent(json: $0) }), content.via?.isEmpty == false
        else {
            return nil
        }
        return ChildLink(order: content.order.flatMap(SpaceOrderString.init), timestamp: row.timestamp)
    }

    /// The parent link of a pair: the child's `m.space.parent` for the parent.
    private static func parentLink<Store: SummaryReading & ~Copyable>(_ pair: EdgePair, in store: borrowing Store)
        throws(StoreFailure) -> ParentLink?
    {
        guard case .interned(let parentID) = try store.identifier(of: pair.parent),
            let row = try store.query(SpaceStateKeyQuery.byKey, Parameters(pair.child, SpaceTypes.parent, parentID.rawValue)).first,
            let content = try validContent(row).flatMap({ try? SpaceParentContent(json: $0) }), content.via?.isEmpty == false
        else {
            return nil
        }
        guard content.canonical == true, try mayAddChildren(row.sender, in: pair.parent, store: store) else {
            return .claim(timestamp: row.timestamp)
        }
        return .canonical(timestamp: row.timestamp)
    }

    /// Whether `sender` may send `m.space.child` in `space` under the space's stored power levels.
    private static func mayAddChildren<Store: SummaryReading & ~Copyable>(_ sender: UserNid, in space: RoomNid, store: borrowing Store)
        throws(StoreFailure) -> Bool
    {
        guard case .interned(let user) = try store.identifier(of: sender),
            let create = try store.query(StateContentQuery.byKey, Parameters(space, "m.room.create", "")).first,
            let createContent = try create.validContent(),
            let createEvent = try store.query(RelationEventQuery.byNid, create.event).first,
            case .interned(let creator) = try store.identifier(of: createEvent.sender),
            let childType = try? EventType(SpaceTypes.child)
        else {
            return false
        }
        let rules = try StateValidationRules.stored(room: space, in: store).rules
        guard let creators = try? rules.creators(createSender: creator, content: createContent) else {
            return false
        }
        /* The state writer validated a stored power-levels event under the room's version, so a key that does not
           read is absent and the defaults apply (spec: a room without power levels). */
        let levels = try store.query(StateContentQuery.byKey, Parameters(space, "m.room.power_levels", "")).first?.validContent()
            .flatMap { try? rules.powerLevels(from: $0, creators: creators) } ?? rules.powerLevelsWithoutEvent()
        return levels.effectivePower(of: user, creators: creators).satisfies(levels.requiredLevel(toSend: childType, as: .state))
    }

    /// The valid content object of a space state row; bytes that no longer parse are `corruptRow`.
    private static func validContent(_ row: SpaceStateRow) throws(StoreFailure) -> JSONView? {
        guard case .valid = row.validity else {
            return nil
        }
        guard let root = try? JSONDocument.parse(row.raw).root else {
            throw .corruptRow(RowLocation(module: .sync, column: "event.raw", defect: .undecodableJSON))
        }
        return root["content"].flatMap { $0.kind == .object ? $0 : nil }
    }

    /// The room a state key names, interned by a writer; nil for a key that is not a room ID or a room a
    /// snapshot has not interned.
    private static func reference<Store: SummaryReading & ~Copyable>(_ stateKey: String, in store: borrowing Store)
        throws(StoreFailure) -> RoomNid?
    {
        guard let room = try? RoomId(stateKey) else {
            return nil
        }
        switch try store.roomReference(room) {
        case .interned(let nid): return nid
        case .notInterned: return nil
        }
    }
}

/// A parent and a child room.
struct EdgePair: Sendable, Hashable, Comparable {
    /// The parent.
    let parent: RoomNid
    /// The child.
    let child: RoomNid

    /// Orders by parent, then child.
    static func < (lhs: EdgePair, rhs: EdgePair) -> Bool {
        (lhs.parent, lhs.child) < (rhs.parent, rhs.child)
    }
}

/// One `space_edge` row.
struct SpaceEdgeValue: Sendable, Equatable, SQLRowDecodable {
    /// The parent.
    let parent: RoomNid
    /// The child.
    let child: RoomNid
    /// Which events establish the edge.
    let origin: EdgeOrigin
    /// The child event's valid `order`.
    let order: SpaceOrderString?
    /// The child event's `origin_server_ts` (the parent event's for a parent-only edge).
    let timestamp: Int64

    /// An edge from its parts.
    init(parent: RoomNid, child: RoomNid, origin: EdgeOrigin, order: SpaceOrderString?, timestamp: Int64) {
        self.parent = parent
        self.child = child
        self.origin = origin
        self.order = order
        self.timestamp = timestamp
    }

    /// Decodes `parent_nid, child_nid, origin, order_str, edge_ts`; a stored order that no longer validates
    /// is `corruptRow(.outOfRange)`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        parent = try RelationColumns.room(row, 0)
        child = try RelationColumns.room(row, 1)
        origin = try row.code(EdgeOrigin.self, 2)
        order = try row.optionalText(3).map { text throws(StoreFailure) in
            guard let order = SpaceOrderString(text) else {
                throw row.failure(3, .outOfRange)
            }
            return order
        }
        timestamp = try row.int64(4)
    }

    /// Whether the edge places the child under the parent in Fabric's display: claims alone do not.
    var isDisplayed: Bool {
        switch origin {
        case .child, .parentCanonical, .both: true
        case .parentClaim: false
        }
    }
}

/// A child event's contribution to an edge.
private struct ChildLink {
    /// The valid `order`.
    let order: SpaceOrderString?
    /// The event's `origin_server_ts`.
    let timestamp: Int64
}

/// A parent event's contribution to an edge.
private enum ParentLink {
    /// A claim.
    case claim(timestamp: Int64)
    /// A canonical parent whose sender may add children to it.
    case canonical(timestamp: Int64)

    /// The event's `origin_server_ts`.
    var timestamp: Int64 {
        switch self {
        case .claim(let timestamp), .canonical(let timestamp): timestamp
        }
    }

    /// The origin of an edge this link establishes alone.
    var origin: EdgeOrigin {
        switch self {
        case .claim: .parentClaim
        case .canonical: .parentCanonical
        }
    }
}

/// The space event types.
enum SpaceTypes {
    /// `m.space.child`.
    static let child = "m.space.child"
    /// `m.space.parent`.
    static let parent = "m.space.parent"
}
