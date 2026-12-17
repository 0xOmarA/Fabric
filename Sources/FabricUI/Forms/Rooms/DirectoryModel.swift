internal import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricProtocol
package import FabricSync
internal import Foundation

/// One room of a server's public directory.
nonisolated package struct PublicRoomSummary: Sendable, Equatable {
    package let id: RoomId
    /// Its name, when it has one.
    package let name: UserText?
    /// Its topic, when it has one.
    package let topic: UserText?
    /// Its canonical address, when it has one.
    package let alias: RoomAlias?
    /// How many members it has.
    package let memberCount: Int
    /// Whether anyone can read it without joining.
    package let worldReadable: Bool
    /// What the directory says of guests (`guest_can_join`), which words a guest's refused join (ES 1.4.7).
    package let guestAccess: KnownGuestAccess
    /// The chunk's `join_rule`; absent means `public` (`public_rooms_chunk.yaml`: such a room "is assumed to be
    /// `public`"). The directory lists rooms by visibility, not by join rule, so a listed room may be one to knock on
    /// or one that needs an invitation (`_index.md` "Room directory").
    package let joinRule: JoinRule?
    /// The chunk's `guest_can_join` (a required field of a directory chunk), nil where the summary did not come from one.
    package let guestsCanJoin: Bool?

    /// A summary of its parts; the directory's `guest_can_join` is `guestsCanJoin` and, as a guest's refusal reads it,
    /// `guestAccess`, unknown unless given.
    package init(
        id: RoomId, name: UserText?, topic: UserText?, alias: RoomAlias?, memberCount: Int, worldReadable: Bool, joinRule: JoinRule?,
        guestAccess: KnownGuestAccess = .otherOrUnknown, guestsCanJoin: Bool? = nil
    ) {
        self.guestsCanJoin = guestsCanJoin
        self.id = id
        self.name = name
        self.topic = topic
        self.alias = alias
        self.memberCount = memberCount
        self.worldReadable = worldReadable
        self.joinRule = joinRule
        self.guestAccess = guestAccess
    }

    /// The title for both directories and their alphabetical order.
    package var displayName: String {
        name?.revealForDisplay() ?? alias?.rawValue ?? id.rawValue
    }

    /// What the room's join rule lets the user do, by the rule the preview pane shares; a directory entry states no
    /// allowed rooms, so a restricted rule's are not known here.
    package var joinAction: DirectoryJoinAction {
        DirectoryJoinAction(joinRule: joinRule, allowedRooms: [])
    }
}

/// One page of results.
nonisolated package struct DirectoryPage: Sendable, Equatable {
    package let rooms: [PublicRoomSummary]
    /// The token of the next page, absent on the last page.
    package let nextBatch: String?

    package init(rooms: [PublicRoomSummary], nextBatch: String?) {
        self.rooms = rooms
        self.nextBatch = nextBatch
    }
}

/// The answer to a directory search.
nonisolated package enum DirectoryAnswer: Sendable, Equatable {
    /// A page of results.
    case page(DirectoryPage)
    /// The search failed.
    case failed(RoomAdminFailure)
    /// The server refused to show a guest the directory, which it reads without a token (ES 1.4.7, 1.2.7): the read's
    /// own failure, never a session problem.
    case hiddenFromGuests(ServerName)
}

nonisolated package enum JoinAnswer: Sendable, Equatable {
    /// The user is in the room.
    case joined
    /// The join is queued with the room's other work and will complete by itself.
    case queued
    /// It was refused or failed.
    case failed(RoomAdminFailure)
    /// The server refused it, worded for the account's access (ES 1.4.7).
    case refused(JoinRefusal)
}

/// Searches a server's public directory and joins what the user finds.
nonisolated package protocol RoomDirectorySearching: Sendable {
    /// One page of the results of `query`, after the page that ended at `since`.
    func search(_ query: String, since: String?) async -> DirectoryAnswer
    func join(_ room: PublicRoomSummary) async -> JoinAnswer
    /// The account's own standing in `rooms` as its store holds it: a room it is in, asked to join or is banned from.
    func standing(in rooms: [RoomId]) async -> [RoomId: DirectoryStanding]
}

extension RoomDirectorySearching {
    /// A directory that reads no standing.
    package func standing(in rooms: [RoomId]) async -> [RoomId: DirectoryStanding] {
        [:]
    }
}

/// The account's own standing in a listed room, as its store holds it (DESIGN.md 3.16.2: "The account's own
/// membership (a pending knock, a ban, a refused knock) comes from Fabric's store, as for the bar").
nonisolated package enum DirectoryStanding: Sendable, Equatable {
    /// The account is in the room.
    case joined
    /// The account asked to join and has no answer yet.
    case requestPending
    /// The account is banned from the room.
    case banned
    /// The account asked to join and someone refused the request (`RoomFacts.knockRefused`).
    case requestRefused
}

/// What the directory listing is doing, independently of membership actions.
nonisolated package enum DirectoryActivity: Sendable, Equatable {
    /// Nothing runs.
    case idle
    /// The first page of a search is on its way.
    case searching
    /// A further page is on its way.
    case loadingMore
}

/// What went wrong or slow.
nonisolated package enum DirectoryNotice: Sendable, Equatable {
    /// The search or the join failed.
    case failed(RoomAdminFailure)
    /// No answer in time.
    case timedOut
    /// The server does not show its directory to guests: "<server> doesn't show its room directory to guests."
    case hiddenFromGuests(ServerName)
    /// The join was refused, worded for the account's access.
    case joinRefused(JoinRefusal)
    /// The account is not offered this (a guest's search terms, ES 1.4.7); nothing was asked.
    case needsFullAccount(AccountAction)
}

/// What a directory row offers for its room (DESIGN 3.16 "Join rule per row"), the fact the row's button follows.
nonisolated package enum DirectoryOffer: Sendable, Equatable {
    case join
    /// Ask to Join (a knock).
    case askToJoin
    /// The user joined, or queued a join, from this list.
    case joined
    /// The user asked to join, or queued the request, from this list.
    case requestSent
    /// The account's earlier request was refused and the room still lets it ask: "Your request to join wasn't accepted"
    /// with Ask Again (3.16.2, [C60]).
    case requestNotAccepted
    /// Only an invitation lets the user in: no button.
    case needsInvitation
    /// The account is not offered this (a guest's knock, ES 1.4.7).
    case needsFullAccount(AccountAction)
    /// A guest's row that would give Join, in a room whose `guest_can_join` is false: "This conversation doesn't allow
    /// guests" with Create Account… (3.16.2).
    case guestsNotAllowed
    /// The account is banned: "You're banned from this conversation", no button.
    case banned
}

/// The listing and the independent outcome of a Join pressed while the listing is changing.
nonisolated package struct DirectoryState: Sendable, Equatable {
    package var query: String?
    package var rooms: [PublicRoomSummary] = []
    package var nextBatch: String?
    package var activity = DirectoryActivity.idle
    package var listingRetry: DirectoryNotice?
    package var joined: Set<RoomId> = []
    package var standing: [RoomId: DirectoryStanding] = [:]
    package var joiningRoom: RoomId?
    package var noticeRoom: RoomId?
    package var notice: DirectoryNotice?
}

/// Rooms can be joined from the listing. Requests and their optional reasons belong
/// to the preview, and withdrawal belongs to the pending room's standing bar.
package final class DirectoryModel: StateModel<DirectoryState> {
    /// How long a request may take before the form says so.
    package static let limit = Duration.seconds(30)

    private let directory: any RoomDirectorySearching
    /// What the account may do: a guest lists the directory but cannot search it with terms (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// Bounds searches.
    private let searches: AttemptRunner<DirectoryAnswer>
    /// Bounds joins.
    private let joins: AttemptRunner<JoinAnswer>
    /// Bounds the reads of the account's standing in listed rooms.
    private let standings: AttemptRunner<[RoomId: DirectoryStanding]>
    /// Waits for a pause in typing before the typed text is searched; newer typing makes the earlier wait stale.
    private let pauses: AttemptRunner<Bool>
    /// The clocks the pause is measured on.
    private let time: TimeSource

    /// A form searching through `directory`, for an account of `capabilities` (a full account's unless said otherwise).
    package init(
        directory: any RoomDirectorySearching, capabilities: LiveCapabilities = LiveCapabilities(.member), time: TimeSource
    ) {
        self.directory = directory
        self.capabilities = capabilities
        searches = AttemptRunner(time: time)
        joins = AttemptRunner(time: time)
        standings = AttemptRunner(time: time)
        pauses = AttemptRunner(time: time)
        self.time = time
        super.init(DirectoryState())
        settles(on: searches)
        settles(on: joins)
        settles(on: standings)
        settles(on: pauses)
    }

    package func search(text: String) {
        pauses.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.isEmpty || capabilities.offers(.searchDirectory) else {
            searches.cancel()
            var next = DirectoryState(query: query, joined: state.joined, joiningRoom: state.joiningRoom)
            next.notice = .needsFullAccount(.searchDirectory)
            move(to: next)
            return
        }
        fetch(query, since: nil)
    }

    /// How long typing rests before the typed text is searched, as Slack's browser filters while the person types (C-8).
    package static let typingPause = Duration.milliseconds(210)

    /// The person typed `text` in the search field: once typing rests for `typingPause` it is searched on the account's
    /// server, so the list, or a refusal with Try Again, follows what is typed without Return (C-8). Return searches at
    /// once (`search`).
    package func typed(_ text: String) {
        let clock = OpenedClock.continuous(of: time)
        pauses.start(limit: Self.limit, operation: {
            do throws(CancellationError) {
                try await clock.sleep(for: Self.typingPause)
                return true
            } catch {
                return false
            }
        }) { [weak self] end in
            guard case .finished(true) = end, let self else { return }
            let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if query != state.query { search(text: query) }
        }
    }

    package func loadMore() {
        guard state.activity == .idle, let query = state.query, let cursor = state.nextBatch else { return }
        fetch(query, since: cursor)
    }

    package func retryListing() {
        guard state.activity == .idle, state.listingRetry != nil, let query = state.query else { return }
        if let cursor = state.nextBatch { fetch(query, since: cursor) } else { search(text: query) }
    }

    package func offer(for room: PublicRoomSummary) -> DirectoryOffer {
        let standing = state.standing[room.id]
        if state.joined.contains(room.id) || standing == .joined {
            return .joined
        }
        if standing == .requestPending {
            return .requestSent
        }
        if standing == .banned {
            return .banned
        }
        switch room.joinAction {
        case .join, .joinRestricted:
            if case .guest = capabilities.current.tokenAccess, room.guestsCanJoin == false {
                return .guestsNotAllowed
            }
            return .join
        case .knock, .joinRestrictedOrKnock:
            guard capabilities.offers(.knock) else {
                return .needsFullAccount(.knock)
            }
            return standing == .requestRefused ? .requestNotAccepted : .askToJoin
        case .needsInvitation:
            return .needsInvitation
        }
    }

    package func join(_ room: PublicRoomSummary) {
        guard state.joiningRoom == nil, offer(for: room) == .join else { return }
        var updated = state
        updated.joiningRoom = room.id
        updated.notice = nil
        updated.noticeRoom = nil
        move(to: updated)
        let directory = directory
        joins.start(limit: Self.limit, operation: { await directory.join(room) }) { [weak self] end in
            guard let self else { return }
            var next = state
            next.joiningRoom = nil
            switch end {
            case .finished(.joined), .finished(.queued):
                next.joined.insert(room.id)
                move(to: next)
                return
            case .finished(.failed(let failure)): next.notice = .failed(failure)
            case .finished(.refused(let refusal)): next.notice = .joinRefused(refusal)
            case .timedOut: next.notice = .timedOut
            }
            next.noticeRoom = room.id
            move(to: next)
        }
    }

    /// Reads the account's own standing in `rooms` from its store and shows it on their rows.
    private func readStanding(of rooms: [PublicRoomSummary]) {
        guard !rooms.isEmpty else {
            return
        }
        let directory = directory
        let ids = rooms.map(\.id)
        standings.start(limit: Self.limit, operation: { await directory.standing(in: ids) }) { [weak self] end in
            guard let self, case .finished(let found) = end else {
                return
            }
            var updated = state
            updated.standing.merge(found) { _, new in new }
            move(to: updated)
        }
    }

    /// A retry keeps the page that was visible when the request failed. A new
    /// query invalidates the prior listing but never cancels a pending join.
    private func fetch(_ query: String, since cursor: String?) {
        var start = state
        if query != start.query { start.rooms = [] }
        start.query = query
        start.nextBatch = cursor
        start.activity = cursor == nil ? .searching : .loadingMore
        start.listingRetry = nil
        start.notice = nil
        start.noticeRoom = nil
        move(to: start)
        let directory = directory
        searches.start(limit: Self.limit, operation: { await directory.search(query, since: cursor) }) { [weak self] end in
            guard let self else { return }
            var next = state
            next.activity = .idle
            switch end {
            case .finished(.page(let page)):
                if cursor == nil { next.rooms = page.rooms } else { next.rooms += page.rooms }
                next.nextBatch = page.nextBatch
                move(to: next)
                readStanding(of: next.rooms)
                return
            case .finished(.hiddenFromGuests(let server)):
                if cursor == nil { next.rooms = [] }
                next.nextBatch = nil
                next.notice = .hiddenFromGuests(server)
                next.noticeRoom = nil
            case .finished(.failed(let failure)): next.listingRetry = .failed(failure)
            case .timedOut: next.listingRetry = .timedOut
            }
            if next.notice == nil { next.notice = next.listingRetry }
            move(to: next)
        }
    }
}
