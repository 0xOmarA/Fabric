internal import FabricCore
internal import FabricProtocol
internal import FabricStore

/// The thread assignment formula (DC 8.5 "Thread assignment", relations mode 6, unread U3).
extension RelationFormulas {
    /// Which timeline `event` belongs to.
    ///
    /// An event with its own valid `m.thread` relation is in that thread. Any other relation, and a
    /// redaction, inherits the assignment of the event it points at, computed the same way, so a reaction to
    /// an edit of a thread reply lands in the thread; while that event is not stored the assignment is
    /// `unresolved(waitsOn:)`. A redacted event has lost its relation with its content, so it keeps the
    /// thread it holds a slot in (`thread_item`). Everything else, thread roots included, is `main`.
    mutating func assignment<Store: RelationsReading & ~Copyable>(of event: RelationEvent, in store: borrowing Store)
        throws(StoreFailure) -> EventThreadAssignment
    {
        try assignment(of: event, depth: 0, in: store)
    }

    /// The assignment of `event` reached through `depth` inherited links.
    private mutating func assignment<Store: RelationsReading & ~Copyable>(
        of event: RelationEvent, depth: Int, in store: borrowing Store
    ) throws(StoreFailure) -> EventThreadAssignment {
        switch event.link {
        case .relation(.thread(_, _)):
            guard let row = try row(for: event, in: store) else {
                return .main
            }
            switch row.validity {
            case .valid, .redacted: return .thread(root: row.target)
            case .invalid, .pendingDecryption: return .main
            }
        case .relation(let relation):
            return try inherit(from: relation.target, child: event, depth: depth, in: store)
        case .redacts(let target):
            return try inherit(from: target, child: event, depth: depth, in: store)
        case .none:
            guard case .redacted = event.redaction, let root = try store.query(RelationsSQL.threadRoot, event.nid).first
            else {
                return .main
            }
            return .thread(root: .interned(root))
        }
    }

    /// The assignment `child` inherits from the event `parent` names.
    private mutating func inherit<Store: RelationsReading & ~Copyable>(
        from parent: EventId, child: RelationEvent, depth: Int, in store: borrowing Store
    ) throws(StoreFailure) -> EventThreadAssignment {
        switch try store.target(parent, from: child.room) {
        case .notInterned(let id):
            return .unresolved(waitsOn: .notInterned(id))
        case .interned(let reference):
            guard let stored = try event(reference.nid, in: store) else {
                return .unresolved(waitsOn: .interned(reference.nid))
            }
            guard stored.room == child.room, depth < Self.inheritanceDepth else {
                return .main
            }
            return try assignment(of: stored, depth: depth + 1, in: store)
        }
    }
}
