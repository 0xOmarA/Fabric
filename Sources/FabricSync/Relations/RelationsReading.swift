package import FabricCore
package import FabricStore

/// What the relations formulas read through: the writer's transaction (incremental `apply`, `rebuild`) or a
/// reader's snapshot (the audit's `digest`, poll folds).
///
/// One set of per-key formulas serves every path (DC 4.1), so the formulas are generic over this protocol
/// instead of being written twice. The two conformances differ only where a write transaction may write:
/// `target(_:from:)` interns an unknown relation target in a transaction and only looks it up in a
/// snapshot, so a digest never writes and a target the snapshot has not interned reads as `notInterned`.
///
/// ```swift
/// func count<Store: RelationsReading & ~Copyable>(in store: borrowing Store) throws(StoreFailure) -> Int { ... }
/// ```
package protocol RelationsReading: ~Copyable {
    /// Runs a query.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Opens a value sealed for this row of this column.
    func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8]
    /// The event ID behind an integer.
    func identifier(of event: EventNid) throws(StoreFailure) -> InternLookup<EventId>
    /// The room ID behind an integer.
    func identifier(of room: RoomNid) throws(StoreFailure) -> InternLookup<RoomId>
    /// Whether the user ID is interned.
    func lookup(_ user: UserId) throws(StoreFailure) -> InternLookup<UserNid>
    /// Whether the event ID is interned, with its container room.
    func lookup(_ event: EventId) throws(StoreFailure) -> InternLookup<EventReference>
    /// The relation target `target` named by an event of `room`: interned with `room` as its container when
    /// the store may write, looked up otherwise.
    func target(_ target: EventId, from room: RoomNid) throws(StoreFailure) -> RelationTargetReference
    /// The plaintext of an encrypted event from `source`, through the overload that matches this reader.
    func plaintext(of event: EventNid, from source: any RelationPlaintextSource) throws(StoreFailure)
        -> RelationPlaintext
}

/// The writer's transaction interns unknown targets, so every relation row it writes names an integer.
extension WriteTransaction: RelationsReading {
    /// Interns `target` with `room` as its container if needed (bookkeeping, no dirty mark).
    package func target(_ target: EventId, from room: RoomNid) throws(StoreFailure) -> RelationTargetReference {
        .interned(try intern(target, receivedIn: room))
    }

    /// The transaction overload of `source`.
    package func plaintext(of event: EventNid, from source: any RelationPlaintextSource) throws(StoreFailure)
        -> RelationPlaintext
    {
        try source.plaintext(of: event, in: self)
    }
}

/// A reader's snapshot never writes: an unknown target stays `notInterned`.
extension ReadTransaction: RelationsReading {
    /// Looks `target` up without interning it.
    package func target(_ target: EventId, from room: RoomNid) throws(StoreFailure) -> RelationTargetReference {
        switch try lookup(target) {
        case .interned(let reference): .interned(reference)
        case .notInterned: .notInterned(target)
        }
    }

    /// The snapshot overload of `source`.
    package func plaintext(of event: EventNid, from source: any RelationPlaintextSource) throws(StoreFailure)
        -> RelationPlaintext
    {
        try source.plaintext(of: event, in: self)
    }
}

/// A relation target as one reader sees it.
///
/// A write transaction always produces `interned`; `notInterned` exists only in snapshots, where it makes a
/// digest differ from any stored row (a stored row always names an interned target), which is exactly what
/// the audit must report.
package enum RelationTargetReference: Sendable, Hashable {
    /// The target's integer and the room it was first received in.
    case interned(EventReference)
    /// The snapshot holds no integer for the target.
    case notInterned(EventId)

    /// The interned reference, or the invariant failure of a write path that met an un-interned target.
    func requireInterned() throws(StoreFailure) -> EventReference {
        switch self {
        case .interned(let reference):
            return reference
        case .notInterned:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "relations: a written target is not interned"))
        }
    }
}
