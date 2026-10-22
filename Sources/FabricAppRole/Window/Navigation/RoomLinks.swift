package import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// What the window does with a link to a room or an event that names its room by alias, and with a link to a room the
/// account has not joined (ES 1.8.2): an alias is resolved by a server query through the account's device
/// (`GET /directory/room/{alias}`, an idempotent read any process may make, backbone 3.4) before anything opens,
/// because a destination holds a room ID; a room the store shows as joined opens at once; any other room is joined only
/// when the user agrees, by `sync.membership` on the room's lane with the link's routing servers, and opens when the
/// store records the join.
///
/// ```swift
/// guard case .room(let room, let via) = await links.resolve(alias) else { showUnknownAlias() }
/// if case .joined = await links.membership(of: room) { show(room) }
/// ```
nonisolated package struct RoomLinks: Sendable {
    /// The directory reader of the account's device.
    private let directory: DirectoryReader
    /// The account's user.
    private let user: UserId
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// The account's commands.
    private let commands: any CommandSubmitter

    /// Links of the account of `user`, resolved through `directory`, read through `readers` and `feed`, joined through
    /// `commands`.
    package init(directory: DirectoryReader, user: UserId, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter) {
        self.directory = directory
        self.user = user
        self.readers = readers
        self.feed = feed
        self.commands = commands
    }

    /// The room `alias` points at, with the servers to join through, or why it is not known.
    package func resolve(_ alias: RoomAlias) async -> AliasResolution {
        do {
            let resolved = try await directory.resolve(alias)
            return .room(resolved.room, via: resolved.servers)
        } catch {
            Log.ui.notice("a room address could not be resolved: \(String(describing: error), privacy: .public)")
            return .unresolved
        }
    }

    /// Whether the store shows the account joined to `room`.
    package func membership(of room: RoomId) async -> LinkMembership {
        let facts = RoomFacts(account: user)
        do {
            let fact = try await readers.read { snapshot throws(StoreFailure) in try facts.ownMembership(of: room, in: snapshot) }.value
            if case .known(.joined) = fact {
                return .joined
            }
            return .notJoined
        } catch {
            Log.ui.error("a room's membership could not be read: \(String(describing: error), privacy: .public)")
            return .notJoined
        }
    }

    /// Queues the join of `room` through `via` for an account whose token is of `access`, and returns once the store
    /// records it, once the server refused it (worded for the access, ES 1.4.7), when the join could not be recorded,
    /// or when the calling task is cancelled first (the queued join still completes by itself). `known` is what the
    /// link's preview said of the room's guest access.
    package func join(_ room: RoomId, via: [ServerName], access: TokenAccess, known: KnownGuestAccess = .otherOrUnknown) async -> LinkJoin {
        let receipt: CommandReceipt
        do {
            receipt = try await commands.submit(
                try RoomCommands.command(MembershipCommand(room: room, action: .join(via: via)), lane: .serial(.room(room))))
        } catch {
            Log.ui.error("a join could not be recorded: \(String(describing: error), privacy: .public)")
            return .notRecorded
        }
        let watch = JoinWatch(readers: readers, feed: feed, own: user, access: access)
        switch await watch.end(of: IntentID(receipt.id), in: room, known: known) {
        case .joined: return .joined
        case .refused(let refusal): return .refused(refusal)
        case .stoppedWaiting: return .stoppedWaiting
        }
    }
}

/// What resolving a room alias found.
nonisolated package enum AliasResolution: Sendable, Equatable {
    /// The room, with the servers that can take a join.
    case room(RoomId, via: [ServerName])
    /// The server does not know the alias, or could not be asked.
    case unresolved
}

/// Whether the account is joined to a linked room.
nonisolated package enum LinkMembership: Sendable, Equatable {
    /// The store shows the account joined.
    case joined
    /// Invited, left, never seen, or unreadable: the room opens only after a join.
    case notJoined
}

/// How joining a linked room ended.
nonisolated package enum LinkJoin: Sendable, Equatable {
    /// The store records the join.
    case joined
    /// The server refused it.
    case refused(JoinRefusal)
    /// The join could not be recorded.
    case notRecorded
    /// The join is queued, but nobody waits for it any more.
    case stoppedWaiting
}
