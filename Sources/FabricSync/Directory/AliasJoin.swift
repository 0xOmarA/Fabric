package import FabricCore
package import FabricStore

/// What joining a room by its alias comes to once the alias is resolved (DC 9.9: "alias joins resolve to a room ID
/// first and reuse an existing record"; M4).
package enum AliasJoinPlan: Sendable, Equatable {
    /// The store already shows the user joined to the room: nothing is queued, and the room list already has its
    /// one row.
    case alreadyJoined(RoomId)
    /// Queue this join. The room keeps the one record its ID names, so a second route to the same room (the alias,
    /// the ID, an invitation) never makes a second row.
    case join(MembershipCommand)
}

/// Turns a resolved alias into the join to queue.
///
/// ```swift
/// let resolved = try await reader.resolve(alias)
/// let plan = try await readers.read { snapshot throws(StoreFailure) in try AliasJoin.plan(resolved, from: alias, in: snapshot) }.value
/// ```
package enum AliasJoin {
    /// The most servers a join is routed through: enough to survive one that is down, few enough to stay a hint.
    package static let routeLimit = 3

    /// The plan for joining the room `resolved` names, reached through `alias`.
    ///
    /// The join is routed through the alias's own server first and then the servers that answered the
    /// resolution, each once; a room the store shows joined needs no join.
    package static func plan(_ resolved: ResolvedAlias, from alias: RoomAlias, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> AliasJoinPlan {
        if case .interned(let nid) = try snapshot.lookup(resolved.room), case .known(let meta) = try RoomMetaStore.presence(of: nid, in: snapshot),
            meta.ownMembership == .joined
        {
            return .alreadyJoined(resolved.room)
        }
        var route: [ServerName] = []
        for server in [alias.server] + resolved.servers where !route.contains(server) && route.count < routeLimit {
            route.append(server)
        }
        return .join(MembershipCommand(room: resolved.room, action: .join(via: route)))
    }
}

/// The two commands of "join the new room" on a tombstoned room (DC 9.8): the join, routed through the server of
/// the user who sent the tombstone (the only server known to hold the new room), and the migration of the old
/// room's settings, which waits for that join.
///
/// ```swift
/// let commands = SuccessorJoinCommands(predecessor: old, successor: new, tombstoneSender: sender)
/// try await submitter.submit(try Command(commands.join, lane: .serial(.room(new)), origin: .ui))
/// try await submitter.submit(try Command(commands.migration, lane: .independent, origin: .ui))
/// ```
///
/// The join is a `MembershipCommand`, so it goes through the shared membership send path (`MembershipKind`), which
/// sends its server as `via` or `server_name` by the server's advertised versions (`JoinRouting`, N05).
package struct SuccessorJoinCommands: Sendable, Equatable {
    /// The join of the new room.
    package let join: MembershipCommand
    /// The migration of the old room's settings.
    package let migration: MigrateRoomSettingsCommand

    /// The commands for joining `successor` after `predecessor`, whose tombstone `tombstoneSender` sent.
    package init(predecessor: RoomId, successor: RoomId, tombstoneSender: UserId) {
        join = MembershipCommand(room: successor, action: .join(via: [tombstoneSender.server]))
        migration = MigrateRoomSettingsCommand(predecessor: predecessor, successor: successor)
    }
}
