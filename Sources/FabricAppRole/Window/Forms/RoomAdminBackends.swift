package import FabricAPI
package import FabricCore
internal import FabricJSON
internal import FabricProtocol
package import FabricRuntime
package import FabricPresentation
internal import FabricSearch
internal import Foundation
package import FabricStore
package import FabricSync
package import FabricUI
package import FabricWork
internal import os

/// The room forms of ES 1.8.1 beyond New Room, Join Room and Room Info, as FabricUI's protocols ask for them: Invite
/// (`sync.membership` invites on the room's lane, DC 12.1, with DC 14.6's people search suggesting whom), the profile
/// lookup of a user's profile, Report (`POST …/report` as a `sync.roomAdmin` intent, DC 12.1), the room upgrade
/// (`RoomUpgrader`) and the space explorer (DC 9.6's `/hierarchy` cache in the owner, and joins on each room's lane).
/// Invite, Report and the upgrade follow their intents through the account's change feed and answer only once the
/// server did (`IntentFollower`).
///
/// ```swift
/// let invite = InviteModel(room: room, inviter: admin.inviter, people: admin.people(for: capabilities.current), time: time)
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
    /// The account's UI feed, which the relay keeps moving whoever owns the store.
    private let feed: ChangeFeed
    /// The request coordinator.
    private let sender: any RequestSender
    /// The account's owner, when this process owns it.
    private let owner: OwnerAccess
    /// The process's clocks.
    private let time: TimeSource
    /// The account's searches, whose people search Invite suggests from.
    private let searches: AccountSearches
    /// The directory reader of the account's device.
    private let directory: DirectoryReader
    /// Serialises a directory setting even when its Settings card closes and is reopened.
    let directoryChanges = DirectoryListingChanges()

    /// The backends of `account`, whose user is `user`, following their commands through `readers` and `feed`.
    package init(
        account: AccountKey, user: UserId, commands: any CommandSubmitter, readers: ReaderPool, feed: ChangeFeed, sender: any RequestSender,
        owner: OwnerAccess, time: TimeSource, searches: AccountSearches, directory: DirectoryReader
    ) {
        self.account = account
        self.user = user
        self.commands = commands
        self.readers = readers
        self.feed = feed
        self.sender = sender
        self.owner = owner
        self.time = time
        self.searches = searches
        self.directory = directory
    }

    /// Invite.
    package var inviter: any RoomInviting {
        CommandInviter(
            user: user, commands: commands, readers: readers, follower: IntentFollower(readers: readers, feed: feed),
            dismissal: FailedIntentDismissal(owner: owner))
    }

    /// Invite's people search for an account of `capabilities`: the local people directory first, then the server's
    /// user directory, and a typed user ID through its profile (DC 14.6, SEARCH-06). A guest is not offered the user
    /// directory (`/user_directory/search` is not on `guest_access.md`'s list, ES 1.4.7), so its search asks the
    /// server for profiles only and never meets the coordinator's guest refusal. Damage the query finds in the local
    /// tables requests their rebuild through the account's owner (DC 14.8, `AccountSearchDamage`).
    package func people(for capabilities: AccountCapabilities) -> any PeopleFinding {
        switch capabilities.availability(of: .searchUsers) {
        case .offered: searches.people
        case .needsFullAccount, .notOfferedByServer: PeopleSearch(directory: searches.directory, server: ProfilesOnly(profiles: searches.profiles))
        }
    }

    /// The server side of people search, which also reads the profile a profile view shows (ES `profile.yaml`).
    package var profiles: ServerPeopleDirectory {
        searches.profiles
    }

    /// Room Settings › Moderation's Unban (DESIGN 3.18.8): `sync.membership` unban on the room's lane, refused before
    /// queueing when the room's rules deny it.
    package var unbanner: any RoomUnbanning {
        RoomUnbanner(moderation: RoomModeration(user: user, commands: commands, readers: readers))
    }

    /// Report.
    package var reporter: any Reporting {
        CommandReporter(commands: commands, follower: IntentFollower(readers: readers, feed: feed), owner: owner)
    }

    /// Room Settings' upgrade: the room's plan and its submission (DC 9.8, the A31 repair).
    package var upgrader: RoomUpgrader {
        RoomUpgrader(user: user, readers: readers, feed: feed, commands: commands)
    }

    /// The space explorer for an account whose token is of `access`.
    package func spaces(access: TokenAccess) -> any SpaceBrowsing {
        HierarchyBrowser(
            account: account, user: user, commands: commands, readers: readers, sender: sender, owner: owner, time: time,
            joins: JoinWatch(readers: readers, feed: feed, own: user, access: access))
    }

    /// Room Settings' Permissions, addresses, directory listing, server ACL and policy server (W14.10).
    package var roomSettings: RoomSettingsAdmin {
        RoomSettingsAdmin(
            user: user, commands: commands, readers: readers, follower: IntentFollower(readers: readers, feed: feed), directory: directory, sender: sender)
    }

    /// Add to Space and Remove from Space (W14.10, R058, R139): the space's `m.space.child` and, where the account may,
    /// the room's `m.space.parent`, queued as shared-document edits on their own lanes.
    package var spacePlacement: SpacePlacing {
        SpacePlacing(user: user, commands: commands, readers: readers)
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
            Log.ui.error("a room's type could not be read: \(cases: error)")
            return false
        }
    }
}

/// Invites through `sync.membership` on the room's lane; someone the store already shows joined or invited is answered
/// at once. Each invitation is followed until the server answered it (`IntentFollower`): invited once the server took it,
/// or the server's refusal by its code (`M_INVITE_BLOCKED` for someone who blocks invitations, `invite_permission.md`),
/// so the form never says "Invited" for an invitation the server refused; while the invitation waits or is retried the
/// form keeps waiting, within its own limit. A refused invitation is removed from the room's lane once it was read for
/// the user (`FailedIntentDismissal`), so the room's later sends do not wait behind it.
nonisolated private struct CommandInviter: RoomInviting {
    /// The account's user.
    let user: UserId
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's reader pool.
    let readers: ReaderPool
    /// Follows each invitation's intent.
    let follower: IntentFollower
    /// Removes a refused invitation from the room's lane.
    let dismissal: FailedIntentDismissal

    /// Invites `invitee` and answers once the server did.
    func invite(_ invitee: UserId, to room: RoomId) async -> InviteOutcome {
        let facts = RoomFacts(account: user)
        let membership = try? await readers.read { snapshot throws(StoreFailure) in
            try facts.members(of: room, in: snapshot).members.first { $0.user == invitee }?.membership
        }.value
        switch membership {
        case .some(.join), .some(.invite): return .alreadyMember
        case .some(.knock), .some(.leave), .some(.ban), .some(.unknown), .none: break
        }
        let receipt: CommandReceipt
        do {
            receipt = try await commands.submit(try RoomCommands.command(MembershipCommand(room: room, action: .invite(invitee)), lane: .serial(.room(room))))
        } catch {
            Log.ui.error("an invitation could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
        let intent = IntentID(receipt.id)
        switch await follower.end(of: intent, shownBy: MemberInvited(room: room, invitee: invitee, account: user)) {
        case .accepted:
            return .invited
        case .failed(let failure):
            await dismissal.dismiss(intent)
            return .failed(failure)
        case .withdrawn, .stoppedWaiting:
            return .failed(.connection(.cancelled))
        }
    }
}

/// Reports an event, a room or a user to the server's administrators (`report_content.yaml`) as a `sync.roomAdmin`
/// intent (DC 12.1): durable and `userVisible`, so a report made offline is sent once the account is online again, even
/// after a relaunch, one whose answer was lost is sent again (`RoomAdminRequests`), and a guest's ends refused at its
/// request (DC 9.10). The form follows the report until the server answered: sent, or the refusal by its code. A report
/// is taken back only while nothing of it has left this Mac (`IntentControl.cancel`: no committed request bytes, or every
/// attempt ended before a byte was written); once its request may have left it stands. An event's blank reason is left
/// out of the body, where it is optional; a room's and a user's reason is sent as typed, since the specification
/// requires the member there even when blank.
nonisolated private struct CommandReporter: Reporting {
    /// The account's commands.
    let commands: any CommandSubmitter
    /// Follows the report's intent.
    let follower: IntentFollower
    /// The account's owner, which takes a report back.
    let owner: OwnerAccess

    /// Records the report.
    func submit(_ target: ReportTarget, reason: String) async -> ReportSubmission {
        let action: RoomAdminAction =
            switch target {
            case .event(let room, let event): .reportEvent(room, event, reason: reason.isEmpty ? .none : .stated(reason))
            case .room(let room): .reportRoom(room, reason: reason)
            case .user(let user): .reportUser(user, reason: reason)
            }
        do {
            let receipt = try await commands.submit(try RoomCommands.command(RoomAdminCommand(action), lane: .independent))
            return .recorded(ReportTicket(bytes: receipt.id.bytes))
        } catch {
            Log.ui.error("a report could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
    }

    /// How the report ended, once the server answered.
    func end(of ticket: ReportTicket) async -> ReportOutcome {
        guard let id = try? CommandID(bytes: ticket.bytes) else {
            return .failed(.connection(.internalFault))
        }
        switch await follower.end(of: IntentID(id), shownBy: IntentStateOnly()) {
        case .accepted: return .sent
        case .failed(let failure): return .failed(failure)
        case .withdrawn: return .withdrawn
        case .stoppedWaiting: return .failed(.connection(.cancelled))
        }
    }

    /// Removes the report's intent while nothing of it has left this Mac; once its request may have left, or the server
    /// answered, it stands.
    func withdraw(_ ticket: ReportTicket) async -> ReportWithdrawal {
        guard let id = try? CommandID(bytes: ticket.bytes), let runtime = await owner.runtime() else {
            Log.ui.notice("a report could not be taken back: the account is owned elsewhere")
            return .failed
        }
        let control = IntentControl(kinds: runtime.kinds)
        do throws(OwnerWriteFailure) {
            let outcome = try await owner.write { txn throws(StoreFailure) in try control.cancel(IntentID(id), in: &txn) }
            switch outcome {
            case .cancelled: return .withdrawn
            case .bytesFrozen, .attemptInFlight, .alreadySettled: return .alreadyLeft
            case .notThisBuild, .noRow: return .failed
            }
        } catch {
            Log.ui.error("a report could not be taken back: \(cases: error)")
            return .failed
        }
    }
}

/// Placing rooms in spaces and taking them out through `SpacePlacement`, the one headless decision: its edits are queued
/// as `sync.editSharedDocument` commands on each document's lane, so an edit made offline is sent later and merges with
/// what others wrote meanwhile (DC 13.2).
///
/// ```swift
/// let outcome = await admin.spacePlacement.place(room, in: space)
/// ```
nonisolated package struct SpacePlacing: Sendable {
    /// The account's user.
    let user: UserId
    /// The account's commands.
    let commands: any CommandSubmitter
    /// The account's reader pool.
    let readers: ReaderPool

    /// Placing as `user`, recording through `commands` and reading through `readers`; a test hands in a submitter that
    /// records the commands' lanes.
    package init(user: UserId, commands: any CommandSubmitter, readers: ReaderPool) {
        self.user = user
        self.commands = commands
        self.readers = readers
    }

    /// Places `room` in `space`.
    package func place(_ room: RoomId, in space: RoomId) async -> SpacePlacementOutcome {
        let placement = SpacePlacement(user: user)
        return await carryOut { snapshot throws(StoreFailure) in try placement.placing(room, in: space, in: snapshot) }
    }

    /// Takes `room` out of `space`.
    package func remove(_ room: RoomId, from space: RoomId) async -> SpacePlacementOutcome {
        let placement = SpacePlacement(user: user)
        return await carryOut { snapshot throws(StoreFailure) in try placement.removing(room, from: space, in: snapshot) }
    }

    /// Decides in one snapshot with `decide` and queues the plan's edits in order.
    private func carryOut(_ decide: @escaping @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> SpacePlacementDecision) async
        -> SpacePlacementOutcome
    {
        let decision: SpacePlacementDecision
        do {
            decision = try await readers.read(decide).value
        } catch {
            Log.ui.error("a space placement could not be read: \(cases: error)")
            return .failed(.storage)
        }
        guard case .plan(let plan) = decision else {
            if case .refused(let refusal) = decision {
                return .refused(refusal)
            }
            return .failed(.storage)
        }
        do {
            for edit in plan.edits {
                let keyed = try KeyedDocumentEdit(edit)
                _ = try await commands.submit(try RoomCommands.command(EditSharedDocumentCommand(keyed), lane: keyed.lane))
            }
        } catch {
            Log.ui.error("a space placement could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
        return .queued(plan.parent)
    }
}

/// How placing a room in a space, or taking it out, ended.
nonisolated package enum SpacePlacementOutcome: Sendable, Equatable {
    /// The edits are queued; the room's own parent event as this says.
    case queued(ParentHalf)
    /// Nothing was queued, for this reason.
    case refused(SpacePlacementRefusal)
    /// The store could not be read or could not take the edits.
    case failed(RoomAdminFailure)
}

/// The space explorer's pages through DC's `/hierarchy` cache, which only the owner writes; joins queue on each room's
/// lane with the `via` of the edge that lists the room.
///
/// Each answer lists the rooms below the space depth-first, each parent's children in the spec's order (`spaces.md`:
/// a valid `order` by code points, then `origin_server_ts`, then room ID), read from the parents' `children_state`;
/// rooms no listed edge reaches follow in the server's order. A room appears once across the whole walk: a page leaves
/// out what an earlier page listed (`spaces.md`: "a given child room might appear multiple times").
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
    /// Follows a join until the store shows the membership or the server refuses it.
    let joins: JoinWatch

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
        let walk = HierarchyWalk(space: space, rooms: pages.rooms)
        let earlier: Set<RoomId> = after == nil ? [] : Set(pages.pages.dropLast().flatMap(\.response.rooms).map(\.roomId))
        let fresh: Set<RoomId> = after == nil ? Set(pages.rooms.map(\.roomId)) : Set((pages.pages.last?.response.rooms ?? []).map(\.roomId))
        let shown = walk.ordered.filter { fresh.contains($0.room.roomId) && !earlier.contains($0.room.roomId) && $0.room.roomId != space }
        let allowed = shown.flatMap { Self.rooms(in: $0.room.allowedRoomIds) }
        let memberships = await ownMemberships(among: shown.map(\.room.roomId) + allowed)
        let looks = await joinedLooks(of: shown.map(\.room.roomId).filter { memberships.joined.contains($0) })
        let stored = await storedVia(of: shown.filter { $0.via.isEmpty }, below: space)
        let names = Dictionary(pages.rooms.compactMap { room in room.name.map { (room.roomId, UserText($0)) } }, uniquingKeysWith: { first, _ in first })
        let children = shown.map { entry in
            let room = entry.room
            let allowedRooms = Self.rooms(in: room.allowedRoomIds)
            let others = allowedRooms.filter { $0 != space }
            let look = looks[room.roomId]
            return SpaceChild(
                id: room.roomId, name: Self.name(of: room, look: look), topic: room.topic.map(UserText.init),
                memberCount: Int(clamping: room.numJoinedMembers), isSpace: room.roomType == .string("m.space"),
                joined: memberships.joined.contains(room.roomId), via: entry.via.isEmpty ? stored[room.roomId] ?? [] : entry.via,
                joinRule: room.joinRule.map(JoinRule.init(wireValue:)), allowedRooms: allowedRooms,
                inAllowedRoom: others.contains { memberships.joined.contains($0) }, allowedName: others.lazy.compactMap { names[$0] }.first,
                knocked: memberships.knocked.contains(room.roomId), face: look?.face, photo: look?.photo, parent: entry.parent.room)
        }
        let next: String? =
            switch pages.continuation {
            case .more(let token): token.rawValue
            case .complete: nil
            }
        let own = pages.rooms.first { $0.roomId == space }
        return .page(SpaceChildrenPage(children: children, nextBatch: next, spaceAddress: own?.canonicalAlias?.rawValue))
    }

    /// A child's name as a person reads it (the owner's report of 2026-11-24): a conversation the account is in as the
    /// sidebar names it (`look`, the one rule of `RoomTitle`); one it is not in by the name the server gives, else its main
    /// address without "#" and server; nil when it has neither, which the list shows as "Unnamed conversation". Never
    /// the room ID.
    static func name(of room: GetSpaceHierarchyResponseRooms, look: ConversationLook?) -> UserText? {
        if let look {
            return UserText(RoomListText.title(look.title, locale: .current))
        }
        guard room.name?.isEmpty == false || room.canonicalAlias != nil else {
            return nil
        }
        return UserText(RoomListText.unjoinedName(room.name, address: room.canonicalAlias?.rawValue))
    }

    /// How the account's joined `rooms` look in the sidebar, by room; a room the store holds no summary of is left out.
    private func joinedLooks(of rooms: [RoomId]) async -> [RoomId: ConversationLook] {
        let user = user
        let found = try? await readers.read { snapshot throws(StoreFailure) -> [RoomId: ConversationLook] in
            var looks: [RoomId: ConversationLook] = [:]
            for room in rooms {
                if let look = try ConversationLook.read(room, own: user, locale: .current, in: snapshot) {
                    looks[room] = look
                }
            }
            return looks
        }.value
        return found ?? [:]
    }

    /// The room IDs of a chunk's `allowed_room_ids` (v1.15), skipping entries that are not room IDs; none when absent.
    private static func rooms(in value: JSONValue?) -> [RoomId] {
        guard case .array(let entries) = value else {
            return []
        }
        return entries.compactMap { entry in
            guard case .string(let text) = entry else {
                return nil
            }
            return try? RoomId(text)
        }
    }

    /// Queues the join of `child` through the servers its edge names (`appendices.md`: via values "are intended to be
    /// passed along on the ... /join/{roomIdOrAlias} API").
    /// How long a join is followed before it is reported queued: File › Join Room's wait.
    static let outcomeWait = Duration.seconds(10)

    /// Queues the join of `child` and follows it for `outcomeWait`, as File › Join Room does: joined once
    /// the store shows the membership, refused when the server refuses it, queued only when the wait passed first, so a
    /// row says Joined only after the server answered (C-153).
    func join(_ child: SpaceChild) async -> JoinAnswer {
        let receipt: CommandReceipt
        do {
            receipt = try await commands.submit(
                try RoomCommands.command(MembershipCommand(room: child.id, action: .join(via: child.via)), lane: .serial(.room(child.id))))
        } catch {
            Log.ui.error("a join could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
        let intent = IntentID(receipt.id)
        let joins = joins
        let room = child.id
        let activity = Activity.current
        let clock = OpenedClock(time.continuous, activity: activity)
        return await withTrackedTaskGroup(in: activity, of: JoinAnswer.self) { group in
            group.addTask("spaces.joinOutcome") {
                switch await joins.end(of: intent, in: room, known: .otherOrUnknown) {
                case .joined: .joined
                case .refused(let refusal): .refused(refusal)
                case .stoppedWaiting: .queued
                }
            }
            group.addTask("spaces.joinWait") {
                try? await clock.sleep(for: Self.outcomeWait)
                return .queued
            }
            let first = await group.next() ?? .queued
            group.cancelAll()
            return first
        }
    }

    /// Queues the knock on `child` through the servers its edge names, with the person's message as its `reason`.
    func knock(_ child: SpaceChild, reason: StatedReason) async -> JoinAnswer {
        await submit(MembershipCommand(room: child.id, action: .knock(via: child.via), reason: reason), of: child)
    }

    /// Queues `membership` on `child`'s lane; it completes by itself.
    private func submit(_ membership: MembershipCommand, of child: SpaceChild) async -> JoinAnswer {
        do {
            _ = try await commands.submit(try RoomCommands.command(membership, lane: .serial(.room(child.id))))
            return .queued
        } catch {
            Log.ui.error("a join or knock could not be recorded: \(cases: error)")
            return .failed(.storage)
        }
    }

    /// The `via` of the stored `m.space.child` edges naming the entries (DC 9.6's space state of joined spaces), by child:
    /// the edge of the entry's parent in the walk, else the explored space's own; an entry neither names gets none.
    private func storedVia(of entries: [HierarchyEntry], below space: RoomId) async -> [RoomId: [ServerName]] {
        guard !entries.isEmpty else {
            return [:]
        }
        let facts = RoomFacts(account: user)
        let found = try? await readers.read { snapshot throws(StoreFailure) -> [RoomId: [ServerName]] in
            var via: [RoomId: [ServerName]] = [:]
            for entry in entries {
                let parents: [RoomId] =
                    switch entry.parent {
                    case .parent(let parent): [parent, space]
                    case .unreached: [space]
                    }
                for parent in parents where via[entry.room.roomId] == nil {
                    guard case .content(let view) = try facts.state("m.space.child", stateKey: entry.room.roomId.rawValue, of: parent, in: snapshot),
                        let servers = (try? SpaceChildContent(json: view))?.via, !servers.isEmpty
                    else {
                        continue
                    }
                    via[entry.room.roomId] = servers
                }
            }
            return via
        }.value
        return found ?? [:]
    }

    /// The rooms of `rooms` the store shows the account joined to.
    private func ownMemberships(among rooms: [RoomId]) async -> (joined: Set<RoomId>, knocked: Set<RoomId>) {
        let facts = RoomFacts(account: user)
        let found = try? await readers.read { snapshot throws(StoreFailure) -> OwnMemberships in
            var found = OwnMemberships()
            for room in Set(rooms) {
                switch try facts.ownMembership(of: room, in: snapshot) {
                case .known(.joined): found.joined.insert(room)
                case .known(.knocked): found.knocked.insert(room)
                default: break
                }
            }
            return found
        }.value
        return (found?.joined ?? [], found?.knocked ?? [])
    }
}

/// The account's own memberships the space browser reads for a page's children and their allowed rooms.
nonisolated struct OwnMemberships: Sendable {
    /// Rooms the account is joined to.
    var joined: Set<RoomId> = []
    /// Rooms the account asked to join and has no answer for yet.
    var knocked: Set<RoomId> = []
}

/// One room of a hierarchy walk with the edge that reached it.
nonisolated struct HierarchyEntry: Sendable {
    /// The room as the server described it.
    let room: GetSpaceHierarchyResponseRooms
    /// The space whose `children_state` listed it first in the walk, or none for the root and unreached rooms.
    let parent: HierarchyParent
    /// The servers that edge names, empty when it names none.
    let via: [ServerName]
}

/// Which parent reached a room in a hierarchy walk.
nonisolated enum HierarchyParent: Sendable {
    /// This space listed it.
    case parent(RoomId)
    /// No listed edge reached it (the root, or a room the server returned without an edge to it).
    case unreached

    /// The space that listed it, nil when none did.
    var room: RoomId? {
        switch self {
        case .parent(let room): room
        case .unreached: nil
        }
    }
}

/// The rooms of a space's `/hierarchy` pages in the order the explorer lists them: depth-first from the space, each
/// parent's children by `SpaceChildOrder` from its `children_state` (`order`, `origin_server_ts`, room ID), each room
/// once at its first place; rooms no edge reaches follow in the server's order.
nonisolated struct HierarchyWalk: Sendable {
    /// The rooms in the explorer's order.
    let ordered: [HierarchyEntry]

    /// The walk of `rooms` below `space`.
    init(space: RoomId, rooms: [GetSpaceHierarchyResponseRooms]) {
        var described: [RoomId: GetSpaceHierarchyResponseRooms] = [:]
        for room in rooms where described[room.roomId] == nil {
            described[room.roomId] = room
        }
        var ordered: [HierarchyEntry] = []
        var placed: Set<RoomId> = []
        var stack: [HierarchyEdge] = [HierarchyEdge(child: space, parent: .unreached, via: [])]
        while let edge = stack.popLast() {
            guard placed.insert(edge.child).inserted, let room = described[edge.child] else {
                continue
            }
            ordered.append(HierarchyEntry(room: room, parent: edge.parent, via: edge.via))
            stack.append(contentsOf: Self.edges(of: room).reversed())
        }
        for room in rooms where placed.insert(room.roomId).inserted {
            ordered.append(HierarchyEntry(room: room, parent: .unreached, via: []))
        }
        self.ordered = ordered
    }

    /// The `m.space.child` edges of `room`'s `children_state` with a non-empty `via`, in the spec's order.
    private static func edges(of room: GetSpaceHierarchyResponseRooms) -> [HierarchyEdge] {
        var keyed: [(SpaceChildOrder, HierarchyEdge)] = []
        for state in room.childrenState {
            guard case .object(let event) = state, event["type"] == .string("m.space.child"), case .string(let key)? = event["state_key"],
                let child = try? RoomId(key), case .object(let content)? = event["content"], case .array(let servers)? = content["via"]
            else {
                continue
            }
            let via = servers.compactMap { value -> ServerName? in
                guard case .string(let text) = value else {
                    return nil
                }
                return try? ServerName(text)
            }
            guard !via.isEmpty else {
                continue
            }
            let order: SpaceOrderString? =
                switch content["order"] {
                case .string(let text)?: SpaceOrderString(text)
                case .none, .null?, .bool?, .number?, .array?, .object?: nil
                }
            let timestamp: Int64 =
                switch event["origin_server_ts"] {
                case .number(let number)?: (try? number.int64()) ?? 0
                case .none, .null?, .bool?, .string?, .array?, .object?: 0
                }
            keyed.append((SpaceChildOrder(order: order, timestamp: timestamp, room: child), HierarchyEdge(child: child, parent: .parent(room.roomId), via: via)))
        }
        return keyed.sorted { $0.0 < $1.0 }.map(\.1)
    }
}

/// One edge of a hierarchy walk.
nonisolated struct HierarchyEdge: Sendable {
    /// The room the edge leads to.
    let child: RoomId
    /// The space it comes from.
    let parent: HierarchyParent
    /// Its `via`.
    let via: [ServerName]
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
