package import FabricAPI
package import FabricCore
internal import FabricJSON
package import FabricRuntime
package import FabricPresentation
internal import FabricSearch
package import FabricStore
internal import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The room forms of ES 1.8.1 beyond New Room, Join Room and Room Info, as FabricUI's protocols ask for them: Invite
/// (`sync.membership` invites on the room's lane, DC 12.1, with DC 14.6's people search suggesting whom), the profile
/// lookup of a user's profile, Report (`POST …/report`, a request through the request
/// coordinator that changes nothing in the account's store) and the space explorer (DC 9.6's `/hierarchy` cache in the
/// owner, and joins on each room's lane).
///
/// ```swift
/// let invite = InviteModel(room: room, inviter: admin.inviter, people: admin.people(for: capabilities.current))
/// ```
nonisolated package struct RoomAdminBackends: Sendable {
    /// The account.
    private let account: AccountKey
    /// The account's user.
    private let user: UserId
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// The account's reader pool.
    private let readers: ReaderPool
    /// The request coordinator.
    private let sender: any RequestSender
    /// The account's owner, when this process owns it.
    private let owner: OwnerAccess
    /// The process's clocks.
    private let time: TimeSource
    /// The account's searches, whose people search Invite suggests from.
    private let searches: AccountSearches

    /// The backends of `account`, whose user is `user`.
    package init(
        account: AccountKey, user: UserId, commands: any CommandSubmitter, readers: ReaderPool, sender: any RequestSender, owner: OwnerAccess,
        time: TimeSource, searches: AccountSearches
    ) {
        self.account = account
        self.user = user
        self.commands = commands
        self.readers = readers
        self.sender = sender
        self.owner = owner
        self.time = time
        self.searches = searches
    }

    /// Invite.
    package var inviter: any RoomInviting {
        CommandInviter(user: user, commands: commands, readers: readers)
    }

    /// Invite's people search for an account of `capabilities`: the local people directory first, then the server's
    /// user directory, and a typed user ID through its profile (DC 14.6, SEARCH-06). A guest is not offered the user
    /// directory (`/user_directory/search` is not on `guest_access.md`'s list, ES 1.4.7), so its search asks the
    /// server for profiles only and never meets the coordinator's guest refusal. Damage the query finds in the local
    /// tables requests their rebuild through the account's owner (DC 14.8, `AccountSearchDamage`).
    package func people(for capabilities: AccountCapabilities) -> any PeopleFinding {
        switch capabilities.availability(of: .searchUsers) {
        case .offered: searches.people
        case .needsFullAccount: PeopleSearch(directory: searches.directory, server: ProfilesOnly(profiles: searches.profiles))
        }
    }

    /// The server side of people search, which also reads the profile a profile view shows (ES `profile.yaml`).
    package var profiles: ServerPeopleDirectory {
        searches.profiles
    }

    /// Report.
    package var reporter: any Reporting {
        ServerReporter(account: account, sender: sender)
    }

    /// The space explorer.
    package var spaces: any SpaceBrowsing {
        HierarchyBrowser(account: account, user: user, commands: commands, readers: readers, sender: sender, owner: owner, time: time)
    }

    /// Whether `room` is a space (its `m.room.create` names the `m.space` type).
    package func isSpace(_ room: RoomId) async -> Bool {
        let facts = RoomFacts(account: user)
        do {
            return try await readers.read { snapshot throws(StoreFailure) -> Bool in
                guard case .content(let view) = try facts.state("m.room.create", of: room, in: snapshot) else {
                    return false
                }
                return (try? view.decode(String.self, at: JSONKey("type"))) == "m.space"
            }.value
        } catch {
            Log.ui.error("a room's type could not be read: \(String(describing: error), privacy: .public)")
            return false
        }
    }
}

/// Invites through `sync.membership` on the room's lane; someone the store already shows joined or invited is answered
/// at once.
nonisolated private struct CommandInviter: RoomInviting {
    /// The account's user.
    let user: UserId
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's reader pool.
    let readers: ReaderPool

    /// Queues the invitation of `invitee`.
    func invite(_ invitee: UserId, to room: RoomId) async -> InviteOutcome {
        let facts = RoomFacts(account: user)
        let membership = try? await readers.read { snapshot throws(StoreFailure) in
            try facts.members(of: room, in: snapshot).members.first { $0.user == invitee }?.membership
        }.value
        switch membership {
        case .some(.join), .some(.invite): return .alreadyMember
        case .some(.knock), .some(.leave), .some(.ban), .some(.unknown), .none: break
        }
        do {
            _ = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .invite(invitee)), lane: .serial(.room(room))))
            return .invited
        } catch {
            Log.ui.error("an invitation could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
    }
}

/// Reports an event, a room or a user to the server's administrators (`report.yaml`): one request through the
/// coordinator, answered as the server answered it.
nonisolated private struct ServerReporter: Reporting {
    /// The account.
    let account: AccountKey
    /// The request coordinator.
    let sender: any RequestSender

    /// Sends the report.
    func report(_ target: ReportTarget, reason: String) async -> ReportOutcome {
        let options = SendOptions(trace: .random())
        let stated: String? = reason.isEmpty ? nil : reason
        do {
            switch target {
            case .event(let room, let event):
                _ = try await sender.send(ReportEvent(roomId: room, eventId: event, request: ReportEventRequest(reason: stated)), scope: .account(account), options: options)
            case .room(let room):
                _ = try await sender.send(ReportRoom(roomId: room, request: ReportRoomRequest(reason: reason)), scope: .account(account), options: options)
            case .user(let user):
                _ = try await sender.send(ReportUser(userId: user, request: ReportUserRequest(reason: reason)), scope: .account(account), options: options)
            }
            return .sent
        } catch {
            return .failed(.connection(ConnectionNotice(error)))
        }
    }
}

/// The space explorer's pages through DC's `/hierarchy` cache, which only the owner writes; joins queue on each room's
/// lane.
nonisolated private struct HierarchyBrowser: SpaceBrowsing {
    /// The account.
    let account: AccountKey
    /// The account's user.
    let user: UserId
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's reader pool.
    let readers: ReaderPool
    /// The request coordinator.
    let sender: any RequestSender
    /// The account's owner.
    let owner: OwnerAccess
    /// The process's clocks.
    let time: TimeSource

    /// The first page of `space` (the cached pages, refetched when stale), or the page after `after`.
    func children(of space: RoomId, after: String?) async -> SpaceChildrenAnswer {
        guard let runtime = await owner.runtime() else {
            return .failed(.storage)
        }
        let cache = SpaceHierarchyCache(sender: sender, account: account, writer: runtime.writer, readers: runtime.readers, time: time)
        let pages: SpaceHierarchyPages
        do {
            pages = after == nil ? try await cache.open(space, trace: .random()) : try await cache.loadMore(space, trace: .random())
        } catch {
            switch error {
            case .network(let failure): return .failed(.connection(ConnectionNotice(failure)))
            case .store: return .failed(.storage)
            }
        }
        let shown = after == nil ? pages.rooms : (pages.pages.last?.response.rooms ?? [])
        let joined = await joinedRooms(among: shown.map(\.roomId))
        let children = shown.filter { $0.roomId != space }.map { room in
            SpaceChild(
                id: room.roomId, name: room.name.map(UserText.init), topic: room.topic.map(UserText.init),
                memberCount: Int(clamping: room.numJoinedMembers), isSpace: room.roomType == .string("m.space"), joined: joined.contains(room.roomId))
        }
        let next: String? =
            switch pages.continuation {
            case .more(let token): token.rawValue
            case .complete: nil
            }
        return .page(SpaceChildrenPage(children: children, nextBatch: next))
    }

    /// Queues the join of `child`.
    func join(_ child: SpaceChild) async -> JoinAnswer {
        do {
            _ = try await commands.submit(try RoomCommands.command(MembershipCommand(room: child.id, action: .join(via: [])), lane: .serial(.room(child.id))))
            return .queued
        } catch {
            Log.ui.error("a join could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage)
        }
    }

    /// The rooms of `rooms` the store shows the account joined to.
    private func joinedRooms(among rooms: [RoomId]) async -> Set<RoomId> {
        let facts = RoomFacts(account: user)
        let joined = try? await readers.read { snapshot throws(StoreFailure) -> Set<RoomId> in
            var joined: Set<RoomId> = []
            for room in rooms {
                if case .known(.joined) = try facts.ownMembership(of: room, in: snapshot) {
                    joined.insert(room)
                }
            }
            return joined
        }.value
        return joined ?? []
    }
}

/// The server side of a guest's people search: profiles only. The user directory is not on the guest's list, so its
/// search finds no one there without asking (ES 1.4.7); a typed user ID still resolves through its profile, which the
/// coordinator reads without a token (ES 1.2.7).
nonisolated private struct ProfilesOnly: PeopleDirectorySource {
    /// The account's profile reads.
    let profiles: ServerPeopleDirectory

    /// No one, without a request.
    func searchDirectory(_ term: UserText, limit: Int) async throws(PeopleDirectoryFailure) -> [DirectoryPerson] {
        []
    }

    /// The profile read.
    func profile(of user: UserId) async -> ProfileLookup {
        await profiles.profile(of: user)
    }
}
