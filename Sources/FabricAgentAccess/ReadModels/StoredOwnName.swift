package import FabricCore
package import FabricStore
internal import FabricE2EE
internal import FabricJSON
internal import FabricSync

/// The account's own display name as its stored rooms show it (agent access 15.1, 15.12): the `displayname` of the
/// account's own member event in the first joined room of the room list that has one, the name `list_accounts` shows
/// and `get_my_profile` falls back to when the server does not answer. Only rooms the grant shows are read (4.10), so a
/// name the user set only in a hidden room never reaches an output.
///
/// ```swift
/// let name = try await context.account().read(StoredOwnName.self).displayName()
/// ```
package struct StoredOwnName: AgentReadable {
    /// The account's readers, migrations and the grant's room filter.
    private let scope: AccountReadScope

    /// The name over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// How many room-list rows the read looks through.
    static let rowsRead = 50

    /// The display name, or `nil` when no shown joined room's own member event names one.
    package func displayName() async throws(StoreFailure) -> UserText? {
        guard let limit = try? PageLimit(Self.rowsRead) else {
            return nil
        }
        let rows = try await RoomListPages(reader: RepositoryReader(readers: scope.readers, area: .roomList, migrations: scope.migrations))
            .firstPage(limit: limit).value.items.map(\.room)
        let rule = scope.rooms
        return try await scope.readers.read { snapshot throws(StoreFailure) -> UserText? in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                return nil
            }
            let facts = RoomFacts(account: user)
            for room in rows {
                guard try RoomVisibilityReading.read(room, in: snapshot).shown(in: [.joined], under: rule),
                    case .content(let content) = try facts.state("m.room.member", stateKey: user.rawValue, of: room, in: snapshot),
                    let name = try? content.decode(String.self, at: "displayname"), !name.isEmpty
                else {
                    continue
                }
                return UserText(name)
            }
            return nil
        }.value
    }
}
