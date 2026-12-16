internal import FabricAPI
package import FabricCore
package import FabricPresentation
package import FabricProtocol
package import FabricSync
internal import Foundation

/// One room of a server's public directory.
nonisolated package struct PublicRoomSummary: Sendable, Equatable {
    /// The room.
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

/// What the user searches for and where.
nonisolated package struct DirectoryQuery: Sendable, Equatable {
    /// The words; empty lists everything.
    package let text: String
    /// The server whose directory is searched; the user's own homeserver when `nil`.
    package let server: ServerName?

    /// A query of its parts.
    package init(text: String, server: ServerName?) {
        self.text = text
        self.server = server
    }
}

/// One page of results.
nonisolated package struct DirectoryPage: Sendable, Equatable {
    /// The rooms of the page.
    package let rooms: [PublicRoomSummary]
    /// The token of the next page, absent on the last page.
    package let nextBatch: String?

    /// A page of its parts.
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

/// The answer to a join or a knock from the directory.
nonisolated package enum DirectoryJoinAnswer: Sendable, Equatable {
    /// The user is in the room.
    case joined
    /// The knock reached the room: the user's membership is `knock` until a member answers it.
    case knocked
    /// The join or knock is queued with the room's other work and will complete by itself.
    case queued
    /// It was refused or failed.
    case failed(RoomAdminFailure)
    /// The server refused it, worded for the account's access (ES 1.4.7).
    case refused(JoinRefusal)
    /// The restricted join of a `knock_restricted` room was refused (`M_FORBIDDEN`: the user is in none of the allowed
    /// rooms), and the room's `knock` rule still lets the user ask to join.
    case knockOffered(JoinRefusal)
    /// The room needs an invitation; nothing was sent.
    case needsInvitation
}

/// The answer to a join.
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
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer
    /// Carries out `action` for `room`, routing through `server` when given, with `reason` as the request's reason:
    /// a join for `join` and the restricted rules (a `knock_restricted` room's refused join answers `knockOffered`),
    /// a knock for `knock`, and nothing for `needsInvitation`, which answers so.
    func join(_ room: PublicRoomSummary, as action: DirectoryJoinAction, via server: ServerName?, reason: StatedReason) async -> DirectoryJoinAnswer
    /// Withdraws the account's pending request to join `room` (a leave of its knock): `queued` once it is queued.
    func cancelRequest(_ room: PublicRoomSummary) async -> DirectoryJoinAnswer
    /// The account's own standing in `rooms` as its store holds it: a room it is in, asked to join or is banned from.
    func standing(in rooms: [RoomId]) async -> [RoomId: DirectoryStanding]
}

extension RoomDirectorySearching {
    /// A directory that cannot withdraw a request: it answers that nothing could be recorded.
    package func cancelRequest(_ room: PublicRoomSummary) async -> DirectoryJoinAnswer {
        .failed(.storage)
    }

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
    /// The restricted join of this `knock_restricted` room was refused; the user can ask to join instead.
    case knockOffered(RoomId)
    /// The room needs an invitation, so nothing was asked.
    case needsInvitation
    /// The account is not offered this (a guest's search terms, ES 1.4.7); nothing was asked.
    case needsFullAccount(AccountAction)
}

/// A failed directory read and the page its Retry action repeats.
nonisolated package struct DirectoryListingRetry: Sendable, Equatable {
    /// The reason the read stopped.
    package let notice: DirectoryNotice
    /// Nil for the first page, otherwise the cursor sent for the next page.
    package let cursor: String?
}

/// What a directory row offers for its room (DESIGN 3.16 "Join rule per row"), the fact the row's button follows.
nonisolated package enum DirectoryOffer: Sendable, Equatable {
    /// Join.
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

/// What the directory form shows.
nonisolated package struct DirectoryState: Sendable, Equatable {
    /// The search the results belong to.
    package let query: DirectoryQuery?
    /// The rooms found so far.
    package let rooms: [PublicRoomSummary]
    /// Whether a further page exists.
    package let hasMore: Bool
    /// The rooms the user joined or queued a join of from this list.
    package var joined: Set<RoomId>
    /// The rooms the user knocked on or queued a knock on from this list ("Request sent").
    package var knocked: Set<RoomId>
    /// The account's own standing in the listed rooms, as its store holds it.
    package var standing: [RoomId: DirectoryStanding] = [:]
    /// A room already on screen can be joined while the server refreshes the list.
    package var joiningRoom: RoomId? = nil
    /// What runs on the listing.
    package let activity: DirectoryActivity
    /// What went wrong with the last action.
    package var notice: DirectoryNotice?
    /// The room that owns the current join or request refusal, when it is still in the results.
    package var noticeRoom: RoomId? = nil
    /// The failed listing request's scope for the Retry action.
    package var listingRetry: DirectoryListingRetry? = nil
}

/// The model of the room directory (ES 1.8.1): search with paging, and join or knock as each room's join rule
/// allows (`DirectoryJoinAction`). A newer search makes the earlier one stale, so results of an older query never
/// appear under a newer one (the query sequence rule of ES 1.8.11).
///
/// ```swift
/// model.search(text: "swift", server: nil)
/// model.loadMore()
/// if model.offer(for: room) == .askToJoin { model.knock(room, message: "Hi, I'm Sam") } else { model.join(room) }
/// ```
package final class DirectoryModel: StateModel<DirectoryState> {
    /// How long a request may take before the form says so.
    package static let limit = Duration.seconds(30)

    /// The directory.
    private let directory: any RoomDirectorySearching
    /// What the account may do: a guest lists the directory but cannot search it with terms (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// Bounds searches.
    private let searches: AttemptRunner<DirectoryAnswer>
    /// Bounds joins and knocks.
    private let joins: AttemptRunner<DirectoryJoinAnswer>
    /// Bounds the reads of the account's standing in listed rooms.
    private let standings: AttemptRunner<[RoomId: DirectoryStanding]>
    /// Waits for a pause in typing before the typed text is searched; newer typing makes the earlier wait stale.
    private let pauses: AttemptRunner<Bool>
    /// The clocks the pause is measured on.
    private let time: TimeSource
    /// The token of the next page.
    private var nextBatch: String?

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
        super.init(DirectoryState(query: nil, rooms: [], hasMore: false, joined: [], knocked: [], activity: .idle, notice: nil))
        settles(on: searches)
        settles(on: joins)
        settles(on: standings)
        settles(on: pauses)
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        searches.runningTasks + joins.runningTasks + standings.runningTasks
    }

    /// Whether the account may search the directory with terms (a guest lists it only, ES 1.4.7), so the page shows its
    /// search field.
    package var offersSearch: Bool {
        capabilities.offers(.searchDirectory)
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        searches.discarded + joins.discarded
    }

    /// Starts a search; whatever ran before is stale. Search terms an account is not offered (a guest's) ask
    /// nothing and say so; an empty text lists the directory for every account.
    package func search(text: String, server: ServerName?) {
        pauses.cancel()
        let query = DirectoryQuery(text: text.trimmingCharacters(in: .whitespacesAndNewlines), server: server)
        let retained = state.query == query ? state.rooms : []
        nextBatch = nil
        guard query.text.isEmpty || capabilities.offers(.searchDirectory) else {
            searches.cancel()
            move(
                to: DirectoryState(
                    query: query, rooms: [], hasMore: false, joined: state.joined, knocked: state.knocked, standing: state.standing, joiningRoom: state.joiningRoom,
                    activity: .idle, notice: .needsFullAccount(.searchDirectory)))
            return
        }
        move(to: DirectoryState(
            query: query, rooms: retained, hasMore: false, joined: state.joined, knocked: state.knocked, standing: state.standing,
            joiningRoom: state.joiningRoom, activity: .searching, notice: nil))
        fetch(query, since: nil, appending: [], retaining: retained)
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
            guard case .finished(true) = end, let self else {
                return
            }
            let query = DirectoryQuery(text: text.trimmingCharacters(in: .whitespacesAndNewlines), server: state.query?.server)
            guard query != state.query else {
                return
            }
            search(text: text, server: state.query?.server)
        }
    }

    /// Loads the next page of the current search.
    package func loadMore() {
        guard let query = state.query, let since = nextBatch, state.activity == .idle else {
            return
        }
        move(to: DirectoryState(
            query: query, rooms: state.rooms, hasMore: true, joined: state.joined, knocked: state.knocked, standing: state.standing,
            joiningRoom: state.joiningRoom, activity: .loadingMore, notice: nil))
        fetch(query, since: since, appending: state.rooms, retaining: state.rooms)
    }

    /// Repeats the failed read using the submitted query and cursor.
    package func retryListing() {
        guard state.activity == .idle, let retry = state.listingRetry, let query = state.query else { return }
        if retry.cursor == nil {
            search(text: query.text, server: query.server)
        } else {
            loadMore()
        }
    }

    /// What the directory offers for `room` now: Joined or Request sent once the user did so from this list, else
    /// what its join rule gives (`DirectoryJoinAction`, the rule the preview pane shares), Ask Again in place of Ask to
    /// Join after the account's earlier request was refused (3.16.2), as DESIGN [C14] words it for
    /// what a directory entry tells: Join for `public` and `restricted` (only the server can tell whether the user is in
    /// an allowed room), Ask to Join for `knock` and for `knock_restricted`, whose allowed rooms a directory chunk never
    /// states (anyone may ask, and a join could be refused), nothing but the caption for a room that needs an
    /// invitation, and for a guest, who is not offered knocking (ES 1.4.7), the full-account explanation in place of
    /// Ask to Join.
    package func offer(for room: PublicRoomSummary) -> DirectoryOffer {
        let standing = state.standing[room.id]
        if state.joined.contains(room.id) || standing == .joined {
            return .joined
        }
        if state.knocked.contains(room.id) || standing == .requestPending {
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

    /// Carries out what `room`'s join rule gives: a join, a knock without a message, or, for a room that needs an
    /// invitation, nothing but the notice saying so (the backend sends no request for it). A `knock_restricted` room is
    /// joined through its `restricted` rule (for a user the room's facts say is in an allowed room); a refusal leaves
    /// `knockOffered`, after which `knock` asks to join.
    package func join(_ room: PublicRoomSummary) {
        enter(room, as: room.joinAction, reason: .none)
    }

    /// Asks to join `room` with `message` as the knock's reason (none when blank); only for a room whose join rule
    /// lets anyone ask (`knock`, or `knock_restricted`) and only for an account offered knocking.
    package func knock(_ room: PublicRoomSummary, message: String) {
        switch room.joinAction {
        case .knock, .joinRestrictedOrKnock:
            let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
            enter(room, as: .knock, reason: text.isEmpty ? .none : .stated(text))
        case .join, .joinRestricted, .needsInvitation:
            return
        }
    }

    /// Withdraws the account's pending request to join `room` (Cancel Request on a "Request sent" row): the row offers
    /// Ask to Join again once the withdrawal is queued.
    package func cancelRequest(_ room: PublicRoomSummary) {
        guard state.joiningRoom == nil, offer(for: room) == .requestSent else {
            return
        }
        startMembershipChange(in: room.id)
        let directory = directory
        joins.start(limit: Self.limit, operation: { await directory.cancelRequest(room) }) { [weak self] end in
            self?.cancelled(room, end)
        }
    }

    /// Takes the end of a withdrawal of `room`'s request.
    private func cancelled(_ room: PublicRoomSummary, _ end: RunEnd<DirectoryJoinAnswer>) {
        var knocked = state.knocked
        var standing = state.standing
        var notice: DirectoryNotice?
        switch end {
        case .finished(.queued), .finished(.joined), .finished(.knocked), .finished(.needsInvitation):
            knocked.remove(room.id)
            standing[room.id] = nil
        case .finished(.failed(let failure)): notice = .failed(failure)
        case .finished(.refused(let refusal)), .finished(.knockOffered(let refusal)): notice = .joinRefused(refusal)
        case .timedOut: notice = .timedOut
        }
        var updated = afterMembershipChange(in: room.id, notice: notice)
        updated.knocked = knocked
        updated.standing = standing
        move(to: updated)
    }

    private func startMembershipChange(in id: RoomId) {
        var updated = state
        updated.joiningRoom = id
        updated.notice = nil
        updated.noticeRoom = nil
        move(to: updated)
    }

    private func afterMembershipChange(in id: RoomId, notice: DirectoryNotice?) -> DirectoryState {
        var updated = state
        updated.joiningRoom = nil
        if let notice {
            updated.notice = notice
            updated.noticeRoom = id
        }
        return updated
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

    /// Asks the directory to carry out `action` for `room`; one join or knock runs at a time, and a room already
    /// joined or knocked on from this list is not asked again.
    private func enter(_ room: PublicRoomSummary, as action: DirectoryJoinAction, reason: StatedReason) {
        guard state.joiningRoom == nil, !state.joined.contains(room.id), !state.knocked.contains(room.id) else {
            return
        }
        if case .knock = action, !capabilities.offers(.knock) {
            move(to: afterMembershipChange(in: room.id, notice: .needsFullAccount(.knock)))
            return
        }
        startMembershipChange(in: room.id)
        let directory = directory
        let server = state.query?.server
        joins.start(limit: Self.limit, operation: { await directory.join(room, as: action, via: server, reason: reason) }) { [weak self] end in
            self?.entered(room, as: action, end)
        }
    }

    /// Takes the end of a join or knock of `room`.
    private func entered(_ room: PublicRoomSummary, as action: DirectoryJoinAction, _ end: RunEnd<DirectoryJoinAnswer>) {
        var joined = state.joined
        var knocked = state.knocked
        var notice: DirectoryNotice?
        switch end {
        case .finished(.joined): joined.insert(room.id)
        case .finished(.knocked): knocked.insert(room.id)
        case .finished(.queued):
            if case .knock = action {
                knocked.insert(room.id)
            } else {
                joined.insert(room.id)
            }
        case .finished(.failed(let failure)): notice = .failed(failure)
        case .finished(.refused(let refusal)): notice = .joinRefused(refusal)
        case .finished(.knockOffered(let refusal)): notice = capabilities.offers(.knock) ? .knockOffered(room.id) : .joinRefused(refusal)
        case .finished(.needsInvitation): notice = .needsInvitation
        case .timedOut: notice = .timedOut
        }
        var updated = afterMembershipChange(in: room.id, notice: notice)
        updated.joined = joined
        updated.knocked = knocked
        move(to: updated)
    }

    /// Requests a page and appends it to `earlier`.
    private func fetch(_ query: DirectoryQuery, since: String?, appending earlier: [PublicRoomSummary], retaining retained: [PublicRoomSummary]) {
        let directory = directory
        searches.start(limit: Self.limit, operation: { await directory.search(query, since: since) }) { [weak self] end in
            guard let self else {
                return
            }
            switch end {
            case .finished(.page(let page)):
                nextBatch = page.nextBatch
                move(
                    to: DirectoryState(
                        query: query, rooms: earlier + page.rooms, hasMore: page.nextBatch != nil, joined: state.joined, knocked: state.knocked,
                        standing: state.standing, joiningRoom: state.joiningRoom, activity: .idle, notice: state.notice, noticeRoom: state.noticeRoom))
                readStanding(of: earlier + page.rooms)
            case .finished(.failed(let failure)):
                listingFailed(.failed(failure), query: query, since: since, retaining: retained)
            case .finished(.hiddenFromGuests(let server)):
                nextBatch = nil
                move(to: DirectoryState(
                    query: query, rooms: earlier, hasMore: false, joined: state.joined, knocked: state.knocked, standing: state.standing,
                    joiningRoom: state.joiningRoom, activity: .idle, notice: .hiddenFromGuests(server)))
            case .timedOut:
                listingFailed(.timedOut, query: query, since: since, retaining: retained)
            }
        }
    }

    /// Keeps the rooms already displayed and records the failed page without changing its cursor.
    private func listingFailed(_ notice: DirectoryNotice, query: DirectoryQuery, since: String?, retaining rooms: [PublicRoomSummary]) {
        move(to: DirectoryState(
            query: query, rooms: rooms, hasMore: since != nil, joined: state.joined, knocked: state.knocked, standing: state.standing,
            joiningRoom: state.joiningRoom, activity: .idle, notice: state.notice ?? notice, noticeRoom: state.noticeRoom,
            listingRetry: DirectoryListingRetry(notice: notice, cursor: since)
        ))
    }
}
