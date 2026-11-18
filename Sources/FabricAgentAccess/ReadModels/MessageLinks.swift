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
/// the window's Copy Link puts on the pasteboard, so `get_message` and the window both read it back. None for an event or
/// room whose ID a server chose outside the identifier grammar (`LinkableIdentifier`): the field is then absent, as the
/// window then offers no Copy Link.
enum MessageLink {
    /// The link to `event` in `room`, routed through `via`; `nil` when either ID is not one a link may carry.
    static func of(_ event: EventId, in room: RoomId, via: [ServerName]) -> PermalinkText? {
        Permalink.event(event, in: room, via: via).map(PermalinkText.init)
    }

    /// The link to `event` in `room`, its servers read through `account` (one store read); `nil` as above, with no read.
    static func of(_ event: EventId, in room: RoomId, account: AccountReads) async throws(ToolError) -> PermalinkText? {
        guard Permalink.linkable(event, in: room) else {
            return nil
        }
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

/// What `get_message` reads of the store before it reads or asks for a linked message (agent access 15.18): the room an
/// address names, from the addresses the account's own rooms publish and never from a server; whether the store holds
/// the event in that room; whether the room is encrypted; and whether the account ignores a sender.
package struct LinkedMessageFacts: AgentReadable {
    /// The account's readers, migrations and the grant's room filter.
    private let scope: AccountReadScope

    /// The facts over `scope`.
    package init(scope: AccountReadScope) {
        self.scope = scope
    }

    /// The one room the store holds whose `m.room.canonical_alias` publishes `alias` (`KnownRoomAddresses`), `nil` for
    /// none or for several: a link's address is never looked up on a server, so a program's link cannot make one hear
    /// of it.
    package func room(publishing alias: RoomAlias) async throws(StoreFailure) -> RoomId? {
        let rooms = try await scope.readers.read { snapshot throws(StoreFailure) in try KnownRoomAddresses.rooms(publishing: alias, in: snapshot) }.value
        return rooms.count == 1 ? rooms.first : nil
    }

    /// Whether the store holds `event` as an event of `room` (shown or not), and whether `room` is encrypted.
    package func event(_ event: EventId, in room: RoomId) async throws(StoreFailure) -> (held: Bool, encrypted: Bool) {
        try await scope.readers.read { snapshot throws(StoreFailure) -> (held: Bool, encrypted: Bool) in
            var held = false
            if case .interned(let reference) = try snapshot.lookup(event), case .interned(let container) = try snapshot.identifier(of: reference.container) {
                held = container == room
            }
            guard case .bound(let user) = try IdentityBindingStore.user(in: snapshot) else {
                return (held, false)
            }
            let encrypted: Bool =
                switch try RoomFacts(account: user).encryption(of: room, in: snapshot) {
                case .encrypted: true
                case .unencrypted, .unknown: false
                }
            return (held, encrypted)
        }.value
    }

    /// Whether the account ignores `user` (`m.ignored_user_list`).
    package func ignores(_ user: UserId) async throws(StoreFailure) -> Bool {
        try await scope.readers.read { snapshot throws(StoreFailure) in try IgnoredUsersReading.contains(user, in: snapshot) }.value
    }
}
