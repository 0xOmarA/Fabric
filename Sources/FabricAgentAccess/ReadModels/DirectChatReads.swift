package import FabricCore
internal import FabricE2EE
package import FabricStore
internal import FabricSync

/// The account's existing direct chats as `search_people` reports them (agent access 15.7, 6.0): the most recently
/// active direct room shared with one person alone (`DirectRooms.existing`, the lookup File > New Message uses), and
/// only when the grant shows it (4.10), so a hidden encrypted chat reads exactly like no chat.
///
/// ```swift
/// let chat = try await context.account().read(DirectChatReads.self).chat(with: bob)
/// ```
package struct DirectChatReads: AgentReadable {
    /// The account's readers, migrations and the grant's room filter.
    private let scope: AccountReadScope

    /// The reads over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// The direct chat with `person` alone that the account joined or was invited to and the grant shows, or `nil`.
    package func chat(with person: UserId) async throws(StoreFailure) -> RoomId? {
        let rule = scope.rooms
        return try await scope.readers.read { snapshot throws(StoreFailure) -> RoomId? in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot),
                case .existing(let room) = try DirectRooms.existing(with: person, account: user, presence: .joinedOrInvited, in: snapshot),
                try RoomVisibilityReading.read(room, in: snapshot).shown(in: Set(OwnMembership.allCases), under: rule)
            else {
                return nil
            }
            return room
        }.value
    }
}
