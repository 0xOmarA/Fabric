package import FabricCore

/// An account-wide read model receives read-only access. Apply the grant's room filter
/// inside the query so hidden rooms cannot affect the result, including counts.
package protocol AgentReadable: Sendable {
    /// The model over `scope`'s readers, showing only the rooms `scope.rooms` lets the grant see.
    init(scope: AccountReadScope)
}

/// A room-scoped read repository agent access may vend (agent access 6.0, 4.10): it is built only for a room the
/// grant's resolver returned (`VisibleRoom`), so no room-scoped read can reach a room the grant hides. Every
/// room-scoped repository of FabricSync and FabricE2EE a person-facing screen reads conforms; writers never do.
package protocol AgentRoomReadable: Sendable {
    /// The repository of `room` over `scope`'s readers.
    init(scope: AccountReadScope, room: VisibleRoom)
}

/// The account identifies the trust graph. Apply the grant’s room filter in the same snapshot as the data.
package struct AccountReadScope: Sendable {
    /// The account.
    package let account: AccountKey
    /// The account's reader pool.
    package let readers: ReaderPool
    /// Which rooms the grant shows.
    package let rooms: GrantRoomFilter

    /// A scope of `account` over `readers`, showing the rooms `rooms` allows.
    package init(account: AccountKey, readers: ReaderPool, rooms: GrantRoomFilter) {
        self.account = account
        self.readers = readers
        self.rooms = rooms
    }
}

/// Which rooms a grant shows (agent access 4.10): the client's "Include encrypted conversations" choice.
package enum GrantRoomFilter: Sendable, Hashable {
    /// Every room, encrypted ones included.
    case everyRoom
    /// Rooms whose current state has no `m.room.encryption`, and invitations whose stripped state does not show it.
    case unencryptedOnly
}

/// A room the grant's resolver returned (agent access 4.10): the only key a room-scoped read model is built from.
///
/// Its one initialiser is the resolver's (`AccountReads.visibleRoom(_:in:)`, W12.7e), which answers
/// `conversation_not_found` for a room the grant hides exactly as for an unknown one; lint L37 (AA-L7) refuses its
/// construction in tool code.
package struct VisibleRoom: Sendable, Hashable {
    /// The room.
    package let id: RoomId

    /// The room `id`, which the grant's resolver found visible.
    package init(resolvedByGrant id: RoomId) {
        self.id = id
    }
}
