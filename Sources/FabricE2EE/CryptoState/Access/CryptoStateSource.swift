package import FabricCore
package import FabricStore

/// A transaction the `CryptoState/` repositories can read through: a reader snapshot or the owner's write
/// transaction (EI E1).
///
/// Read-only paths (pre-decryption, trust evaluation) hold a `ReadTransaction` and have no way to write
/// back; mutating paths read the state they change inside the same `WriteTransaction`. Every repository
/// read is generic over this protocol so the two see the same decoding, including the per-row codec version
/// of sealed crypto state.
///
/// ```swift
/// let lookup = try OlmSessionStore.session(id, in: snapshot)   // borrowing ReadTransaction
/// let same = try OlmSessionStore.session(id, in: txn)          // inside the owner's write
/// ```
package protocol CryptoStateSource: ~Copyable {
    /// Runs a query; in a write transaction it sees the transaction's own writes.
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    /// Opens a value sealed for one row of one column; a value moved from another row is `corruptRow`.
    func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8]
    /// The room's interned integer, if the store has interned it (a read never interns).
    func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid>
}

/// A reader snapshot (any process) serves crypto-state reads.
extension ReadTransaction: CryptoStateSource {}

/// The owner's write transaction serves crypto-state reads of the state it is about to change.
extension WriteTransaction: CryptoStateSource {}
