package import FabricAPI
package import FabricCore
internal import FabricNet
package import FabricPresentation
internal import FabricRuntime
package import FabricStore
package import FabricSync
package import FabricWork
internal import os

/// Following a room upgrade both ways (DC 9.8; `room_upgrades.md` lines 11 to 23; the A32 repairs R040 and R085 and
/// their extra): Go to New Room on a tombstoned room and Go to Earlier Room (or Join Earlier Room) on its successor,
/// with Go to New Room's one gate (`offer(for:access:)`, DESIGN [C60]).
///
/// A room the user is joined to opens with no request, also an old room the room list hides behind its joined
/// successor. Otherwise the join is the shared membership path (`sync.membership` on the room's lane, `MembershipKind`)
/// with `via` set to the server of the event's sender: the tombstone sender for the successor, which
/// `SuccessorJoinCommands` pairs with the settings' migration (`MigrateRoomSettingsCommand`, which waits for the join),
/// and the create event's sender for the predecessor. Each join is followed until the store records it or the server
/// refused it (`JoinWatch`), and the answer names where the window goes: the successor at its live end, the predecessor
/// at `predecessor.event_id`, else at its tombstone, else at its live end. Selecting the room is the window's.
///
/// ```swift
/// if case .join = await upgrades.offer(for: room, access: .member) { showGoToNewRoom() }
/// if case .joined(let destination) = await upgrades.goToSuccessor(from: room, access: .member) { open(destination) }
/// ```
nonisolated package struct RoomUpgradeNavigation: Sendable {
    /// The directory reader of the account's device: the successor's summary and a guest's state read.
    private let directory: DirectoryReader
    /// The account's user.
    private let user: UserId
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The account's UI feed.
    private let feed: ChangeFeed
    /// The account's commands.
    private let commands: any CommandSubmitter

    /// Navigation of the account of `user`, reading through `directory` and `readers`, joining through `commands` and
    /// following the joins on `feed`.
    package init(directory: DirectoryReader, user: UserId, readers: ReaderPool, feed: ChangeFeed, commands: any CommandSubmitter) {
        self.directory = directory
        self.user = user
        self.readers = readers
        self.feed = feed
        self.commands = commands
    }

    /// The upgrade links of `room` as the store holds them; none when the store cannot be read.
    package func links(of room: RoomId) async -> RoomUpgradeLinks {
        let user = user
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try RoomUpgradeLinks.read(room, account: user, in: snapshot) }.value
        } catch {
            Log.ui.error("a room's upgrade links could not be read: \(String(describing: error), privacy: .public)")
            return RoomUpgradeLinks(successor: nil, predecessor: nil)
        }
    }

    /// What the bar of the tombstoned `room` offers an account of `access` (Go to New Room's gate): the successor's
    /// summary is read through the tombstone sender's server for a full account, and its guest access by a state read
    /// for a guest, only when the user is not joined to the successor.
    package func offer(for room: RoomId, access: TokenAccess) async -> SuccessorOffer {
        guard let successor = await links(of: room).successor else {
            return .none
        }
        guard !successor.isJoined else {
            return .open(successor.room)
        }
        return SuccessorGate.offer(for: successor, facts: await facts(for: successor, access: access))
    }

    /// Go to New Room on the tombstoned `room`: the successor at once when the user is joined to it; otherwise the join
    /// through the tombstone sender's server and the settings' migration, followed until the join is recorded or
    /// refused.
    package func goToSuccessor(from room: RoomId, access: TokenAccess) async -> UpgradeNavigation {
        guard let successor = await links(of: room).successor else {
            return .noLink
        }
        if successor.isJoined {
            return .open(.successor(successor.room))
        }
        let pair = SuccessorJoinCommands(predecessor: room, successor: successor.room, tombstoneSender: successor.tombstoneSender)
        let receipt: CommandReceipt
        do {
            receipt = try await commands.submit(try RoomCommands.command(pair.join, lane: .serial(.room(successor.room))))
            _ = try await commands.submit(try RoomCommands.command(pair.migration, lane: .independent))
        } catch {
            Log.ui.error("a successor join could not be recorded: \(String(describing: error), privacy: .public)")
            return .notRecorded
        }
        switch await JoinWatch(readers: readers, feed: feed, own: user, access: access).end(of: IntentID(receipt.id), in: successor.room, known: .otherOrUnknown) {
        case .joined: return .joined(.successor(successor.room))
        case .refused(let refusal): return .refused(refusal)
        case .stoppedWaiting: return .stoppedWaiting
        }
    }

    /// Go to Earlier Room (or Join Earlier Room) on `room`: the old room at its target at once when the user is joined
    /// to it; otherwise, only because the user asked, the join through the create event's sender's server, followed
    /// until it is recorded or refused, and then the target as the store holds it after the join.
    package func goToPredecessor(from room: RoomId, access: TokenAccess) async -> UpgradeNavigation {
        guard let predecessor = await links(of: room).predecessor else {
            return .noLink
        }
        if predecessor.isJoined {
            return .open(.predecessor(predecessor.room, at: predecessor.target))
        }
        let join = MembershipCommand(room: predecessor.room, action: .join(via: predecessor.via))
        let receipt: CommandReceipt
        do {
            receipt = try await commands.submit(try RoomCommands.command(join, lane: .serial(.room(predecessor.room))))
        } catch {
            Log.ui.error("a predecessor join could not be recorded: \(String(describing: error), privacy: .public)")
            return .notRecorded
        }
        switch await JoinWatch(readers: readers, feed: feed, own: user, access: access).end(of: IntentID(receipt.id), in: predecessor.room, known: .otherOrUnknown) {
        case .joined:
            let target = await links(of: room).predecessor?.target ?? predecessor.target
            return .joined(.predecessor(predecessor.room, at: target))
        case .refused(let refusal): return .refused(refusal)
        case .stoppedWaiting: return .stoppedWaiting
        }
    }

    /// The facts Go to New Room's gate reads for `successor`: the server's stored versions and room versions, a full
    /// account's summary of the successor (through the summary gate of `DirectoryReader.summary(of:via:)`; any failure
    /// leaves it unread), a guest's state read, and which of the summary's allowed rooms the user is joined to or the
    /// store knows by name.
    private func facts(for successor: SuccessorLink, access: TokenAccess) async -> SuccessorFacts {
        let stored = await serverFacts()
        let summary: SuccessorSummary
        let guestAccess: SuccessorGuestAccess
        switch access {
        case .member:
            do {
                summary = .read(try await directory.summary(of: .room(successor.room), via: successor.via))
            } catch {
                summary = .notRead
            }
            guestAccess = .unknown
        case .guest:
            summary = .notRead
            guestAccess = await directory.guestAccess(of: successor.room)
        }
        let allowed: [RoomId] =
            switch summary {
            case .read(let read): read.allowedRooms
            case .notRead: []
            }
        let standing = await standing(of: allowed)
        return SuccessorFacts(
            access: access, server: user.server, versions: stored.versions, roomVersions: ServerRoomVersions.from(stored.capabilities), summary: summary,
            guestAccess: guestAccess, joinedRooms: standing.joined, namedRooms: standing.named)
    }

    /// The account's stored server facts; nothing known when the store cannot be read.
    private func serverFacts() async -> ServerFactValues {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value.values
        } catch {
            Log.ui.error("stored server facts unreadable: \(String(describing: error), privacy: .public)")
            return .neverFetched
        }
    }

    /// Which of `rooms` the store shows the user joined to, and which it holds a summary (a name) of; none when the
    /// store cannot be read.
    private func standing(of rooms: [RoomId]) async -> AllowedRoomStanding {
        guard !rooms.isEmpty else {
            return AllowedRoomStanding(joined: [], named: [])
        }
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> AllowedRoomStanding in
                var joined: Set<RoomId> = []
                var named: Set<RoomId> = []
                for room in rooms {
                    if case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) {
                        joined.insert(room)
                    }
                    if case .summarised = try RoomSummaryRead.summary(of: room, in: snapshot) {
                        named.insert(room)
                    }
                }
                return AllowedRoomStanding(joined: joined, named: named)
            }.value
        } catch {
            Log.ui.error("allowed rooms unreadable: \(String(describing: error), privacy: .public)")
            return AllowedRoomStanding(joined: [], named: [])
        }
    }
}

/// Which of a restricted successor's allowed rooms the user is in, and which the store can name.
nonisolated private struct AllowedRoomStanding: Sendable {
    /// Joined.
    let joined: Set<RoomId>
    /// Summarised.
    let named: Set<RoomId>
}

/// Where following an upgrade leads.
nonisolated package enum UpgradeDestination: Sendable, Equatable {
    /// The successor, at its live end.
    case successor(RoomId)
    /// The predecessor, at this place.
    case predecessor(RoomId, at: PredecessorTarget)
}

/// How following an upgrade ended.
nonisolated package enum UpgradeNavigation: Sendable, Equatable {
    /// The user is joined already: the window opens the destination, and nothing was sent.
    case open(UpgradeDestination)
    /// The join is recorded: the window opens the destination.
    case joined(UpgradeDestination)
    /// The server refused the join.
    case refused(JoinRefusal)
    /// The join could not be recorded.
    case notRecorded
    /// The join is queued, but nobody waits for it any more.
    case stoppedWaiting
    /// The room names no such room.
    case noLink
}
