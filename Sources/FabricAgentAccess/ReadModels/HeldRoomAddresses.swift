package import FabricCore
package import FabricStore
internal import FabricSync

/// The room an address names, as the store alone knows it (the review of programs and links, 2026-11-17, rows 3 to 6):
/// the one room the store holds whose canonical alias is the address (`KnownRoomAddresses`), nil for none or several.
/// Nothing is asked of any server: a program's address reaches a server only in a join the person allowed
/// (`JoinAddressCommand`).
///
/// ```swift
/// let held = try await account.read(HeldRoomAddresses.self).room(publishing: alias)
/// ```
package struct HeldRoomAddresses: AgentReadable {
    /// The account's readers, migrations and the grant's room filter.
    private let scope: AccountReadScope

    /// The addresses over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// The one held room whose canonical alias is `alias`; nil for none or several.
    package func room(publishing alias: RoomAlias) async throws(ToolError) -> RoomId? {
        do {
            return try await ProcessAccountSources.storedRoom(publishing: alias, in: scope.readers)
        } catch {
            guard case .conversationNotFound = error else {
                throw error
            }
            return nil
        }
    }
}
