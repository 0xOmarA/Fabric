package import FabricCore
package import FabricStore

/// A transaction the room facts can be read in: a reader snapshot, or the writer's transaction, which sees
/// its own uncommitted writes (backbone 10.2: `RoomFactsSource` is consumed "inside transactions").
///
/// EI decides encryption over a `ReadTransaction` and prepares shares inside a `WriteTransaction`; both read
/// the same facts through the same functions, so the decision and the send never disagree (C35, C50).
///
/// ```swift
/// let encryption = try facts.encryption(of: room, in: snapshot)   // ReadTransaction
/// let members = try facts.members(of: room, in: txn)              // WriteTransaction
/// ```
package protocol RoomStateQuerying: ~Copyable {
    /// Runs a query.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Whether the room ID is interned.
    func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid>
}

/// Reader snapshots read room facts.
extension ReadTransaction: RoomStateQuerying {}

/// The writer's transaction reads room facts, its own writes included.
extension WriteTransaction: RoomStateQuerying {}
