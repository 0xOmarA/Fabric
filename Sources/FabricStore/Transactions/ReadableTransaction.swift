package import FabricCore

/// Snapshot queries and the matching reads inside a write transaction. Borrowing either
/// keeps the results in one transaction. Only the concrete writer can change the store.
package protocol ReadableTransaction: ~Copyable {
    func query<S: StoreQuery>(_ statement: S, _ bindings: S.Bindings) throws(StoreFailure) -> [S.Row]
    func unseal(_ blob: SealedBlob, column: SealedColumn, rowKey: [UInt8]) throws(StoreFailure) -> [UInt8]

    func lookup(_ room: RoomId) throws(StoreFailure) -> InternLookup<RoomNid>
    func lookup(_ user: UserId) throws(StoreFailure) -> InternLookup<UserNid>
    func lookup(_ event: EventId) throws(StoreFailure) -> InternLookup<EventReference>
    func identifier(of room: RoomNid) throws(StoreFailure) -> InternLookup<RoomId>
    func identifier(of user: UserNid) throws(StoreFailure) -> InternLookup<UserId>
    func identifier(of event: EventNid) throws(StoreFailure) -> InternLookup<EventId>
}

extension ReadTransaction: ReadableTransaction {}
extension WriteTransaction: ReadableTransaction {}
