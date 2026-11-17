package import FabricCore
package import FabricStore
internal import FabricE2EE
internal import FabricRichText
internal import FabricSync

/// The routing servers of links to messages (agent access 15; DESIGN.md 1.5's Copy Link): `PermalinkServers` read
/// from the store for each conversation, the servers the window's Copy Link names, so a program's link and the
/// window's link to one message are the same text. A body asks only for conversations the grant already showed it (a
/// page of `read_messages`, a row of `list_conversations`, the conversation a send acted in), so no hidden
/// conversation's servers reach an output.
///
/// ```swift
/// let servers = try await account.read(MessageLinkServers.self).via(of: [room])
/// let link = MessageLink.of(event, in: room, via: servers[room] ?? [])
/// ```
package struct MessageLinkServers: AgentReadable {
    /// The account's readers, migrations and the grant's room filter.
    private let scope: AccountReadScope

    /// The servers over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// The servers of each of `rooms`, read in one snapshot; a room the store cannot name servers for routes through
    /// none (a link to it still names the room and the message).
    package func via(of rooms: Set<RoomId>) async throws(StoreFailure) -> [RoomId: [ServerName]] {
        guard !rooms.isEmpty else {
            return [:]
        }
        return try await scope.readers.read { snapshot throws(StoreFailure) -> [RoomId: [ServerName]] in
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                return [:]
            }
            let facts = RoomFacts(account: user)
            var servers: [RoomId: [ServerName]] = [:]
            for room in rooms {
                servers[room] = try PermalinkServers.read(of: room, facts: facts, in: snapshot)
            }
            return servers
        }.value
    }
}

/// The link a tool gives beside a message's event ID (agent access 15): `Permalink.event`, the one writer of the links
/// the window's Copy Link puts on the pasteboard, so `get_message` and the window both read it back.
enum MessageLink {
    /// The link to `event` in `room`, routed through `via`.
    static func of(_ event: EventId, in room: RoomId, via: [ServerName]) -> PermalinkText {
        PermalinkText(Permalink.event(event, in: room, via: via))
    }

    /// The link to `event` in `room`, its servers read through `account` (one store read).
    static func of(_ event: EventId, in room: RoomId, account: AccountReads) async throws(ToolError) -> PermalinkText {
        let model = try await account.read(MessageLinkServers.self)
        let servers: [RoomId: [ServerName]]
        do throws(StoreFailure) {
            servers = try await model.via(of: [room])
        } catch {
            throw ToolError(store: error)
        }
        return of(event, in: room, via: servers[room] ?? [])
    }
}
