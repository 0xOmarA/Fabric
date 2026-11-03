package import FabricCore
internal import FabricE2EE
package import FabricProtocol
package import FabricStore

/// The facts of one room an agent may read (agent access 6.0; DC 9.1, 9.7): its encryption, history visibility, the
/// user's own membership, its version, its members and what the user may do in it (`RoomCapabilities`), read through
/// `RoomFacts` as Room Settings and the composer read them, for the room the grant's resolver returned.
///
/// `RoomFacts` reads as the account's own user, which the store's binding row names (`IdentityBindingStore.user`).
///
/// ```swift
/// let facts = account.room(RoomFactsRepository.self, in: visible)
/// if case .allowed = try await facts.capabilities().sendState(EventType("m.room.name"), stateKey: "") { ... }
/// ```
package struct RoomFactsRepository: AgentRoomReadable {
    /// The room.
    package let room: VisibleRoom
    /// The account's readers.
    private let readers: ReaderPool

    /// The facts of `room` over `scope`'s readers.
    package init(scope: AccountReadScope, room: VisibleRoom) {
        self.room = room
        readers = scope.readers
    }

    /// The room's encryption as its current state records it.
    package func encryption() async throws(StoreFailure) -> RoomEncryption {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.encryption(of: room, in: snapshot) }
    }

    /// The room's history visibility.
    package func historyVisibility() async throws(StoreFailure) -> Knowledge<HistoryVisibility> {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.historyVisibility(of: room, in: snapshot) }
    }

    /// The user's own membership of the room.
    package func ownMembership() async throws(StoreFailure) -> Knowledge<OwnMembershipFact> {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.ownMembership(of: room, in: snapshot) }
    }

    /// The room's version.
    package func roomVersion() async throws(StoreFailure) -> Knowledge<RoomVersion> {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.roomVersion(of: room, in: snapshot) }
    }

    /// The room's members, with how complete the stored list is.
    package func members() async throws(StoreFailure) -> MemberSet {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.members(of: room, in: snapshot) }
    }

    /// What the user may do in the room (DC 9.7).
    package func capabilities() async throws(StoreFailure) -> RoomCapabilities {
        try await read { facts, room, snapshot throws(StoreFailure) in try facts.capabilities(of: room, in: snapshot) }
    }

    /// Runs `body` with the account's `RoomFacts` on one snapshot; a store bound to no user is a broken invariant.
    private func read<Value: Sendable>(
        _ body: @escaping @Sendable (RoomFacts, RoomId, borrowing ReadTransaction) throws(StoreFailure) -> Value
    ) async throws(StoreFailure) -> Value {
        let room = room.id
        return try await readers.read { snapshot throws(StoreFailure) in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "identity_binding has no row; room facts name no user"))
            }
            return try body(RoomFacts(account: user), room, snapshot)
        }.value
    }
}
