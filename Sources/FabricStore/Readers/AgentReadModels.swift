package import FabricCore

/// An account-wide read model agent access may vend (agent access 6.0, 4.10; CR-W12-53 (6)): room lists, searches,
/// counts and the account's own facts. An explicit list: the package that adds the first tool needing a model declares
/// the conformance beside the model, applying the scope's room filter inside its query, and that tool's scenario file
/// declares its leak probe; the two are the model's registration. A model is built from the account's readers and the
/// grant's room filter, never a writer, so it can only read.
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

/// What an agent read model is built over (agent access 6.0): the account whose store it reads (so a model that asks
/// EI's trust graph about a message's sending device names this device's account), the account's reader pool, the
/// build's data migrations (so a repository reports the same "migrating" state the interface's does) and the grant's
/// room filter, which an account-wide model applies inside its query.
package struct AccountReadScope: Sendable {
    /// The account.
    package let account: AccountKey
    /// The account's reader pool.
    package let readers: ReaderPool
    /// The build's data migrations with their readiness.
    package let migrations: DataMigrationCatalog
    /// Which rooms the grant shows.
    package let rooms: GrantRoomFilter

    /// A scope of `account` over `readers`, reporting `migrations`, showing the rooms `rooms` allows.
    package init(account: AccountKey, readers: ReaderPool, migrations: DataMigrationCatalog, rooms: GrantRoomFilter) {
        self.account = account
        self.readers = readers
        self.migrations = migrations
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
