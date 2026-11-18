package import FabricCore
package import FabricStore
internal import FabricE2EE

/// The people the user shares a conversation with that the grant shows (agent access 4.10, 15.7): what Fabric's own
/// store may say about a person under a grant. A person whose only shared conversations the grant hides is not a
/// contact: people search never lists them from the store, so a program cannot learn from it that they are in a hidden
/// conversation. The server's user directory and a typed full ID's profile are not the store's knowledge and are not
/// filtered here. Under a grant that hides nothing a contact is anyone sharing a joined conversation with the user, as
/// before.
///
/// ```swift
/// let contacts = try await account.read(SharedPeople.self).sharing([bob, carol])   // [carol] when bob's rooms are hidden
/// ```
package struct SharedPeople: AgentReadable {
    /// The account's readers.
    private let readers: ReaderPool
    /// The grant's room filter.
    private let rooms: GrantRoomFilter

    /// The reads over `scope`'s readers and room filter.
    package init(scope: AccountReadScope) {
        readers = scope.readers
        rooms = scope.rooms
    }

    /// Those of `people` with whom the user shares a joined conversation the grant shows: any joined conversation when
    /// the grant shows every room, never a person the store shows in no joined conversation with the user (a typed
    /// stranger is no contact, and the other-server rule of agent access 6.2 reads this answer).
    package func sharing(_ people: [UserId]) async throws(StoreFailure) -> Set<UserId> {
        let rooms = rooms
        return try await readers.read { snapshot throws(StoreFailure) -> Set<UserId> in
            guard case .bound(let own) = try IdentityBindingStore.user(in: snapshot) else {
                return []
            }
            let facts = RoomFacts(account: own)
            var shared = Set<UserId>()
            for person in people {
                for room in try MutualRooms.local(with: person, as: own, in: snapshot) {
                    if case .unencryptedOnly = rooms, case .encrypted = try facts.encryption(of: room, in: snapshot) {
                        continue
                    }
                    shared.insert(person)
                    break
                }
            }
            return shared
        }.value
    }
}
