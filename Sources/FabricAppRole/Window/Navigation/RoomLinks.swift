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
    package let directory: DirectoryReader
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
            Log.ui.notice("a room address could not be resolved: \(cases: error)")
            return .unresolved
        }
    }

    /// Where a link leads for the account, the one membership-aware reading every room and event link goes through
    /// (ES 1.8.2): an alias is resolved by the server first (its servers join the link's `via`), then the store's own
    /// membership decides: joined, invited (shown as the invite, never joined silently), a request someone refused (shown
    /// with the bar that says so), or not joined, which the window
    /// offers for joining through `via` (and W14's preview pane opens in `makeRoomPreview()`'s model).
    package func state(of link: RoomLink) async -> LinkedRoomState {
        let room: RoomId
        let via: [ServerName]
        switch link.room {
        case .room(let id):
            room = id
            via = link.via
        case .alias(let alias):
            switch await resolve(alias) {
            case .room(let id, let servers):
                room = id
                via = Self.unique(link.via + servers)
            case .unresolved:
                return .unresolved
            }
        }
        switch await ownMembership(of: room) {
        case .known(.joined): return .joined(room)
        case .known(.invited): return .invited(room)
        case .known(.left) where await knockRefused(room): return .requestRefused(room)
        case .known(.knocked), .known(.left), .known(.banned), .confirmedAbsent, .unknown, .unavailable: return .notJoined(room, via: via)
        }
    }

    /// Whether someone refused the account's request to join `room` (`RoomFacts.knockRefused`); not when the store cannot
    /// be read.
    private func knockRefused(_ room: RoomId) async -> Bool {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try facts.knockRefused(of: room, in: snapshot) }.value
        } catch {
            Log.ui.error("a room's refused request could not be read: \(cases: error)")
            return false
        }
    }

    /// The direct chat that starting one with `user` reuses (spec appendices: "Clients supporting a form of Canonical
    /// DMs should reuse existing DMs"), by the one lookup every entry point shares (`DirectChatChoices`): a joined chat
    /// `m.direct` files under `user` with `user` its only other member, the most recently active first; else a pending
    /// direct invitation from `user`; else an invited one; else none, when a chat may be created. A store that cannot
    /// be read answers `unreadable`, so nothing is created beside a chat the read could not see.
    package func directChat(with user: UserId) async -> DirectChatLookup {
        let account = self.user
        do {
            let choice = try await readers.read { snapshot throws(StoreFailure) in
                try DirectChatChoices.choice(with: user, account: account, rooms: .everyRoom, in: snapshot)
            }.value
            switch choice {
            case .joined(let room), .invited(let room): return .existing(room)
            case .none: return .none
            case .hidden: return .unreadable
            }
        } catch {
            Log.ui.error("a direct chat could not be looked up: \(cases: error)")
            return .unreadable
        }
    }

    /// The conversation New Message shows for `people` (DESIGN.md 3.17.1): for one person their direct chat, by the
    /// rule `directChat(with:)` applies; for several the group that holds exactly them (`GroupConversations`); none when
    /// nobody is chosen or no such conversation exists, and `unreadable` when the store cannot be read.
    package func conversation(with people: [UserId]) async -> DirectChatLookup {
        guard people.count > 1 else {
            guard let person = people.first else {
                return .none
            }
            return await directChat(with: person)
        }
        let account = user
        let wanted = Set(people)
        do {
            let lookup = try await readers.read { snapshot throws(StoreFailure) in
                try GroupConversations.existing(with: wanted, account: account, in: snapshot)
            }.value
            switch lookup {
            case .existing(let room): return .existing(room)
            case .none: return .none
            }
        } catch {
            Log.ui.error("a group conversation could not be looked up: \(cases: error)")
            return .unreadable
        }
    }

    /// The servers of a link to `room` (spec appendices, "Routing"; `PermalinkServers`), from the room's joined members,
    /// power levels and server ACL as the store holds them; none when the store cannot be read.
    package func permalinkServers(of room: RoomId) async -> [ServerName] {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try PermalinkServers.read(of: room, facts: facts, in: snapshot) }.value
        } catch {
            Log.ui.error("a link's servers could not be read: \(cases: error)")
            return []
        }
    }

    /// The account's own membership of `room` as the store holds it; unknown when it cannot be read.
    private func ownMembership(of room: RoomId) async -> Knowledge<OwnMembershipFact> {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try facts.ownMembership(of: room, in: snapshot) }.value
        } catch {
            Log.ui.error("a room's membership could not be read: \(cases: error)")
            return .unknown(.notYetLoaded)
        }
    }

    /// `servers` without repetitions, first occurrence kept.
    private static func unique(_ servers: [ServerName]) -> [ServerName] {
        var seen: Set<ServerName> = []
        return servers.filter { seen.insert($0).inserted }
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
            Log.ui.error("a room's membership could not be read: \(cases: error)")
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
            Log.ui.error("a join could not be recorded: \(cases: error)")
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

/// Where a room or event link leads for the account.
nonisolated package enum LinkedRoomState: Sendable, Equatable {
    /// The account is joined: the room opens at once.
    case joined(RoomId)
    /// The account is invited: the room opens as its invite, which the user accepts or declines there.
    case invited(RoomId)
    /// Someone refused the account's request to join: the room opens with its bar's "Your request to join wasn't
    /// accepted" and Ask Again where the knock conditions hold, and no join sheet (DESIGN 3.15.3's link table).
    case requestRefused(RoomId)
    /// The account is not in the room (never seen, left, knocked or banned): it can be previewed, or joined through
    /// `via` once the user agreed.
    case notJoined(RoomId, via: [ServerName])
    /// The link named an alias the server does not know or could not be asked about.
    case unresolved
}

/// The direct chat with a person that starting one reuses (New Message, Message, a `chat` link).
nonisolated package enum DirectChatLookup: Sendable, Equatable {
    /// The existing chat with the user.
    case existing(RoomId)
    /// None exists: one may be created.
    case none
    /// The store could not be read: nothing is created.
    case unreadable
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
